# Linux x86-64 Release

Use Ubuntu 26.04 with PowerShell 7, CMake, Ninja, Meson, Python 3, binutils,
pkgconf, Rust, cargo-c, curl, xz-utils, libgl-dev and GLFW's X11 development
headers. Use the workflow's amd64v1 APT setting for the Rust runtime.
The setup script verifies xclang and installs it in a new directory. Its
Linux sysroot targets glibc 2.17 and provides LLVM's static C++ runtime.
The release check accepts glibc symbol versions through 2.28.
Set `VCPKG_ROOT` to a bootstrapped vcpkg checkout at the manifest baseline.
To match Windows `v7.387.0-20261227`, run from the repository root.

```sh
out=$(mktemp -d)
export XCLANG_ROOT="$out/xclang" VCPKG_OVERLAY_TRIPLETS="$PWD/linux"
bash linux/setup-xclang.sh "$XCLANG_ROOT"
export PATH="$XCLANG_ROOT/bin:$PATH" CC="$XCLANG_ROOT/bin/clang" CXX="$XCLANG_ROOT/bin/clang++"
git clone --depth 1 -b v7.387.0 --recursive --shallow-submodules https://github.com/haasn/libplacebo "$out/pl"
git clone --depth 1 -b libdovi-3.5.0 https://github.com/quietvoid/dovi_tool "$out/dovi"
VCPKG_BINARY_SOURCES=clear "$VCPKG_ROOT/vcpkg" install \
  --triplet x64-linux-release --x-install-root "$out/deps"
pwsh -File scripts/build-libplacebo.ps1 -SourceDir "$out/pl" -LibdoviSourceDir "$out/dovi" \
  -BuildDir "$out/build" -InstallDir "$out/install" -ArtifactsDir "$out/artifacts" \
  -VcpkgRoot "$VCPKG_ROOT" -VcpkgInstalledRoot "$out/deps" -ReleaseTag v7.387.0 -ReleaseDate 2026-10-25T20:33:16Z
```

The two archives in `$out/artifacts/` are published alongside the Windows builds.
The binary archive contains `release/libplacebo.so`, headers, notices, build
metadata and `demo/colors`. The debug archive contains matching `.debug` files.
Place each file beside its binary for GDB to find it through `.gnu_debuglink`.
Source and relink inputs stay in the local build directory. The release job
generates one `SHA256SUMS` for both platforms.
