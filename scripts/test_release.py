"""Offline release checks: python3 -I -B scripts/test_release.py"""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(release, 'version', return_value=('1.2.9', 42)))
        self.root = Path(self.enterContext(TemporaryDirectory()))

    def candidate(self, channel='prerelease'):
        base = self.root / channel
        artifacts, signed, self.dist = base / 'artifacts', base / 'signed', base / 'dist'
        targets = release.archive_names()
        targets['android'] = [f'app-{abi}-release.apk' for abi in release.ABIS[channel]]
        for target, files in targets.items():
            folder = artifacts / f'artifact-{channel}-123-{target}'
            folder.mkdir(parents=True)
            for name in files:
                (folder / name).write_text(name)
        signed.mkdir()
        for name in release.apk_names(channel):
            (signed / name).write_text(name)
        release.manifest(channel, '123', artifacts, signed, self.dist)
        assets = [dict(name=p.name, state='uploaded', digest='sha256:' + release.sha256(p))
                  for p in sorted(self.dist.iterdir())]
        return dict(id=7, tag_name='v1.2.9', draft=False, prerelease=channel == 'prerelease',
                    published_at='2026-01-02T12:00:00Z', assets=assets,
                    body='Release notes\r\n<!-- clashx-publish-run: 456 -->\r\n')

    def published(self, target, *others, channel='prerelease'):
        release.check_published(channel, '7', '456', '2026-01-02T11:00:00Z', [[target], list(others)], self.dist)

    def test_platforms_and_release_files(self):
        jobs = release.matrix()['include']
        runners = {job['target']: job['runner'] for job in jobs}
        self.assertEqual(len(jobs), 8)
        self.assertEqual(runners, {
            'android': 'ubuntu-24.04', 'source': 'ubuntu-24.04', 'windows': 'windows-2022',
            'web': 'ubuntu-24.04', 'linux-amd64': 'ubuntu-22.04', 'linux-arm64': 'ubuntu-22.04-arm',
            'macos-x64': 'macos-15-intel', 'macos-arm64': 'macos-15',
        })
        for channel in release.ABIS:
            target = self.candidate(channel)
            files = [a['name'] for a in target['assets']]
            self.assertCountEqual(files, ['SHA256SUMS.txt'] + ['Clash-X-1.2.9-' + name for name in (
                'android-arm64-v8a.apk', 'windows-amd64.zip', 'source.tar.gz',
                'linux-amd64.tar.gz', 'linux-arm64.tar.gz', 'web-linux-amd64.tar.gz', 'web-linux-arm64.tar.gz',
                'macos-x64.zip', 'macos-x64.dmg', 'macos-arm64.zip', 'macos-arm64.dmg',
            )])
            unsigned = self.root / channel / 'artifacts' / f'artifact-{channel}-123-android'
            (unsigned / 'app-x86_64-release.apk').write_text('unexpected')
            with self.assertRaises(ValueError):
                release.unsigned_apks(channel, unsigned)

    def test_both_channels_accept_only_complete_public_releases(self):
        for channel in release.ABIS:
            with self.subTest(channel=channel):
                target = self.candidate(channel)
                older = dict(target, id=6, tag_name='v1.2.8', published_at='2026-01-01T12:00:00Z')
                self.published(target, older, dict(draft=True), channel=channel)
                with self.assertRaises(ValueError):
                    release.check_draft(channel, target, self.dist, complete=True)
                draft = dict(target, draft=True, published_at=None)
                release.check_draft(channel, draft, self.dist, complete=True)
                with self.assertRaises(ValueError):
                    self.published(draft, channel=channel)

    def test_wrong_identity_channel_or_preexisting_release(self):
        target = self.candidate()
        for change in (dict(id=8), dict(tag_name='v1.2.8'), dict(prerelease=False), dict(published_at=None),
                       dict(published_at='2026-01-02T11:00:00Z'), dict(published_at='2026-01-01T12:00:00Z')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.published(dict(target, **change))

    def test_only_publishing_run_can_resume(self):
        target = self.candidate()
        for body in (None, 'Release notes', '<!-- clashx-publish-run: 123 -->'):
            with self.subTest(body=body), self.assertRaises(ValueError):
                self.published(dict(target, body=body))

    def test_stale_draft_rejected_before_publication(self):
        draft = dict(draft=True, tag_name='v1.2.9')
        release.check_fresh([[draft], [dict(draft=False, tag_name='v1.2.8')]])
        for tag in ('v1.2.9', 'v1.2.10'):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                release.check_fresh([[draft], [dict(draft=False, tag_name=tag)]])

    def test_deltas_only_allowed_in_incomplete_draft(self):
        target = self.candidate()
        apk, *rest = target['assets']
        delta = dict(apk, name=apk['name'] + '.zst')
        draft = dict(target, draft=True, published_at=None, assets=[delta])
        release.check_draft('prerelease', draft, self.dist, complete=False)
        with self.assertRaises(ValueError):
            release.check_draft('prerelease', draft, self.dist, complete=True)
        for assets in (rest, [delta, *rest], [apk, delta, *rest], [apk, apk, *rest],
                       [dict(apk, state='starter'), *rest], [dict(apk, digest='wrong'), *rest],
                       [apk, *rest[:-1], dict(rest[-1], digest='wrong')]):
            with self.assertRaises(ValueError):
                self.published(dict(target, assets=assets))

    def test_stale_or_ambiguous_publication_across_pages_and_channels(self):
        target = self.candidate()
        for tag, when in [('v1.2.8', '2026-01-03T12:00:00Z'), ('v1.2.8', target['published_at']),
                          ('v1.2.10', '2026-01-01T12:00:00Z')]:
            with self.subTest(tag=tag, when=when), self.assertRaises(ValueError):
                self.published(target, dict(target, id=8, prerelease=False, tag_name=tag, published_at=when))


if __name__ == '__main__':
    unittest.main()
