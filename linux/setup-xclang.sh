#!/usr/bin/env bash
# Unpack a private toolchain so host headers never replace the target libc.
set -euo pipefail
root=${1:?Specify a new destination for xclang}
version=23.1.6.1
sha=6d46d5fc5b56c88f2529d7318f886b3dfa790e384a8ec42dfbc33d58af10eb7e
target=x86_64-unknown-linux-gnu
mkdir "$root"
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -fsSL --retry 3 --max-time 900 -o "$archive" \
    "https://github.com/clice-io/xclang/releases/download/$version/xclang-$version-$target.tar.xz"
echo "$sha  $archive" | sha256sum -c -
tar -xf "$archive" --strip-components=1 -C "$root"
# GLFW needs the system graphics headers, but not the host glibc headers.
ln -s /usr/include/{GL,X11,xcb,KHR} "$root/$target/usr/include/"
"$root/bin/xclang" --version
