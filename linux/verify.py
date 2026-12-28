#!/usr/bin/env python3
"""Check the packaged library's runtime dependencies and public ABI."""
import ctypes
from pathlib import Path
import re
from subprocess import check_output
import sys


root = Path(sys.argv[1]).resolve()
so = root / 'libplacebo.so'
tag = sys.argv[2]
elf = check_output(['readelf', '-dVW', so], text=True)
needed = set(re.findall(r'\(NEEDED\).*?\[(.*?)\]', elf))
allowed = {'libc.so.6', 'libm.so.6', 'libmvec.so.1', 'libpthread.so.0',
           'libdl.so.2', 'librt.so.1', 'ld-linux-x86-64.so.2'}
if 'libc.so.6' not in needed or needed - allowed or re.search(r'\((RPATH|RUNPATH|TEXTREL)\)', elf):
    raise SystemExit(f'Unexpected dynamic dependencies or search paths in {so}: {needed}')

versions = re.findall(r'Name: (\S+)', elf)
if not versions or not all(re.fullmatch(r'GLIBC_[0-9]+(?:\.[0-9]+)+', v) for v in versions):
    raise SystemExit(f'Unexpected symbol versions {versions}')
minimum = max(tuple(map(int, v[6:].split('.'))) for v in versions)
if minimum > (2, 28):
    raise SystemExit(f'GLIBC requirement too new {minimum}')

exports = {s.split()[0] for s in check_output(['nm', '-DP', '--defined-only', so], text=True).splitlines()}
private = {s for s in exports if not s.startswith('pl_')}
if private:
    raise SystemExit(f'Exported private symbols {private}')
imports = check_output(['nm', '-DP', '--undefined-only', so], text=True)
if re.search(r'^(dlopen|dlmopen)(@| )', imports, re.M):
    raise SystemExit('Unexpected dynamic library loader')

api = tag.split('.')[1]
config = (root / 'include/libplacebo/config.h').read_text()
lib = ctypes.CDLL(str(so))
lib.pl_version.restype = ctypes.c_char_p
if (lib.pl_version().decode() != tag or f'pl_log_create_{api}' not in exports
        or f'#define PL_API_VER {api}\n' not in config):
    raise SystemExit(f'Library or header version mismatch for {tag}')
print(f'{tag} API {api}, {len(exports)} public symbols')
print('GLIBC_' + '.'.join(map(str, minimum)), 'DT_NEEDED', *sorted(needed))
