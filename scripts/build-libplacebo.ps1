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

    [string]$Triplet = $(if ($IsLinux) { "x64-linux-release" } else { "x64-windows-static" }),
    [string]$BuildType = $(if ($IsLinux) { "release" } else { "debugoptimized" })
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

function Invoke-ExternalLogged {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$LogPath,
        [string[]]$Arguments = @()
    )

    Ensure-Directory (Split-Path -Parent $LogPath)

    & $FilePath @Arguments 2>&1 | Tee-Object -FilePath $LogPath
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
        [Parameter(Mandatory = $true)][string]$AliasName,
        [string[]]$AdditionalLibs = @()
    )

    if (-not (Test-Path $SourcePc)) {
        throw "Required pkg-config file was not found: $SourcePc"
    }

    $sourceContent = Get-Content -Path $SourcePc -Raw
    $content = [Regex]::Replace(
        $sourceContent,
        '(?m)^Name:\s*.+$',
        "Name: $AliasName",
        1
    )

    if ($content -eq $sourceContent) {
        $content = "Name: $AliasName`n$sourceContent"
    }

    if ($AdditionalLibs.Count -gt 0) {
        $additionalLibFlags = ($AdditionalLibs | ForEach-Object { "-l$_" }) -join " "
        $content = [Regex]::Replace(
            $content,
            '(?m)^Libs:\s*([^\r\n]+)\r?$',
            "Libs: `$1 $additionalLibFlags",
            1
        )
    }

    Set-Content -Path $DestinationPc -Value $content
}

function Patch-LibplaceboMesonForClangCl {
    param([Parameter(Mandatory = $true)][string]$ProjectDir)

    $mesonBuildPath = Join-Path $ProjectDir "meson.build"
    if (-not (Test-Path $mesonBuildPath)) {
        throw "libplacebo meson.build was not found: $mesonBuildPath"
    }

    $content = Get-Content -Path $mesonBuildPath -Raw
    $updated = $content
    $flagMap = [ordered]@{
        "-fno-math-errno" = "/clang:-fno-math-errno"
        "-fno-signed-zeros" = "/clang:-fno-signed-zeros"
        "-fno-trapping-math" = "/clang:-fno-trapping-math"
    }

    foreach ($entry in $flagMap.GetEnumerator()) {
        $pattern = "(?<!/clang:)$([Regex]::Escape($entry.Key))"
        $updated = [Regex]::Replace($updated, $pattern, $entry.Value)
    }

    if ($updated -ne $content) {
        Set-Content -Path $mesonBuildPath -Value $updated
    }

    foreach ($entry in $flagMap.GetEnumerator()) {
        $pattern = "(?<!/clang:)$([Regex]::Escape($entry.Key))"
        if ([Regex]::IsMatch($updated, $pattern)) {
            throw "Failed to patch clang-cl-incompatible flag '$($entry.Key)' in $mesonBuildPath"
        }
    }
}

function Patch-LibplaceboWindowsPackaging {
    param([Parameter(Mandatory = $true)][string]$ProjectDir)

    $srcMesonBuildPath = Join-Path $ProjectDir "src\meson.build"
    if (-not (Test-Path $srcMesonBuildPath)) {
        throw "libplacebo src/meson.build was not found: $srcMesonBuildPath"
    }

    $srcContent = Get-Content -Path $srcMesonBuildPath -Raw
    $srcUpdated = [Regex]::Replace($srcContent, '(?m)^\s*soversion:\s*apiver,\r?\n', '')
    if ($srcUpdated -ne $srcContent) {
        Set-Content -Path $srcMesonBuildPath -Value $srcUpdated
    }

    $demosMesonBuildPath = Join-Path $ProjectDir "demos\meson.build"
    if (-not (Test-Path $demosMesonBuildPath)) {
        throw "libplacebo demos/meson.build was not found: $demosMesonBuildPath"
    }

    $demosContent = @"
glfw = dependency('glfw3', required: true)

conf_demos = configuration_data()
conf_demos.set('HAVE_NUKLEAR', false)
conf_demos.set('HAVE_EGL', false)

apis = []

if components.get('vulkan')
  conf_demos.set('HAVE_GLFW_VULKAN', true)
  apis += static_library('glfw-vk',
    dependencies: [libplacebo, libm, glfw, vulkan_headers],
    sources: 'window_glfw.c',
    c_args: ['-DUSE_VK'],
  )
endif

if components.get('opengl')
  conf_demos.set('HAVE_GLFW_OPENGL', true)
  apis += static_library('glfw-gl',
    dependencies: [libplacebo, glfw],
    sources: 'window_glfw.c',
    c_args: '-DUSE_GL',
  )
endif

if components.get('d3d11')
  conf_demos.set('HAVE_GLFW_D3D11', true)
  apis += static_library('glfw-d3d11',
    dependencies: [libplacebo, glfw],
    sources: 'window_glfw.c',
    c_args: '-DUSE_D3D11',
  )
endif

configure_file(
  output: 'config_demos.h',
  configuration: conf_demos,
)

if apis.length() == 0
  error('Colors demo requested but no supported GLFW graphics API backend was found.')
endif

additional_dep = []
if host_machine.system() == 'windows'
  additional_dep += cc.find_library('winmm')
endif

dep = declare_dependency(
  dependencies: [ libplacebo, build_deps ] + additional_dep,
  sources: ['window.c', 'utils.c'],
  link_with: apis,
)

executable('colors', 'colors.c',
  dependencies: [ dep, pl_clock, libm ],
  link_args: link_args,
  link_depends: link_depends,
)
"@
    Set-Content -Path $demosMesonBuildPath -Value $demosContent
}

function Patch-LibplaceboD3D11Warnings {
    param([Parameter(Mandatory = $true)][string]$ProjectDir)

    $d3d11UtilsPath = Join-Path $ProjectDir "src\d3d11\utils.c"
    if (-not (Test-Path $d3d11UtilsPath)) {
        throw "libplacebo src/d3d11/utils.c was not found: $d3d11UtilsPath"
    }

    $content = Get-Content -Path $d3d11UtilsPath -Raw
    if ($content -match 'SAMPLER_FEEDBACK_MIN_MIP_OPAQUE') {
        return
    }

    $needle = "    D3D11_DXGI_ENUM(DXGI_FORMAT_, B4G4R4A4_UNORM);"
    $replacement = @"
    D3D11_DXGI_ENUM(DXGI_FORMAT_, B4G4R4A4_UNORM);
#ifdef DXGI_FORMAT_A4B4G4R4_UNORM
    D3D11_DXGI_ENUM(DXGI_FORMAT_, A4B4G4R4_UNORM);
#endif
#ifdef DXGI_FORMAT_SAMPLER_FEEDBACK_MIN_MIP_OPAQUE
    D3D11_DXGI_ENUM(DXGI_FORMAT_, SAMPLER_FEEDBACK_MIN_MIP_OPAQUE);
#endif
#ifdef DXGI_FORMAT_SAMPLER_FEEDBACK_MIP_REGION_USED_OPAQUE
    D3D11_DXGI_ENUM(DXGI_FORMAT_, SAMPLER_FEEDBACK_MIP_REGION_USED_OPAQUE);
#endif
"@

    $updated = $content.Replace($needle, $replacement.TrimEnd())
    if ($updated -eq $content) {
        throw "Failed to patch DXGI enum warnings in $d3d11UtilsPath"
    }

    Set-Content -Path $d3d11UtilsPath -Value $updated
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

    Invoke-External git (@('-C', $WorkingDirectory) + $Arguments)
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

    # The installed baseline can differ from the vcpkg checkout's current port.
    $manifest = Join-Path $vcpkgInstalledDir "share/$PortName/vcpkg.spdx.json"
    $packages = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).packages
    $port = $packages | Where-Object SPDXID -eq 'SPDXRef-port'
    if (-not $port.versionInfo) { throw "No port version in $manifest" }
    return $port.versionInfo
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

function Initialize-WindowsToolchain {
    $spirvCrossHeaderCandidates = @(
        (Join-Path $vcpkgInstalledDir "include\spirv_cross\spirv_cross_c.h"),
        (Join-Path $vcpkgInstalledDir "include\spirv_cross_c.h")
    )
    $spirvCrossHeader = $spirvCrossHeaderCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($null -eq $spirvCrossHeader) {
        throw "spirv-cross C header was not found. Checked: $($spirvCrossHeaderCandidates -join '; ')"
    }

    $spirvCrossStaticDeps = @(
        "spirv-cross-core",
        "spirv-cross-cpp",
        "spirv-cross-glsl",
        "spirv-cross-hlsl",
        "spirv-cross-msl",
        "spirv-cross-reflect",
        "spirv-cross-util"
    )

    Write-Host "Using SPIRV-Cross C header at $spirvCrossHeader"

    Write-PkgConfigAlias `
        -SourcePc (Join-Path $releasePkgConfigDir "spirv-cross-c.pc") `
        -DestinationPc (Join-Path $releasePkgConfigDir "spirv-cross-c-shared.pc") `
        -AliasName "spirv-cross-c-shared" `
        -AdditionalLibs $spirvCrossStaticDeps

    if (Test-Path (Join-Path $debugPkgConfigDir "spirv-cross-c.pc")) {
        Write-PkgConfigAlias `
            -SourcePc (Join-Path $debugPkgConfigDir "spirv-cross-c.pc") `
            -DestinationPc (Join-Path $debugPkgConfigDir "spirv-cross-c-shared.pc") `
            -AliasName "spirv-cross-c-shared" `
            -AdditionalLibs $spirvCrossStaticDeps
    }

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

    $spirvCrossAliasPc = Join-Path $releasePkgConfigDir "spirv-cross-c-shared.pc"
    Write-Host "Generated pkg-config alias at $spirvCrossAliasPc"
    Get-Content $spirvCrossAliasPc | ForEach-Object { Write-Host "  $_" }

    $spirvCrossPkgVersion = (& $pkgConfExe --modversion spirv-cross-c-shared 2>&1 | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0) {
        throw "pkgconf failed to resolve spirv-cross-c-shared version: $spirvCrossPkgVersion"
    }

    $spirvCrossPkgCflags = (& $pkgConfExe --cflags spirv-cross-c-shared 2>&1 | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0) {
        throw "pkgconf failed to resolve spirv-cross-c-shared cflags: $spirvCrossPkgCflags"
    }

    $spirvCrossPkgLibs = (& $pkgConfExe --libs spirv-cross-c-shared 2>&1 | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0) {
        throw "pkgconf failed to resolve spirv-cross-c-shared libs: $spirvCrossPkgLibs"
    }

    if ($spirvCrossPkgLibs -notmatch '(?:^|\s)-lspirv-cross-core(?:\s|$)') {
        throw "spirv-cross-c-shared libs are incomplete: $spirvCrossPkgLibs"
    }

    Write-Host "spirv-cross-c-shared version: $spirvCrossPkgVersion"
    Write-Host "spirv-cross-c-shared cflags: $spirvCrossPkgCflags"
    Write-Host "spirv-cross-c-shared libs: $spirvCrossPkgLibs"
}

# Build from the same source archives that are shipped for relinking. This keeps
# Linux changes out of the checkout and git describe out of the runtime version.
function Export-LinuxSource([string]$Checkout, [string]$Name) {
    $archive = Join-Path $ArtifactsDir "sources/$Name.tar.gz"
    $destination = Join-Path $InstallDir "upstream/$Name"
    Ensure-Directory (Split-Path -Parent $archive)
    Ensure-Directory $destination
    Invoke-External git @("-C", $Checkout, "archive", "--output=$archive", "HEAD")
    Invoke-External tar @("-xzf", $archive, "-C", $destination)
}

$workspaceRoot = Split-Path -Parent $PSScriptRoot
$demoConfigSource = Join-Path $workspaceRoot "demo-config"
$staticCrt = $Triplet -eq "x64-windows-static"
$vcpkgInstalledDir = (Resolve-Path (Join-Path $VcpkgInstalledRoot $Triplet)).Path
$pkgConfName = if ($IsLinux) { "pkgconf" } else { "pkgconf.exe" }
$pkgConfExe = Join-Path $vcpkgInstalledDir "tools/pkgconf/$pkgConfName"
$releasePkgConfigDir = Join-Path $vcpkgInstalledDir "lib/pkgconfig"
$sharePkgConfigDir = Join-Path $vcpkgInstalledDir "share/pkgconfig"
$debugPkgConfigDir = Join-Path $vcpkgInstalledDir "debug/pkgconfig"
$pkgConfigPath = @($releasePkgConfigDir, $sharePkgConfigDir) -join [IO.Path]::PathSeparator
$libdoviPrefix = $vcpkgInstalledDir
$sourceCheckout = $SourceDir
$doviCheckout = $LibdoviSourceDir

if (-not (Test-Path $pkgConfExe)) {
    throw "pkgconf was not found under $pkgConfExe"
}
if ($IsLinux) {
    if (-not $LibdoviSourceDir -or $Triplet -ne 'x64-linux-release' -or $BuildType -ne 'release') {
        throw 'The Linux x64 Release build requires a libdovi checkout and x64-linux-release.'
    }
    foreach ($dir in @($BuildDir, $InstallDir, $ArtifactsDir)) {
        if (Test-Path $dir) { throw "Output directory already exists: $dir" }
    }
}
Reset-Directory $BuildDir
Reset-Directory $InstallDir
Reset-Directory $ArtifactsDir

if ($IsLinux) {
    $jobs = if ($env:JOBS) { $env:JOBS } else { '3' }
    if ($jobs -notmatch '^[1-9][0-9]*$') { throw 'JOBS must be a positive integer.' }
    $BuildDir = To-MesonPath $BuildDir
    $InstallDir = To-MesonPath $InstallDir
    $ArtifactsDir = To-MesonPath $ArtifactsDir
    Export-LinuxSource $sourceCheckout 'libplacebo'
    foreach ($module in @('Vulkan-Headers', 'fast_float', 'glad', 'jinja', 'markupsafe')) {
        $checkout = Join-Path $sourceCheckout "3rdparty/$module"
        if (-not (Test-Path "$checkout/.git")) { throw "Missing submodule: $checkout" }
        Export-LinuxSource $checkout "libplacebo/3rdparty/$module"
    }
    Export-LinuxSource $doviCheckout 'dovi_tool'
    $SourceDir = "$InstallDir/upstream/libplacebo"
    $LibdoviSourceDir = "$InstallDir/upstream/dovi_tool"
    $libdoviPrefix = "$InstallDir/dovi"
    $env:GIT_CEILING_DIRECTORIES = "$InstallDir/upstream"
    if (-not $env:XCLANG_ROOT) { throw 'Set XCLANG_ROOT to the Linux xclang installation.' }
    $env:CC = "$env:XCLANG_ROOT/bin/clang"
    $env:CXX = "$env:XCLANG_ROOT/bin/clang++"
    if (-not $env:CARGO_HOME) { $env:CARGO_HOME = Join-Path $HOME '.cargo' }
    $env:PKG_CONFIG_PATH = $null
    $env:LD_LIBRARY_PATH = $null
    $pkgConfigPath += ":$libdoviPrefix/lib/pkgconfig"
    $env:PKG_CONFIG_LIBDIR = $pkgConfigPath
    # xxHash adds the vcpkg include directory. Keep the bundled Vulkan headers
    # ahead of it so they match the bundled vk.xml used to generate code.
    $relativeSource = [IO.Path]::GetRelativePath($BuildDir, $SourceDir)
    $env:CFLAGS = "-march=x86-64 -fPIC -g -ffile-prefix-map=$relativeSource=../libplacebo -isystem $vcpkgInstalledDir/include"
    $env:CXXFLAGS = $env:CFLAGS
    $env:LDFLAGS = "-L$vcpkgInstalledDir/lib"
    $env:LIBRARY_PATH = "$vcpkgInstalledDir/lib"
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
        "--prefix", $libdoviPrefix
    )

    if ($LibdoviCargoTargetDir -ne "") {
        $cargoArgs += @("--target-dir", $LibdoviCargoTargetDir)
    }

    Write-Host "Installing libdovi from $LibdoviSourceDir"
    $previousRustFlags = $env:RUSTFLAGS
    $rustFlagsParts = @()
    if ($previousRustFlags) {
        $rustFlagsParts += $previousRustFlags
    }
    if ($staticCrt) {
        # Keep crt-static off host tools such as proc macros.
        $cargoArgs += @("--target", "x86_64-pc-windows-msvc")
        $rustFlagsParts += "-Ctarget-feature=+crt-static"
    }
    if ($IsLinux) {
        Invoke-External cargo @('fetch', '--locked', '--manifest-path', $libdoviManifest)
        $cargoArgs += @('--locked', '--jobs', $jobs, '--meson-paths', '--libdir=lib', '--includedir=include')
        $rustFlagsParts += "-C relocation-model=pic -C target-cpu=x86-64 --remap-path-prefix=$InstallDir/upstream=."
        # Rust panic locations otherwise embed the build user's cache and registry mirror.
        foreach ($registry in Get-ChildItem "$env:CARGO_HOME/registry/src" -Directory) {
            $rustFlagsParts += "--remap-path-prefix=$($registry.FullName)=./crates"
        }
    } else {
        $rustFlagsParts += "-Adead_code"
    }
    $env:RUSTFLAGS = $rustFlagsParts -join " "
    try {
        Invoke-External -FilePath "cargo" -Arguments $cargoArgs
    } finally {
        if ($null -eq $previousRustFlags) {
            Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
        } else {
            $env:RUSTFLAGS = $previousRustFlags
        }
    }
}

$env:PKG_CONFIG = $pkgConfExe
$vulkanRegistry = Join-Path $SourceDir "3rdparty/Vulkan-Headers/registry/vk.xml"

if (-not (Test-Path $vulkanRegistry)) {
    throw "Bundled Vulkan registry was not found: $vulkanRegistry"
}

$compileArgs = @('compile', '-C', $BuildDir)
if ($IsLinux) {
    # Aegisub omits get_proc_addr. Keep the fallback without opening GL libraries
    # or linking libvulkan.so until upstream supports host-only lookup.
    Invoke-External git @('-C', $SourceDir, 'apply', "$workspaceRoot/linux/host-gpu.patch")
    $platformArgs = @('--default-library=static', '--wrap-mode=nofallback', '-Db_staticpic=true',
                      '-Dprefer_static=true', '-Dd3d11=disabled', '-Ddemos=false')
    $compileArgs += @('-j', $jobs)
} else {
    $env:PKG_CONFIG_PATH = $pkgConfigPath
    Initialize-WindowsToolchain
    Patch-LibplaceboMesonForClangCl -ProjectDir $SourceDir
    Patch-LibplaceboWindowsPackaging -ProjectDir $SourceDir
    Patch-LibplaceboD3D11Warnings -ProjectDir $SourceDir
    $workgroupPatch = & "$PSScriptRoot/patch-d3d11-workgroups.ps1" -SourceDir $SourceDir
    Write-Host "D3D11 workgroup alignment patch: $workgroupPatch"
    $vsCrt = if ($staticCrt) { "mt" } else { "md" }
    $platformArgs = @('--default-library=shared', "-Db_vscrt=$vsCrt", '-Dd3d11=enabled', '-Ddemos=true')
}

Write-Host "Building libplacebo $ReleaseTag ($ReleaseDate)"
Write-Host "Using vcpkg triplet: $Triplet"
Write-Host "Using pkg-config path: $pkgConfigPath"

$compileLogPath = Join-Path $BuildDir "meson-logs\compile.log"
$installLogPath = Join-Path $BuildDir "meson-logs\install.log"

$mesonArgs = @(
    "setup", $BuildDir, $SourceDir,
    "--prefix=$(To-MesonPath $InstallDir)",
    "--bindir=bin",
    "--libdir=lib",
    "--buildtype=$BuildType",
    "-Db_ndebug=true",
    "-Dvulkan=enabled",
    "-Dvk-proc-addr=enabled",
    "-Dvulkan-sdk=$(To-MesonPath $vcpkgInstalledDir)",
    "-Dvulkan-registry=$(To-MesonPath $vulkanRegistry)",
    "-Dopengl=enabled",
    "-Dgl-proc-addr=enabled",
    "-Dglslang=enabled",
    "-Dshaderc=enabled",
    "-Dlcms=enabled",
    "-Dxxhash=enabled",
    "-Ddovi=enabled",
    "-Dlibdovi=enabled",
    "-Dtests=false",
    "-Dbench=false",
    "-Dfuzz=false",
    "-Dunwind=disabled"
)

Invoke-External -FilePath "meson" -Arguments ($mesonArgs + $platformArgs)
Invoke-ExternalLogged -FilePath "meson" -LogPath $compileLogPath -Arguments $compileArgs
Invoke-ExternalLogged -FilePath "meson" -LogPath $installLogPath -Arguments @("install", "-C", $BuildDir, "--no-rebuild")

$versionReportPath = Join-Path $ArtifactsDir "dependency-versions.txt"
$versionLines = @(
    "libplacebo tag: $ReleaseTag",
    $(if ($IsLinux) { "Linux GPU lookup: host-gpu.patch" } else { "D3D11 workgroup alignment patch: $workgroupPatch" }),
    "libplacebo release date: $ReleaseDate",
    "libplacebo commit: $(Get-GitValue -WorkingDirectory $sourceCheckout -Arguments @('rev-parse', 'HEAD'))",
    "libdovi tag: $(if ($LibdoviSourceDir -ne '') { Get-GitValue -WorkingDirectory $doviCheckout -Arguments @('describe', '--tags', '--exact-match', '--match=libdovi-*') } else { 'disabled' })",
    "libdovi commit: $(if ($LibdoviSourceDir -ne '') { Get-GitValue -WorkingDirectory $doviCheckout -Arguments @('rev-parse', 'HEAD') } else { 'disabled' })",
    "vcpkg commit: $(Get-GitValue -WorkingDirectory $VcpkgRoot -Arguments @('rev-parse', 'HEAD'))",
    "triplet: $Triplet",
    "meson: $(Get-CommandVersion -FilePath 'meson')",
    "ninja: $(Get-CommandVersion -FilePath 'ninja')",
    $(if ($IsLinux) { Get-CommandVersion -FilePath "$env:XCLANG_ROOT/bin/xclang" } else { "$($env:CC): $(Get-CommandVersion -FilePath $env:CC)" }),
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
    $submodulePath = Join-Path $sourceCheckout $submodule
    if (Test-Path (Join-Path $submodulePath ".git")) {
        $submoduleLines += "${submodule}: $(Get-GitValue -WorkingDirectory $submodulePath -Arguments @('rev-parse', 'HEAD'))"
    }
}

$versionLines += $submoduleLines
Set-Content -Path $versionReportPath -Value ($versionLines -join [Environment]::NewLine)

if ($IsLinux) {
    Invoke-External bash @("$workspaceRoot/linux/package.sh", $InstallDir, $ArtifactsDir,
                           $VcpkgRoot, $vcpkgInstalledDir, $ReleaseTag)
    return
}

$binaryRoot = Join-Path $ArtifactsDir "binary"
$debugRoot = Join-Path $ArtifactsDir "debug"
$demoConfigRoot = Join-Path $ArtifactsDir "demo-config"
$runtimeBinDir = Join-Path $binaryRoot "bin"
$demoBinaryDir = Join-Path $binaryRoot "demo"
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

Get-ChildItem -Path $binaryRoot -Recurse -Filter "*.pdb" -File | Remove-Item -Force
$binaryLibDir = Join-Path $binaryRoot "lib"
if (Test-Path $binaryLibDir) {
    Remove-Item -Recurse -Force $binaryLibDir
}
$binaryVulkanLoader = Join-Path $runtimeBinDir "vulkan-1.dll"
if (Test-Path $binaryVulkanLoader) {
    Remove-Item -Force $binaryVulkanLoader
}

$publicHeaderDir = Join-Path $binaryRoot "include\libplacebo"
if (-not (Test-Path $publicHeaderDir)) {
    throw "Public libplacebo C API headers were not packaged under $publicHeaderDir"
}

$runtimeDllPath = Join-Path $runtimeBinDir "libplacebo.dll"
if (-not (Test-Path $runtimeDllPath)) {
    $detectedDlls = @(
        Get-ChildItem -Path $runtimeBinDir -Filter "libplacebo*.dll" -File -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Name }
    )
    throw "Expected Windows runtime DLL at $runtimeDllPath. Found: $($detectedDlls -join ', ')"
}

if ($staticCrt) {
    $dependencies = Invoke-External -FilePath "dumpbin" -Arguments @("/nologo", "/dependents", $runtimeDllPath)
    $dependencies | Write-Host
    $crtImports = $dependencies -match '^\s*(?:msvcp|msvcr|vcruntime|concrt|vcomp|ucrtbase|api-ms-win-crt-)[^\s]*\.dll\s*$'
    if ($crtImports) {
        throw "Unexpected CRT imports in libplacebo.dll: $($crtImports.Trim() -join ', ')"
    }
}

$demoNames = @(
    "colors.exe"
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
if ($LibdoviSourceDir -ne "") {
    $libdoviPdbRoot = if ($LibdoviCargoTargetDir -ne "") { Join-Path $LibdoviCargoTargetDir "release" } else { Join-Path $LibdoviSourceDir "target\release" }
    Copy-PreserveRelative -BaseDir $libdoviPdbRoot -Filter "*.pdb" -DestinationRoot (Join-Path $debugRoot "libdovi")
}
Copy-IfExists `
    -From (Join-Path $BuildDir "meson-logs\meson-log.txt") `
    -To (Join-Path $debugRoot "logs\meson-log.txt") | Out-Null
Copy-IfExists `
    -From $compileLogPath `
    -To (Join-Path $debugRoot "logs\compile.log") | Out-Null
Copy-IfExists `
    -From $installLogPath `
    -To (Join-Path $debugRoot "logs\install.log") | Out-Null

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
