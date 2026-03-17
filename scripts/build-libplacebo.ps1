param(
    [Parameter(Mandatory = $true)]
    [string]$SourceDir,

    [string]$LibdoviSourceDir = "",

    [Parameter(Mandatory = $true)]
    [string]$BuildDir,

    [Parameter(Mandatory = $true)]
    [string]$InstallDir,

    [Parameter(Mandatory = $true)]
    [string]$ArtifactsDir,

    [Parameter(Mandatory = $true)]
    [string]$VcpkgRoot,

    [Parameter(Mandatory = $true)]
    [string]$ReleaseTag,

    [Parameter(Mandatory = $true)]
    [string]$ReleaseDate,

    [string]$Triplet = "x64-windows-static-md",
    [string]$BuildType = "debugoptimized"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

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
        [Parameter(Mandatory = $true)][string]$AliasName
    )

    if (-not (Test-Path $SourcePc)) {
        throw "Required pkg-config file was not found: $SourcePc"
    }

    $content = Get-Content -Path $SourcePc -Raw
    $content = [Regex]::Replace($content, "(?m)^Name:\s*.*$", "Name: $AliasName", 1)
    Set-Content -Path $DestinationPc -Value $content
}

$workspaceRoot = Split-Path -Parent $PSScriptRoot
$demoConfigSource = Join-Path $workspaceRoot "demo-config"

$vcpkgInstalledDir = Join-Path $VcpkgRoot "installed\$Triplet"
$pkgConfExe = Join-Path $vcpkgInstalledDir "tools\pkgconf\pkgconf.exe"
$releasePkgConfigDir = Join-Path $vcpkgInstalledDir "lib\pkgconfig"
$sharePkgConfigDir = Join-Path $vcpkgInstalledDir "share\pkgconfig"
$debugPkgConfigDir = Join-Path $vcpkgInstalledDir "debug\lib\pkgconfig"
$compatPkgConfigRoot = Join-Path $BuildDir "pkgconfig-compat"
$compatReleasePkgConfigDir = Join-Path $compatPkgConfigRoot "lib\pkgconfig"
$compatDebugPkgConfigDir = Join-Path $compatPkgConfigRoot "debug\lib\pkgconfig"

Reset-Directory $BuildDir
Reset-Directory $InstallDir
Reset-Directory $ArtifactsDir
Ensure-Directory $compatReleasePkgConfigDir
Ensure-Directory $compatDebugPkgConfigDir

if (-not (Test-Path $pkgConfExe)) {
    throw "pkgconf.exe was not found under $pkgConfExe"
}

if ($LibdoviSourceDir -ne "") {
    $libdoviManifest = Join-Path $LibdoviSourceDir "dolby_vision\Cargo.toml"
    if (-not (Test-Path $libdoviManifest)) {
        throw "libdovi Cargo manifest was not found: $libdoviManifest"
    }

    Write-Host "Installing libdovi from $LibdoviSourceDir"
    & cargo cinstall `
        --manifest-path $libdoviManifest `
        --release `
        --features capi `
        --library-type staticlib `
        --prefix $vcpkgInstalledDir
}

Write-PkgConfigAlias `
    -SourcePc (Join-Path $releasePkgConfigDir "spirv-cross-c.pc") `
    -DestinationPc (Join-Path $compatReleasePkgConfigDir "spirv-cross-c-shared.pc") `
    -AliasName "spirv-cross-c-shared"

if (Test-Path (Join-Path $debugPkgConfigDir "spirv-cross-c.pc")) {
    Write-PkgConfigAlias `
        -SourcePc (Join-Path $debugPkgConfigDir "spirv-cross-c.pc") `
        -DestinationPc (Join-Path $compatDebugPkgConfigDir "spirv-cross-c-shared.pc") `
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

Write-Host "Building libplacebo $ReleaseTag ($ReleaseDate)"
Write-Host "Using vcpkg triplet: $Triplet"
Write-Host "Using pkg-config path: $pkgConfigPath"

& meson setup $BuildDir $SourceDir `
    "--prefix=$(To-MesonPath $InstallDir)" `
    "--bindir=bin" `
    "--libdir=lib" `
    "--default-library=shared" `
    "--buildtype=$BuildType" `
    "-Db_ndebug=true" `
    "-Dprefer_static=true" `
    "-Dvulkan=enabled" `
    "-Dvk-proc-addr=enabled" `
    "-Dvulkan-sdk=$(To-MesonPath $vcpkgInstalledDir)" `
    "-Dvulkan-registry=$(To-MesonPath $vulkanRegistry)" `
    "-Dopengl=enabled" `
    "-Dgl-proc-addr=enabled" `
    "-Dd3d11=enabled" `
    "-Dglslang=enabled" `
    "-Dshaderc=enabled" `
    "-Dlcms=enabled" `
    "-Dxxhash=enabled" `
    "-Ddovi=enabled" `
    "-Dlibdovi=enabled" `
    "-Ddemos=true" `
    "-Dtests=false" `
    "-Dbench=false" `
    "-Dfuzz=false" `
    "-Dunwind=disabled"

& meson compile -C $BuildDir
& meson install -C $BuildDir --no-rebuild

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
    Copy-PreserveRelative -BaseDir (Join-Path $LibdoviSourceDir "target\release") -Filter "*.pdb" -DestinationRoot (Join-Path $debugRoot "libdovi")
}
Copy-IfExists `
    -From (Join-Path $BuildDir "meson-logs\meson-log.txt") `
    -To (Join-Path $debugRoot "logs\meson-log.txt") | Out-Null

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

Copy-Tree -From $demoConfigSource -To $demoConfigRoot
Set-Content -Path (Join-Path $demoConfigRoot "RELEASE.txt") -Value $buildInfo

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
