#!/usr/bin/env python3
"""Collect the release's locked source archives from the build caches."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tomllib


vcpkg = Path(sys.argv[1])
downloads = Path(os.environ.get('VCPKG_DOWNLOADS', vcpkg / 'downloads'))
cargo = Path(os.environ['CARGO_HOME']) / 'registry/cache'
out = Path('dependency-sources')
(out / 'cargo').mkdir(parents=True)
(out / 'vcpkg').mkdir()


def digest(path, algorithm):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, algorithm).hexdigest()


for package in tomllib.loads(Path('sources/Cargo.lock').read_text())['package']:
    if 'checksum' not in package:
        continue
    name = f"{package['name']}-{package['version']}.crate"
    archive, = cargo.glob('*/' + name)
    if digest(archive, 'sha256') != package['checksum']:
        raise SystemExit(f'Cargo.lock checksum mismatch for {name}')
    shutil.copyfile(archive, out / 'cargo' / name)

# Match by content, since a shared download cache may include unrelated builds.
archives = {digest(p, 'sha512'): p for p in downloads.glob('*.tar.gz')}
ports = []
for metadata in sorted(Path('sources/vcpkg').glob('*.spdx.json')):
    packages = json.loads(metadata.read_text())['packages']
    checksums = [c['checksumValue'] for p in packages for c in p.get('checksums', [])
                 if c['algorithm'] == 'SHA512']
    if not checksums:
        raise SystemExit(f'No source checksum in {metadata}')
    for checksum in checksums:
        if checksum not in archives:
            raise SystemExit(f'Missing source for {metadata} in {downloads}')
        shutil.copy(archives[checksum], out / 'vcpkg')
    ports.append('ports/' + metadata.name.removesuffix('.spdx.json'))

baseline = json.loads(Path('sources/vcpkg.json').read_text())['builtin-baseline']
recipes = (out / 'vcpkg/port-recipes.tar.gz').resolve()
subprocess.run(['git', '-C', vcpkg, 'archive', f'--output={recipes}', baseline,
                'LICENSE.txt', 'triplets/community/x64-linux-release.cmake', *ports], check=True)
