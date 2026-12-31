#!/usr/bin/env python3
"""Shared release matrix, candidate file sets and GitHub release checks (Python 3.11+)."""

import argparse
from datetime import datetime
from functools import cache
import hashlib
import json
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parents[1]
ABIS = {channel: ('arm64-v8a',) for channel in ('stable', 'prerelease')}
LINUX_ARCHES = ('amd64', 'arm64')
SCOPES = ('all', 'non-macos', 'macos')
MACOS_TARGETS = ('macos-x64', 'macos-arm64')
MACOS_PENDING_NOTE = 'macOS 版本将在非 macOS 版本验证通过后补充发布。'
PENDING_LINE = f'> {MACOS_PENDING_NOTE}'


@cache
def version() -> tuple[str, int]:
    match = re.search(r'^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$',
                      (ROOT / 'pubspec.yaml').read_text(), re.M)
    if not match:
        raise ValueError('Expected version: X.Y.Z+build in pubspec.yaml')
    return match[1], int(match[2])


def bundles(scope='all'):
    """Each non-Android build job and the exact files it contributes."""
    if scope not in SCOPES:
        raise ValueError(f'Unknown build scope: {scope}')
    jobs = [
        ({'target': 'source', 'runner': 'ubuntu-24.04'}, ['source.tar.gz']),
        ({'target': 'windows', 'runner': 'windows-2022'}, ['windows-amd64.zip']),
    ]
    # Fork divergence: Web builds one archive per native runner
    # (concord is not cross-compiled); see docs/upstream-divergence.md.
    for arch in LINUX_ARCHES:
        runner = 'ubuntu-24.04-arm' if arch == 'arm64' else 'ubuntu-24.04'
        jobs.append(({'target': f'web-{arch}', 'runner': runner, 'arch': arch},
                     [f'web-linux-{arch}.tar.gz']))
    for arch in LINUX_ARCHES:
        target = f'linux-{arch}'
        runner = 'ubuntu-22.04-arm' if arch == 'arm64' else 'ubuntu-22.04'
        jobs.append(({'target': target, 'runner': runner, 'arch': arch}, [f'{target}.tar.gz']))
    for target, runner, arch in [('macos-x64', 'macos-15-intel', 'amd64'),
                                 ('macos-arm64', 'macos-15', 'arm64')]:
        jobs.append(({'target': target, 'runner': runner, 'arch': arch},
                     [f'{target}.zip', f'{target}.dmg']))
    for job, names in jobs:
        macos = job['target'] in MACOS_TARGETS
        if scope == 'all' or macos == (scope == 'macos'):
            yield job, names


def matrix(scope='all') -> dict:
    if scope not in SCOPES:
        raise ValueError(f'Unknown build scope: {scope}')
    android = {'target': 'android', 'runner': 'ubuntu-24.04'}
    jobs = [job for job, _ in bundles(scope)]
    return {'include': ([android] if scope != 'macos' else []) + jobs}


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


def archive_names(scope='all') -> dict[str, list[str]]:
    if scope not in SCOPES:
        raise ValueError(f'Unknown build scope: {scope}')
    prefix = f'Clash-X-{version()[0]}-'
    return {job['target']: [prefix + name for name in names] for job, names in bundles(scope)}


def release_files(channel: str, scope='all') -> list[str]:
    names = apk_names(channel) if scope != 'macos' else []
    return names + [name for group in archive_names(scope).values() for name in group]


def sha256(file: Path) -> str:
    with file.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def _write_manifest(files, dist: Path) -> None:
    dist.mkdir()
    with (dist / 'SHA256SUMS.txt').open('x', newline='\n') as sums:
        for file in sorted(files, key=lambda p: p.name):
            dest = dist / file.name
            shutil.copyfile(file, dest)
            sums.write(f'{sha256(dest)}  {dest.name}\n')


def manifest(channel: str, run: str, artifacts: Path, signed: Path, dist: Path, scope='all') -> None:
    if scope not in ('all', 'non-macos'):
        raise ValueError('Use manifest-macos to combine macOS artifacts with an existing release')
    if not re.fullmatch(r'[1-9][0-9]*', run):
        raise ValueError('Invalid candidate run ID')
    prefix = f'artifact-{channel}-{run}-'
    targets = archive_names(scope)
    expected_artifacts = [*targets, 'android']
    if {p.name for p in artifacts.iterdir()} != {prefix + t for t in expected_artifacts}:
        raise ValueError('Missing, extra or mixed candidate artifacts')
    unsigned_apks(channel, artifacts / (prefix + 'android'))
    files = require_files(signed, apk_names(channel))
    for target, names in targets.items():
        files.extend(require_files(artifacts / (prefix + target), names))
    _write_manifest(files, dist)


def manifest_macos(channel: str, run: str, artifacts: Path, existing: Path, dist: Path) -> None:
    if not re.fullmatch(r'[1-9][0-9]*', run):
        raise ValueError('Invalid candidate run ID')
    prefix = f'artifact-{channel}-{run}-'
    mac_targets = archive_names('macos')
    if {p.name for p in artifacts.iterdir()} != {prefix + t for t in mac_targets}:
        raise ValueError('Missing, extra or mixed macOS candidate artifacts')
    mac_files = {}
    for target, names in mac_targets.items():
        for file in require_files(artifacts / (prefix + target), names):
            mac_files[file.name] = file
    non_macos_names = release_files(channel, 'non-macos')
    allowed = set(non_macos_names) | set(mac_files) | {'SHA256SUMS.txt'}
    if existing.is_symlink() or not existing.is_dir():
        raise ValueError('Expected an existing release directory')
    entries = sorted(existing.iterdir())
    for file in entries:
        if file.is_symlink() or not file.is_file() or not file.stat().st_size:
            raise ValueError(f'Expected a nonempty regular file: {file}')
    names = [p.name for p in entries]
    if not set(names) <= allowed:
        raise ValueError(f'Unexpected file in existing release: {sorted(set(names) - allowed)}')
    required = set(non_macos_names) | {'SHA256SUMS.txt'}
    if not required <= set(names):
        raise ValueError('Missing non-macOS release files')
    by_name = {p.name: p for p in entries}
    for name, artifact in mac_files.items():
        if name in by_name and sha256(by_name[name]) != sha256(artifact):
            raise ValueError(f'Existing macOS asset differs from candidate: {name}')
    files = [by_name[name] for name in non_macos_names] + list(mac_files.values())
    _write_manifest(files, dist)


def check_release_identity(channel: str, release: dict) -> None:
    if release['prerelease'] is not (channel == 'prerelease') or release['tag_name'] != f'v{version()[0]}':
        raise ValueError('Wrong release channel or tag')


def _has_publish_marker(body: str) -> bool:
    return re.search(r'<!-- clashx-publish-run: [1-9][0-9]* -->\s*$', body) is not None


def check_draft(channel: str, draft: dict, dist: Path, complete: bool, scope='all') -> None:
    if draft['draft'] is not True or draft.get('published_at') is not None:
        raise ValueError('Expected an unpublished draft')
    check_release(channel, draft, dist, complete, scope)


def check_fresh(pages: list, release: dict | None = None) -> None:
    # GitHub's /latest excludes prereleases. Inspect every page, not draft order.
    current = tuple(map(int, version()[0].split('.')))
    for page in pages:
        for other in page:
            if other['draft'] or other is release:
                continue
            tag = re.fullmatch(r'v([0-9]+)\.([0-9]+)\.([0-9]+)', other['tag_name'])
            if tag and tuple(map(int, tag.groups())) >= current:
                raise ValueError('Refusing to publish an older or duplicate version')
            if release and datetime.fromisoformat(other['published_at']) >= datetime.fromisoformat(release['published_at']):
                raise ValueError('Refusing to push an older or ambiguous release to GHCR')


def check_published(channel: str, release_id: str, run_id: str, created: str, pages: list, dist: Path,
                    scope='all') -> None:
    public = [r for page in pages for r in page if r['draft'] is False]
    matches = [r for r in public if str(r['id']) == release_id]
    if len(matches) != 1:
        raise ValueError('Expected the original release ID to be public')
    release = matches[0]
    if not release['published_at']:
        raise ValueError('Missing publication time')
    published_at = datetime.fromisoformat(release['published_at'])
    if published_at <= datetime.fromisoformat(created):
        raise ValueError('Release was already public when the publish run was created')
    marker = f'<!-- clashx-publish-run: {run_id} -->'
    if not (release.get('body') or '').rstrip().endswith(marker):
        raise ValueError('Release was not published by this workflow run')
    check_release(channel, release, dist, complete=True, scope=scope)
    check_fresh(pages, release)


def check_macos_source(channel: str, release_id: str, release: dict) -> None:
    if release.get('draft') is not False or not release.get('published_at'):
        raise ValueError('Expected a published release for the macOS stage')
    if str(release.get('id')) != release_id:
        raise ValueError('Wrong release ID')
    check_release_identity(channel, release)
    if not _has_publish_marker(release.get('body') or ''):
        raise ValueError('Release was not published by the non-macOS stage')
    assets = release.get('assets') or []
    if any(a.get('state') != 'uploaded' for a in assets):
        raise ValueError('Duplicate or unfinished release assets')
    names = [a['name'] for a in assets]
    if len(names) != len(set(names)):
        raise ValueError('Duplicate or unfinished release assets')
    allowed = set(release_files(channel, 'all')) | {'SHA256SUMS.txt'}
    if not set(names) <= allowed:
        raise ValueError('Unexpected release assets')
    required = set(release_files(channel, 'non-macos')) | {'SHA256SUMS.txt'}
    if not required <= set(names):
        raise ValueError('Missing non-macOS release assets')


def check_macos_published(channel: str, release_id: str, pages: list, dist: Path) -> None:
    public = [r for page in pages for r in page if r['draft'] is False]
    matches = [r for r in public if str(r['id']) == release_id]
    if len(matches) != 1:
        raise ValueError('Expected the original release ID to be public')
    release = matches[0]
    check_release_identity(channel, release)
    if not release.get('published_at'):
        raise ValueError('Missing publication time')
    body = release.get('body') or ''
    if PENDING_LINE in body:
        raise ValueError('Release still contains the macOS pending notice')
    if not _has_publish_marker(body):
        raise ValueError('Release was not published by the non-macOS stage')
    check_release(channel, release, dist, complete=True, scope='all')
    check_fresh(pages, release)


def check_release(channel: str, release: dict, dist: Path, complete: bool, scope='all') -> None:
    check_release_identity(channel, release)
    expected_names = release_files(channel, scope)
    sums = dist / 'SHA256SUMS.txt'
    require_files(dist, [*expected_names, sums.name])
    expected = {name: 'sha256:' + digest for digest, name in
                (line.split('  ') for line in sums.read_text().splitlines())}
    if sorted(expected) != sorted(expected_names):
        raise ValueError('Manifest does not match the release channel')
    expected[sums.name] = 'sha256:' + sha256(sums)
    assets = {a['name']: a['digest'] for a in release['assets'] if a['state'] == 'uploaded'}
    if len(assets) != len(release['assets']):
        raise ValueError('Duplicate or unfinished release assets')
    if not complete:
        # An interrupted upload may have left both the delta and its verified APK.
        for name in expected:
            if name.endswith('.apk'):
                delta = assets.pop(name + '.zst', None)
                if name not in assets and not delta:
                    raise ValueError(f'Missing APK or delta for {name}')
    if not assets.items() <= expected.items() or (complete and assets != expected):
        raise ValueError('Release asset names or digests differ from the verified manifest')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=ABIS)
    commands = parser.add_subparsers(dest='command', required=True)
    matrix_command = commands.add_parser('matrix')
    matrix_command.add_argument('scope', nargs='?', default='all', choices=SCOPES)
    commands.add_parser('unsigned').add_argument('directory', type=Path)
    commands.add_parser('pending-note')
    stage = commands.add_parser('manifest')
    stage.add_argument('run')
    stage.add_argument('artifacts', type=Path)
    stage.add_argument('signed', type=Path)
    stage.add_argument('dist', type=Path)
    stage.add_argument('--scope', default='all', choices=('all', 'non-macos'))
    macos_stage = commands.add_parser('manifest-macos')
    macos_stage.add_argument('run')
    macos_stage.add_argument('artifacts', type=Path)
    macos_stage.add_argument('existing', type=Path)
    macos_stage.add_argument('dist', type=Path)
    draft = commands.add_parser('draft')
    draft.add_argument('json', type=Path)
    draft.add_argument('dist', type=Path)
    draft.add_argument('--complete', action='store_true')
    draft.add_argument('--scope', default='all', choices=SCOPES)
    commands.add_parser('fresh').add_argument('pages', type=Path)
    published = commands.add_parser('published')
    published.add_argument('release_id')
    published.add_argument('run_id')
    published.add_argument('created')
    published.add_argument('pages', type=Path)
    published.add_argument('dist', type=Path)
    published.add_argument('--scope', default='all', choices=SCOPES)
    macos_source = commands.add_parser('macos-source')
    macos_source.add_argument('release_id')
    macos_source.add_argument('json', type=Path)
    macos_published = commands.add_parser('macos-published')
    macos_published.add_argument('release_id')
    macos_published.add_argument('pages', type=Path)
    macos_published.add_argument('dist', type=Path)
    args = parser.parse_args()
    if args.command == 'matrix':
        print(json.dumps(matrix(args.scope)))
    elif args.command == 'unsigned':
        unsigned_apks(args.channel, args.directory)
        print(' '.join(ABIS[args.channel]))
    elif args.command == 'pending-note':
        print(PENDING_LINE)
    elif args.command == 'manifest':
        manifest(args.channel, args.run, args.artifacts, args.signed, args.dist, args.scope)
    elif args.command == 'manifest-macos':
        manifest_macos(args.channel, args.run, args.artifacts, args.existing, args.dist)
    elif args.command == 'draft':
        check_draft(args.channel, json.loads(args.json.read_text()), args.dist, args.complete, args.scope)
    elif args.command == 'fresh':
        check_fresh(json.loads(args.pages.read_text()))
    elif args.command == 'published':
        check_published(args.channel, args.release_id, args.run_id, args.created,
                        json.loads(args.pages.read_text()), args.dist, args.scope)
    elif args.command == 'macos-source':
        check_macos_source(args.channel, args.release_id, json.loads(args.json.read_text()))
    elif args.command == 'macos-published':
        check_macos_published(args.channel, args.release_id,
                              json.loads(args.pages.read_text()), args.dist)
