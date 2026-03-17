param(
    [Parameter(Mandatory = $true)]
    [string]$SourceDir,

    [string]$LibdoviSourceDir = "",
    [string]$LibdoviCargoTargetDir = "",

    [Parameter(Mandatory = $true)]
    [string]$BuildDir,

    [Parameter(Mandatory = $true)]
    [string]$InstallDir,

    [Parameter(Mandatory = $true)]
    [string]$ArtifactsDir,

    [Parameter(Mandatory = $true)]
    [string]$VcpkgRoot,

    [Parameter(Mandatory = $true)]
    [string]$VcpkgInstalledRoot,

    [Parameter(Mandatory = $true)]
    [string]$ReleaseTag,

    [Parameter(Mandatory = $true)]
    [string]$ReleaseDate,

    [string]$Triplet = "x64-windows-static-md",
    [string]$BuildType = "debugoptimized"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Invoke-External {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @()
    )

    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        $rendered = @($FilePath) + $Arguments
        throw "Command failed with exit code ${LASTEXITCODE}: $($rendered -join ' ')"
    }
}

function Reset-Directory {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (Test-Path $Path) {
        Remove-Item -Recurse -Force $Path
    }

    New-Item -ItemType Directory -Path $Path | Out-Null
}

function Ensure-Directory {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function To-MesonPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    return ((Resolve-Path $Path).Path -replace "\\", "/")
}

function Copy-Tree {
    param(
        [Parameter(Mandatory = $true)][string]$From,
        [Parameter(Mandatory = $true)][string]$To
    )

    if (-not (Test-Path $From)) {
        return
    }

    Ensure-Directory $To
    Copy-Item -Path (Join-Path $From "*") -Destination $To -Recurse -Force
}

function Copy-IfExists {
    param(
        [Parameter(Mandatory = $true)][string]$From,
        [Parameter(Mandatory = $true)][string]$To
    )

    if (-not (Test-Path $From)) {
        return $false
    }

    Ensure-Directory (Split-Path -Parent $To)
    Copy-Item -Path $From -Destination $To -Force
    return $true
}

function Copy-PreserveRelative {
    param(
        [Parameter(Mandatory = $true)][string]$BaseDir,
        [Parameter(Mandatory = $true)][string]$Filter,
        [Parameter(Mandatory = $true)][string]$DestinationRoot
    )

    if (-not (Test-Path $BaseDir)) {
        return
    }

    Get-ChildItem -Path $BaseDir -Recurse -Filter $Filter -File | ForEach-Object {
        $relative = $_.FullName.Substring($BaseDir.Length).TrimStart('\')
        $destination = Join-Path $DestinationRoot $relative
        Ensure-Directory (Split-Path -Parent $destination)
        Copy-Item $_.FullName $destination -Force
    }
}

function Write-PkgConfigAlias {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePc,
        [Parameter(Mandatory = $true)][string]$DestinationPc,
        [Parameter(Mandatory = $true)][string]$PrefixDir,
        [Parameter(Mandatory = $true)][string]$LibraryName,
        [Parameter(Mandatory = $true)][string]$AliasName
    )

    if (-not (Test-Path $SourcePc)) {
        throw "Required pkg-config file was not found: $SourcePc"
    }

    $prefix = To-MesonPath $PrefixDir
    $version = "0.29.0"
    $sourceContent = Get-Content -Path $SourcePc -Raw
    $versionMatch = [Regex]::Match($sourceContent, "(?m)^Version:\s*(.+)$")
    if ($versionMatch.Success -and $versionMatch.Groups[1].Value.Trim() -ne "") {
        $version = $versionMatch.Groups[1].Value.Trim()
    }

    $content = @"
prefix=$prefix
exec_prefix=`${prefix}
libdir=`${prefix}/lib
includedir=`${prefix}/include

Name: $AliasName
Description: Compatibility shim for $AliasName
Version: $version
Libs: -L`${libdir} -l$LibraryName
Cflags: -I`${includedir} -I`${includedir}/spirv_cross
"@
    Set-Content -Path $DestinationPc -Value $content
}

function Patch-LibplaceboMesonForClangCl {
    param([Parameter(Mandatory = $true)][string]$ProjectDir)

    $mesonBuildPath = Join-Path $ProjectDir "meson.build"
    if (-not (Test-Path $mesonBuildPath)) {
        throw "libplacebo meson.build was not found: $mesonBuildPath"
    }

    $content = Get-Content -Path $mesonBuildPath -Raw
    $updated = $content `
        -replace "'-fno-math-errno'", "'/clang:-fno-math-errno'" `
        -replace "'-fno-signed-zeros'", "'/clang:-fno-signed-zeros'" `
        -replace "'-fno-trapping-math'", "'/clang:-fno-trapping-math'"

    if ($updated -ne $content) {
        Set-Content -Path $mesonBuildPath -Value $updated
    }
}

function Get-CommandVersion {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @("--version")
    )

    try {
        return ((& $FilePath @Arguments) | Select-Object -First 1)
    } catch {
        return "unavailable"
    }
}

function Get-GitValue {
    param(
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    try {
        return ((git -C $WorkingDirectory @Arguments) | Select-Object -First 1)
    } catch {
        return "unavailable"
    }
}

function Get-PkgConfigVersion {
    param([Parameter(Mandatory = $true)][string]$PackageName)

    try {
        return ((& $pkgConfExe --modversion $PackageName 2>$null) | Select-Object -First 1)
    } catch {
        return ""
    }
}

function Get-VcpkgPortVersion {
    param([Parameter(Mandatory = $true)][string]$PortName)

    $manifest = Join-Path $VcpkgRoot "ports\$PortName\vcpkg.json"
    if (-not (Test-Path $manifest)) {
        return "unknown"
    }

    $json = Get-Content -Path $manifest -Raw | ConvertFrom-Json
    $version = $null
    foreach ($property in @("version", "version-semver", "version-date", "version-string")) {
        $matchedProperty = $json.PSObject.Properties.Match($property)
        if ($matchedProperty.Count -gt 0 -and $null -ne $matchedProperty[0].Value -and $matchedProperty[0].Value -ne "") {
            $version = [string]$matchedProperty[0].Value
            break
        }
    }

    if ($null -eq $version -or $version -eq "") {
        $version = "unknown"
    }

    $portVersionProperty = $json.PSObject.Properties.Match("port-version")
    if ($portVersionProperty.Count -gt 0 -and [int]$portVersionProperty[0].Value -gt 0) {
        $version = "$version#$([string]$portVersionProperty[0].Value)"
    }

    return $version
}

function Get-DependencyVersion {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [string]$PkgConfigName = "",
        [string]$VcpkgPortName = ""
    )

    if ($PkgConfigName -ne "") {
        $pkgVersion = Get-PkgConfigVersion $PkgConfigName
        if ($pkgVersion) {
            return "${Label}: $pkgVersion (pkg-config: $PkgConfigName)"
        }
    }

    if ($VcpkgPortName -ne "") {
        return "${Label}: $(Get-VcpkgPortVersion $VcpkgPortName) (vcpkg port: $VcpkgPortName)"
    }

    return "${Label}: unknown"
}

$workspaceRoot = Split-Path -Parent $PSScriptRoot
$demoConfigSource = Join-Path $workspaceRoot "demo-config"

$vcpkgInstalledDir = Join-Path $VcpkgInstalledRoot $Triplet
$pkgConfExe = Join-Path $vcpkgInstalledDir "tools\pkgconf\pkgconf.exe"
$releasePkgConfigDir = Join-Path $vcpkgInstalledDir "lib\pkgconfig"
$sharePkgConfigDir = Join-Path $vcpkgInstalledDir "share\pkgconfig"
$debugPkgConfigDir = Join-Path $vcpkgInstalledDir "debug\lib\pkgconfig"
$compatPkgConfigRoot = Join-Path $BuildDir "pkgconfig-compat"
$compatReleasePkgConfigDir = Join-Path $compatPkgConfigRoot "lib\pkgconfig"
$compatDebugPkgConfigDir = Join-Path $compatPkgConfigRoot "debug\lib\pkgconfig"
$compatReleaseIncludeRoot = Join-Path $compatPkgConfigRoot "include"
$compatDebugIncludeRoot = Join-Path $compatPkgConfigRoot "debug\include"
$compatReleaseIncludeDir = Join-Path $compatPkgConfigRoot "include\spirv_cross"
$compatDebugIncludeDir = Join-Path $compatPkgConfigRoot "debug\include\spirv_cross"
$compatReleaseLibDir = Join-Path $compatPkgConfigRoot "lib"
$compatDebugLibDir = Join-Path $compatPkgConfigRoot "debug\lib"

Reset-Directory $BuildDir
Reset-Directory $InstallDir
Reset-Directory $ArtifactsDir
Ensure-Directory $compatReleasePkgConfigDir
Ensure-Directory $compatDebugPkgConfigDir
Ensure-Directory $compatReleaseIncludeRoot
Ensure-Directory $compatDebugIncludeRoot
Ensure-Directory $compatReleaseIncludeDir
Ensure-Directory $compatDebugIncludeDir
Ensure-Directory $compatReleaseLibDir
Ensure-Directory $compatDebugLibDir

if (-not (Test-Path $pkgConfExe)) {
    throw "pkgconf.exe was not found under $pkgConfExe"
}

if ($LibdoviSourceDir -ne "") {
    $libdoviManifest = Join-Path $LibdoviSourceDir "dolby_vision\Cargo.toml"
    if (-not (Test-Path $libdoviManifest)) {
        throw "libdovi Cargo manifest was not found: $libdoviManifest"
    }

    $cargoArgs = @(
        "cinstall",
        "--manifest-path", $libdoviManifest,
        "--release",
        "--features", "capi",
        "--library-type", "staticlib",
        "--prefix", $vcpkgInstalledDir
    )

    if ($LibdoviCargoTargetDir -ne "") {
        $cargoArgs += @("--target-dir", $LibdoviCargoTargetDir)
    }

Write-Host "Installing libdovi from $LibdoviSourceDir"
    Invoke-External -FilePath "cargo" -Arguments $cargoArgs
}

$spirvCrossIncludeSource = Join-Path $vcpkgInstalledDir "include\spirv_cross"
if (-not (Test-Path $spirvCrossIncludeSource)) {
    throw "spirv-cross headers were not found under $spirvCrossIncludeSource"
}

Copy-Tree -From $spirvCrossIncludeSource -To $compatReleaseIncludeDir
Copy-Tree -From $spirvCrossIncludeSource -To $compatDebugIncludeDir
Get-ChildItem -Path $spirvCrossIncludeSource -File | ForEach-Object {
    Copy-Item $_.FullName (Join-Path $compatReleaseIncludeRoot $_.Name) -Force
    Copy-Item $_.FullName (Join-Path $compatDebugIncludeRoot $_.Name) -Force
}

Get-ChildItem -Path (Join-Path $vcpkgInstalledDir "lib") -File | Where-Object {
    $_.Name -match '^spirv-cross-c.*\.(lib|a|dll\.a)$'
} | ForEach-Object {
    Copy-Item $_.FullName (Join-Path $compatReleaseLibDir $_.Name) -Force
}

if (Test-Path (Join-Path $vcpkgInstalledDir "debug\lib")) {
    Get-ChildItem -Path (Join-Path $vcpkgInstalledDir "debug\lib") -File | Where-Object {
        $_.Name -match '^spirv-cross-c.*\.(lib|a|dll\.a)$'
    } | ForEach-Object {
        Copy-Item $_.FullName (Join-Path $compatDebugLibDir $_.Name) -Force
    }
}

Write-PkgConfigAlias `
    -SourcePc (Join-Path $releasePkgConfigDir "spirv-cross-c.pc") `
    -DestinationPc (Join-Path $compatReleasePkgConfigDir "spirv-cross-c-shared.pc") `
    -PrefixDir $compatPkgConfigRoot `
    -LibraryName "spirv-cross-c" `
    -AliasName "spirv-cross-c-shared"

if (Test-Path (Join-Path $debugPkgConfigDir "spirv-cross-c.pc")) {
    Write-PkgConfigAlias `
        -SourcePc (Join-Path $debugPkgConfigDir "spirv-cross-c.pc") `
        -DestinationPc (Join-Path $compatDebugPkgConfigDir "spirv-cross-c-shared.pc") `
        -PrefixDir (Join-Path $compatPkgConfigRoot "debug") `
        -LibraryName "spirv-cross-cd" `
        -AliasName "spirv-cross-c-shared"
}

$pkgConfigPath = @(
    $compatReleasePkgConfigDir,
    $releasePkgConfigDir,
    $sharePkgConfigDir
) -join ";"

$env:PKG_CONFIG = $pkgConfExe
$env:PKG_CONFIG_PATH = $pkgConfigPath
$env:CMAKE_PREFIX_PATH = $vcpkgInstalledDir
$env:INCLUDE = "$vcpkgInstalledDir\include;$env:INCLUDE"
$env:LIB = "$vcpkgInstalledDir\lib;$env:LIB"
$env:PATH = "$vcpkgInstalledDir\bin;$env:PATH"
$env:CC = "clang-cl"
$env:CXX = "clang-cl"
$env:AR = "llvm-lib"
$env:LD = "lld-link"
$env:NM = "llvm-nm"
$env:STRIP = "llvm-strip"

$vulkanRegistry = Join-Path $SourceDir "3rdparty\Vulkan-Headers\registry\vk.xml"

if (-not (Test-Path $vulkanRegistry)) {
    throw "Bundled Vulkan registry was not found: $vulkanRegistry"
}

Patch-LibplaceboMesonForClangCl -ProjectDir $SourceDir

Write-Host "Building libplacebo $ReleaseTag ($ReleaseDate)"
Write-Host "Using vcpkg triplet: $Triplet"
Write-Host "Using pkg-config path: $pkgConfigPath"

Invoke-External -FilePath "meson" -Arguments @(
    "setup", $BuildDir, $SourceDir,
    "--prefix=$(To-MesonPath $InstallDir)",
    "--bindir=bin",
    "--libdir=lib",
    "--default-library=shared",
    "--buildtype=$BuildType",
    "-Db_ndebug=true",
    "-Dvulkan=enabled",
    "-Dvk-proc-addr=enabled",
    "-Dvulkan-sdk=$(To-MesonPath $vcpkgInstalledDir)",
    "-Dvulkan-registry=$(To-MesonPath $vulkanRegistry)",
    "-Dopengl=enabled",
    "-Dgl-proc-addr=enabled",
    "-Dd3d11=enabled",
    "-Dglslang=enabled",
    "-Dshaderc=enabled",
    "-Dlcms=enabled",
    "-Dxxhash=enabled",
    "-Ddovi=enabled",
    "-Dlibdovi=enabled",
    "-Ddemos=true",
    "-Dtests=false",
    "-Dbench=false",
    "-Dfuzz=false",
    "-Dunwind=disabled"
)

Invoke-External -FilePath "meson" -Arguments @("compile", "-C", $BuildDir)
Invoke-External -FilePath "meson" -Arguments @("install", "-C", $BuildDir, "--no-rebuild")

$binaryRoot = Join-Path $ArtifactsDir "binary"
$debugRoot = Join-Path $ArtifactsDir "debug"
$demoConfigRoot = Join-Path $ArtifactsDir "demo-config"
$runtimeBinDir = Join-Path $binaryRoot "bin"
$demoBinaryDir = Join-Path $binaryRoot "demo\bin"
$demoDebugDir = Join-Path $debugRoot "demo"
$licenseDir = Join-Path $binaryRoot "share\licenses\libplacebo"
$libdoviLicenseDir = Join-Path $binaryRoot "share\licenses\libdovi"

Reset-Directory $binaryRoot
Reset-Directory $debugRoot
Reset-Directory $demoConfigRoot
Ensure-Directory $runtimeBinDir
Ensure-Directory $demoBinaryDir
Ensure-Directory $demoDebugDir
Ensure-Directory $licenseDir
Ensure-Directory $libdoviLicenseDir

Copy-Tree -From $InstallDir -To $binaryRoot
Copy-IfExists -From (Join-Path $SourceDir "LICENSE") -To (Join-Path $licenseDir "LICENSE") | Out-Null
if ($LibdoviSourceDir -ne "") {
    Copy-IfExists -From (Join-Path $LibdoviSourceDir "dolby_vision\LICENSE") -To (Join-Path $libdoviLicenseDir "LICENSE") | Out-Null
}
Copy-Tree -From (Join-Path $vcpkgInstalledDir "bin") -To $runtimeBinDir

$demoNames = @(
    "colors.exe",
    "sdlimage.exe",
    "plplay.exe",
    "video-filtering.exe",
    "multigpu-bench.exe"
)

foreach ($demoName in $demoNames) {
    $demoFile = Get-ChildItem -Path $BuildDir -Recurse -Filter $demoName -File | Select-Object -First 1
    if ($null -ne $demoFile) {
        Copy-Item $demoFile.FullName (Join-Path $demoBinaryDir $demoName) -Force

        $demoPdb = [IO.Path]::ChangeExtension($demoFile.FullName, ".pdb")
        if (Test-Path $demoPdb) {
            Copy-Item $demoPdb (Join-Path $demoDebugDir ([IO.Path]::GetFileName($demoPdb))) -Force
        }
    }
}

Copy-PreserveRelative -BaseDir $BuildDir -Filter "*.pdb" -DestinationRoot $debugRoot
Copy-PreserveRelative -BaseDir (Join-Path $vcpkgInstalledDir "bin") -Filter "*.pdb" -DestinationRoot (Join-Path $debugRoot "runtime")
if ($LibdoviSourceDir -ne "") {
    $libdoviPdbRoot = if ($LibdoviCargoTargetDir -ne "") { Join-Path $LibdoviCargoTargetDir "release" } else { Join-Path $LibdoviSourceDir "target\release" }
    Copy-PreserveRelative -BaseDir $libdoviPdbRoot -Filter "*.pdb" -DestinationRoot (Join-Path $debugRoot "libdovi")
}
Copy-IfExists `
    -From (Join-Path $BuildDir "meson-logs\meson-log.txt") `
    -To (Join-Path $debugRoot "logs\meson-log.txt") | Out-Null

$versionReportPath = Join-Path $ArtifactsDir "dependency-versions.txt"
$versionLines = @(
    "libplacebo tag: $ReleaseTag",
    "libplacebo release date: $ReleaseDate",
    "libplacebo commit: $(Get-GitValue -WorkingDirectory $SourceDir -Arguments @('rev-parse', 'HEAD'))",
    "libdovi tag: $(if ($LibdoviSourceDir -ne '') { Get-GitValue -WorkingDirectory $LibdoviSourceDir -Arguments @('describe', '--tags', '--exact-match') } else { 'disabled' })",
    "libdovi commit: $(if ($LibdoviSourceDir -ne '') { Get-GitValue -WorkingDirectory $LibdoviSourceDir -Arguments @('rev-parse', 'HEAD') } else { 'disabled' })",
    "vcpkg commit: $(Get-GitValue -WorkingDirectory $VcpkgRoot -Arguments @('rev-parse', 'HEAD'))",
    "triplet: $Triplet",
    "meson: $(Get-CommandVersion -FilePath 'meson')",
    "ninja: $(Get-CommandVersion -FilePath 'ninja')",
    "clang-cl: $(Get-CommandVersion -FilePath 'clang-cl')",
    "rustc: $(Get-CommandVersion -FilePath 'rustc')",
    "cargo: $(Get-CommandVersion -FilePath 'cargo')",
    "cargo-cinstall: $(Get-CommandVersion -FilePath 'cargo-cinstall')",
    "pkgconf: $(Get-CommandVersion -FilePath $pkgConfExe)",
    "",
    "Direct dependency versions:",
    (Get-DependencyVersion -Label 'glfw3' -PkgConfigName 'glfw3' -VcpkgPortName 'glfw3'),
    (Get-DependencyVersion -Label 'glslang' -VcpkgPortName 'glslang'),
    (Get-DependencyVersion -Label 'lcms' -PkgConfigName 'lcms2' -VcpkgPortName 'lcms'),
    (Get-DependencyVersion -Label 'shaderc' -PkgConfigName 'shaderc' -VcpkgPortName 'shaderc'),
    (Get-DependencyVersion -Label 'spirv-cross' -PkgConfigName 'spirv-cross-c' -VcpkgPortName 'spirv-cross'),
    (Get-DependencyVersion -Label 'vulkan-loader' -PkgConfigName 'vulkan' -VcpkgPortName 'vulkan-loader'),
    (Get-DependencyVersion -Label 'xxhash' -PkgConfigName 'libxxhash' -VcpkgPortName 'xxhash'),
    (Get-DependencyVersion -Label 'libdovi' -PkgConfigName 'dovi'),
    "",
    "Bundled libplacebo submodules:"
)

$submoduleLines = @()
foreach ($submodule in @(
    "3rdparty/glad",
    "3rdparty/jinja",
    "3rdparty/markupsafe",
    "3rdparty/Vulkan-Headers",
    "3rdparty/fast_float",
    "demos/3rdparty/nuklear"
)) {
    $submodulePath = Join-Path $SourceDir $submodule
    if (Test-Path $submodulePath) {
        $submoduleLines += "${submodule}: $(Get-GitValue -WorkingDirectory $submodulePath -Arguments @('rev-parse', 'HEAD'))"
    }
}

$versionLines += $submoduleLines
Set-Content -Path $versionReportPath -Value ($versionLines -join [Environment]::NewLine)

$buildInfo = @"
libplacebo release: $ReleaseTag
release date: $ReleaseDate
triplet: $Triplet
compiler: clang-cl
meson buildtype: $BuildType
features:
  - vulkan
  - vk-proc-addr
  - opengl
  - gl-proc-addr
  - d3d11
  - glslang
  - shaderc
  - lcms
  - xxhash
  - dovi
  - libdovi
  - demos
"@

Set-Content -Path (Join-Path $binaryRoot "BUILD-INFO.txt") -Value $buildInfo
Set-Content -Path (Join-Path $debugRoot "BUILD-INFO.txt") -Value $buildInfo
Copy-IfExists -From $versionReportPath -To (Join-Path $binaryRoot "DEPENDENCY-VERSIONS.txt") | Out-Null
Copy-IfExists -From $versionReportPath -To (Join-Path $debugRoot "DEPENDENCY-VERSIONS.txt") | Out-Null

Copy-Tree -From $demoConfigSource -To $demoConfigRoot
Set-Content -Path (Join-Path $demoConfigRoot "RELEASE.txt") -Value $buildInfo
Copy-IfExists -From $versionReportPath -To (Join-Path $demoConfigRoot "DEPENDENCY-VERSIONS.txt") | Out-Null

$artifactPrefix = "libplacebo-$ReleaseTag-windows-x64-clangcl"
$binaryZip = Join-Path $ArtifactsDir "$artifactPrefix-binary.zip"
$debugZip = Join-Path $ArtifactsDir "$artifactPrefix-debug.zip"
$demoConfigZip = Join-Path $ArtifactsDir "$artifactPrefix-demo-config.zip"

if (Test-Path $binaryZip) { Remove-Item $binaryZip -Force }
if (Test-Path $debugZip) { Remove-Item $debugZip -Force }
if (Test-Path $demoConfigZip) { Remove-Item $demoConfigZip -Force }

Compress-Archive -Path (Join-Path $binaryRoot "*") -DestinationPath $binaryZip -Force
Compress-Archive -Path (Join-Path $debugRoot "*") -DestinationPath $debugZip -Force
Compress-Archive -Path (Join-Path $demoConfigRoot "*") -DestinationPath $demoConfigZip -Force

Write-Host "Created artifacts:"
Write-Host "  $binaryZip"
Write-Host "  $debugZip"
Write-Host "  $demoConfigZip"
