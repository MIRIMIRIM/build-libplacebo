#!/usr/bin/env bash
# Package the PIC archives and SDK built by scripts/build-libplacebo.ps1.
set -euo pipefail
export LC_ALL=C
repo=$(cd "$(dirname "$0")/.." && pwd -P)
install=$1
out=$2
vcpkg=$(realpath -e "$3")
deps=$4
tag=$5
pl="$install/upstream/libplacebo"
dovi="$install/upstream/dovi_tool/dolby_vision"
cd "$out"
mkdir release relink demo debug
split_debug() {
    local file=$1 symbols="debug/${1##*/}.debug"
    llvm-objcopy --only-keep-debug "$file" "$symbols"
    llvm-strip --strip-unneeded "$file"
    llvm-objcopy --add-gnu-debuglink="$symbols" "$file"
}
cp -R "$install/include" release/
cp -R "$pl"/3rdparty/Vulkan-Headers/include/{vulkan,vk_video} release/include/
cp "$install"/{lib/libplacebo.a,dovi/lib/libdovi.a} \
    "$deps"/lib/{liblcms2,libshaderc,libshaderc_util,libglslang,libglslang-default-resource-limits,libSPIRV,libSPIRV-Tools-opt,libSPIRV-Tools}.a \
    "$repo"/linux/{relink.sh,exports.map} relink/
(cd relink && bash relink.sh)
mv relink/libplacebo.so release/
split_debug release/libplacebo.so
python3 "$repo/linux/verify.py" release "$tag" | tee release/ELF.txt

# As on Windows, build only the GLFW colors demo. Link it against the final provider.
printf '%s\n' '#define HAVE_GLFW_OPENGL 1' '#define HAVE_GLFW_VULKAN 1' > "$install/config_demos.h"
flags=(-std=gnu11 -g -O3 -DNDEBUG -march=x86-64 -I"$install" -Irelease/include -I"$pl/src" -I"$deps/include")
for backend in GL VK; do
    "$CC" "${flags[@]}" -DUSE_$backend -c "$pl/demos/window_glfw.c" -o "$install/$backend.o"
done
"$CC" "${flags[@]}" "$pl"/demos/{colors,window,utils}.c "$install"/{GL,VK}.o "$deps/lib/libglfw3.a" \
    -Lrelease -lplacebo -Wl,-rpath,'$ORIGIN/../release' -Wl,--build-id=sha1 -lm -ldl -pthread -o demo/colors
split_debug demo/colors

release="$out/release"
licenses="$release/share/licenses"
sources="$out/sources"
cp -R "$repo/linux" "$repo/vcpkg.json" "$sources/"
install -Dm644 "$repo/scripts/build-libplacebo.ps1" "$sources/scripts/build-libplacebo.ps1"
cp dependency-versions.txt release/DEPENDENCY-VERSIONS.txt
for name in Vulkan-Headers fast_float glad jinja markupsafe; do
    mkdir -p "$licenses/libplacebo/3rdparty/$name"
    cp -R "$pl/3rdparty/$name"/LICENSE* "$licenses/libplacebo/3rdparty/$name/"
done
install -Dm644 "$pl/demos/LICENSE" "$licenses/colors/LICENSE"
install -Dm644 "$pl/LICENSE" "$licenses/libplacebo/LICENSE"
install -Dm644 "$dovi/LICENSE" "$licenses/libdovi/LICENSE"
cp "$dovi/Cargo.lock" "$sources/"
cp /usr/share/common-licenses/{Apache-2.0,GPL-3,LGPL-2.1} "$licenses/"
install -Dm644 /usr/share/doc/rustc/copyright "$licenses/rustc/copyright"
cp -R "$XCLANG_ROOT/share/licenses/"{glibc,llvm-project/{compiler-rt,libcxx,libcxxabi,libunwind}} "$licenses/"
for port in "$deps"/share/*/vcpkg.spdx.json; do
    port=$(basename "$(dirname "$port")")
    install -Dm644 "$deps/share/$port/copyright" "$licenses/$port/copyright"
    install -Dm644 "$deps/share/$port/vcpkg.spdx.json" "$sources/vcpkg/$port.spdx.json"
done
(
    cd "$dovi"
    cargo tree --locked --offline --features capi --edges normal --prefix none --format '{p} {l}' \
        | sed -e 's/ (\*)$//' -e '/^dolby_vision /d' | sort -u > "$release/RUST-DEPENDENCIES.txt"
)
while read -r crate version license; do
    id="$crate-${version#v}"
    mkdir -p "$licenses/crates/$id"
    cp -R "$CARGO_HOME"/registry/src/*/"$id"/LICENSE* "$licenses/crates/$id/"
done < "$release/RUST-DEPENDENCIES.txt"
{
    echo 'Linux x86-64 baseline, Release, PIC, dynamic glibc, static C++ runtime'
    echo 'OpenGL and Vulkan use graphics APIs provided by the host.'
    echo 'GLFW provides the colors demo. SPIRV-Cross is used by D3D11 on Windows.'
    grep '^#define PL_HAVE_' "$release/include/libplacebo/config.h"
    grep -m1 '^#define VK_HEADER_VERSION ' "$release/include/vulkan/vulkan_core.h"
    xclang --version | sed -n '1p'
    ld.lld --version
    awk '/^Package:/ {pkg=$2} /^Version:/ {print pkg,$2}' "$deps/../vcpkg/status"
} > "$release/BUILD-INFO.txt"

python3 "$repo/linux/dependency-sources.py" "$vcpkg"
prefix="libplacebo-$tag-linux-x86_64"
tar_opts=(--sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner)
tar "${tar_opts[@]}" -czf "$prefix-binary.tar.gz" release demo
tar "${tar_opts[@]}" -czf "$prefix-debug.tar.gz" debug
