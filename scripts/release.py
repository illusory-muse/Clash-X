#!/usr/bin/env python3
"""Shared release matrix, candidate file sets and draft checks (Python 3.11+)."""

import argparse
from functools import cache
import hashlib
import json
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parents[1]
ABIS = {
    'prerelease': ('arm64-v8a',),
    'stable': ('arm64-v8a', 'armeabi-v7a', 'x86_64'),
}


@cache
def version() -> tuple[str, int]:
    match = re.search(r'^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$',
                      (ROOT / 'pubspec.yaml').read_text(), re.M)
    if not match:
        raise ValueError('Expected version: X.Y.Z+build in pubspec.yaml')
    return match[1], int(match[2])


def bundles(channel: str):
    """Each non-Android build job and the exact files it contributes."""
    yield {'target': 'source', 'runner': 'ubuntu-24.04'}, ['source.tar.gz']
    yield {'target': 'windows', 'runner': 'windows-2022'}, ['windows-amd64.zip']
    yield {'target': 'web', 'runner': 'ubuntu-24.04'}, ['web-linux-amd64.tar.gz']
    if channel == 'stable':
        yield {'target': 'linux', 'runner': 'ubuntu-22.04'}, ['linux-amd64.tar.gz']
        for target, runner, arch in [('macos-x64', 'macos-15-intel', 'amd64'),
                                     ('macos-arm64', 'macos-15', 'arm64')]:
            yield {'target': target, 'runner': runner, 'arch': arch}, [f'{target}.zip', f'{target}.dmg']


def matrix(channel: str) -> dict:
    android = {'target': 'android', 'runner': 'ubuntu-24.04'}
    return {'include': [android, *(job for job, _ in bundles(channel))]}


def require_files(directory: Path, names) -> list[Path]:
    files = sorted(directory.iterdir())
    if directory.is_symlink() or [p.name for p in files] != sorted(names):
        raise ValueError(f'Unexpected file set in {directory}: {[p.name for p in files]}')
    for file in files:
        if file.is_symlink() or not file.is_file() or not file.stat().st_size:
            raise ValueError(f'Expected a nonempty regular file: {file}')
    return files


def unsigned_apks(channel: str, directory: Path) -> None:
    require_files(directory, [f'app-{abi}-release.apk' for abi in ABIS[channel]])


def apk_names(channel: str) -> list[str]:
    prefix = f'Clash-X-{version()[0]}-android-'
    return [f'{prefix}{abi}.apk' for abi in ABIS[channel]]


def archive_names(channel: str) -> dict[str, list[str]]:
    prefix = f'Clash-X-{version()[0]}-'
    return {job['target']: [prefix + name for name in names] for job, names in bundles(channel)}


def sha256(file: Path) -> str:
    with file.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def manifest(channel: str, run: str, artifacts: Path, signed: Path, dist: Path) -> None:
    if not re.fullmatch(r'[1-9][0-9]*', run):
        raise ValueError('Invalid candidate run ID')
    prefix = f'artifact-{channel}-{run}-'
    targets = archive_names(channel)
    if {p.name for p in artifacts.iterdir()} != {prefix + t for t in [*targets, 'android']}:
        raise ValueError('Missing, extra or mixed candidate artifacts')
    unsigned_apks(channel, artifacts / (prefix + 'android'))
    files = require_files(signed, apk_names(channel))
    for target, names in targets.items():
        files.extend(require_files(artifacts / (prefix + target), names))
    dist.mkdir()
    with (dist / 'SHA256SUMS.txt').open('x', newline='\n') as sums:
        for file in sorted(files, key=lambda p: p.name):
            dest = dist / file.name
            shutil.copyfile(file, dest)
            sums.write(f'{sha256(dest)}  {dest.name}\n')


def check_draft(channel: str, draft: dict, dist: Path, complete: bool) -> None:
    if (draft['draft'] is not True or draft['prerelease'] is not (channel == 'prerelease') or
            draft['tag_name'] != f'v{version()[0]}'):
        raise ValueError('Wrong draft, channel or tag')
    expected_names = apk_names(channel) + [name for group in archive_names(channel).values() for name in group]
    sums = dist / 'SHA256SUMS.txt'
    require_files(dist, [*expected_names, sums.name])
    expected = {name: 'sha256:' + digest for digest, name in
                (line.split('  ') for line in sums.read_text().splitlines())}
    if sorted(expected) != sorted(expected_names):
        raise ValueError('Manifest does not match the release channel')
    expected[sums.name] = 'sha256:' + sha256(sums)
    assets = {a['name']: a['digest'] for a in draft['assets'] if a['state'] == 'uploaded'}
    if len(assets) != len(draft['assets']):
        raise ValueError('Duplicate or unfinished draft assets')
    if not complete:
        # An interrupted upload may have left both the delta and its verified APK.
        for name in expected:
            if name.endswith('.apk'):
                delta = assets.pop(name + '.zst', None)
                if name not in assets and not delta:
                    raise ValueError(f'Missing APK or delta for {name}')
    if not assets.items() <= expected.items() or (complete and assets != expected):
        raise ValueError('Draft asset names or digests differ from the verified manifest')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=ABIS)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('matrix')
    commands.add_parser('unsigned').add_argument('directory', type=Path)
    stage = commands.add_parser('manifest')
    stage.add_argument('run')
    stage.add_argument('artifacts', type=Path)
    stage.add_argument('signed', type=Path)
    stage.add_argument('dist', type=Path)
    draft = commands.add_parser('draft')
    draft.add_argument('json', type=Path)
    draft.add_argument('dist', type=Path)
    draft.add_argument('--complete', action='store_true')
    args = parser.parse_args()
    if args.command == 'matrix':
        print(json.dumps(matrix(args.channel)))
    elif args.command == 'unsigned':
        unsigned_apks(args.channel, args.directory)
        print(' '.join(ABIS[args.channel]))
    elif args.command == 'manifest':
        manifest(args.channel, args.run, args.artifacts, args.signed, args.dist)
    elif args.command == 'draft':
        check_draft(args.channel, json.loads(args.json.read_text()), args.dist, args.complete)
