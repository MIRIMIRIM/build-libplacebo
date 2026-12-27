# Linux x86-64 Release

Use Ubuntu 26.04 with PowerShell 7, Clang 21, CMake, Ninja, Meson, Python 3,
pkgconf, Rust, cargo-c, `libgl-dev` and GLFW's X11 development headers. For
baseline x86-64, pass `-o APT::Architecture-Variants=amd64v1` to `apt-get update`
and `apt-get install` for `libc6-dev`, `libgcc-15-dev`, `libstdc++-15-dev` and Rust.
Set `VCPKG_ROOT` to a bootstrapped vcpkg checkout at the manifest baseline.
To match Windows `v7.387.0-20261227`, run from the repository root.

```sh
out=$(mktemp -d)
git clone --depth 1 -b v7.387.0 --recursive --shallow-submodules https://github.com/haasn/libplacebo "$out/pl"
git clone --depth 1 -b libdovi-3.5.0 https://github.com/quietvoid/dovi_tool "$out/dovi"
CC=clang-21 CXX=clang++-21 VCPKG_BINARY_SOURCES=clear "$VCPKG_ROOT/vcpkg" install \
  --triplet x64-linux-release --x-install-root "$out/deps"
pwsh -File scripts/build-libplacebo.ps1 -SourceDir "$out/pl" -LibdoviSourceDir "$out/dovi" \
  -BuildDir "$out/build" -InstallDir "$out/install" -ArtifactsDir "$out/artifacts" \
  -VcpkgRoot "$VCPKG_ROOT" -VcpkgInstalledRoot "$out/deps" -ReleaseTag v7.387.0 -ReleaseDate 2026-10-25T20:33:16Z
```

Archives, `release/libplacebo.so` and `release/include/` are in `$out/artifacts/`.
