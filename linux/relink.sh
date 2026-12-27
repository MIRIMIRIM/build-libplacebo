#!/usr/bin/env bash
# Run from a directory containing the original PIC inputs or replacements.
set -euo pipefail
clang++-21 -march=x86-64 -shared -static-libstdc++ -static-libgcc \
    -Wl,-soname,libplacebo.so,--version-script=exports.map,--gc-sections \
    -Wl,-z,defs,-z,text,-z,relro,-z,now -Wl,--build-id=sha1 \
    -Wl,--whole-archive libplacebo.a -Wl,--no-whole-archive \
    -Wl,--start-group libdovi.a liblcms2.a libshaderc.a libshaderc_util.a \
    libglslang.a libglslang-default-resource-limits.a libSPIRV.a \
    libSPIRV-Tools-opt.a libSPIRV-Tools.a -Wl,--end-group \
    -pthread -ldl -lm -o libplacebo.so
strip --strip-unneeded libplacebo.so
