"""Offline release checks: python3 -I -B scripts/test_release.py"""

from pathlib import Path
import shutil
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

    def _write_artifacts(self, base: Path, channel: str, run: str, targets: dict) -> Path:
        artifacts = base / 'artifacts'
        for target, files in targets.items():
            folder = artifacts / f'artifact-{channel}-{run}-{target}'
            folder.mkdir(parents=True)
            for name in files:
                (folder / name).write_text(name)
        return artifacts

    def _write_signed(self, base: Path, channel: str) -> Path:
        signed = base / 'signed'
        signed.mkdir()
        for name in release.apk_names(channel):
            (signed / name).write_text(name)
        return signed

    def _assets(self, dist: Path) -> list:
        return [dict(name=p.name, state='uploaded', digest='sha256:' + release.sha256(p))
                for p in sorted(dist.iterdir())]

    def non_macos_candidate(self, channel='prerelease'):
        base = self.root / f'{channel}-non-macos'
        targets = release.archive_names('non-macos')
        targets['android'] = [f'app-{abi}-release.apk' for abi in release.ABIS[channel]]
        artifacts = self._write_artifacts(base, channel, '123', targets)
        signed = self._write_signed(base, channel)
        dist = base / 'dist'
        release.manifest(channel, '123', artifacts, signed, dist, scope='non-macos')
        return dict(id=7, tag_name='v1.2.9', draft=False, prerelease=channel == 'prerelease',
                    published_at='2026-01-02T12:00:00Z', assets=self._assets(dist),
                    body='Release notes\n\n' + release.PENDING_LINE +
                         '\n\n<!-- clashx-publish-run: 456 -->\n'), dist

    def macos_artifacts(self, channel='prerelease', run='124') -> Path:
        base = self.root / f'{channel}-macos'
        return self._write_artifacts(base, channel, run, release.archive_names('macos'))

    def final_candidate(self, channel='prerelease'):
        non_macos, non_dist = self.non_macos_candidate(channel)
        artifacts = self.macos_artifacts(channel)
        dist = self.root / f'{channel}-final'
        release.manifest_macos(channel, '124', artifacts, non_dist, dist)
        release_dict = dict(non_macos, assets=self._assets(dist),
                            body='Release notes\n\n<!-- clashx-publish-run: 456 -->\n')
        return release_dict, dist, non_dist

    def candidate(self, channel='prerelease'):
        base = self.root / channel
        artifacts, signed, self.dist = base / 'artifacts', base / 'signed', base / 'dist'
        targets = release.archive_names()
        targets['android'] = [f'app-{abi}-release.apk' for abi in release.ABIS[channel]]
        self._write_artifacts(base, channel, '123', targets)
        self._write_signed(base, channel)
        release.manifest(channel, '123', artifacts, signed, self.dist)
        assets = [dict(name=p.name, state='uploaded', digest='sha256:' + release.sha256(p))
                  for p in sorted(self.dist.iterdir())]
        return dict(id=7, tag_name='v1.2.9', draft=False, prerelease=channel == 'prerelease',
                    published_at='2026-01-02T12:00:00Z', assets=assets,
                    body='Release notes\r\n<!-- clashx-publish-run: 456 -->\r\n')

    def published(self, target, *others, channel='prerelease', scope='all'):
        release.check_published(channel, '7', '456', '2026-01-02T11:00:00Z', [[target], list(others)],
                                self.dist, scope=scope)

    def test_platforms_and_release_files(self):
        jobs = release.matrix('non-macos')['include']
        runners = {job['target']: job['runner'] for job in jobs}
        self.assertEqual(len(jobs), 7)
        self.assertEqual(runners, {
            'android': 'ubuntu-24.04', 'source': 'ubuntu-24.04', 'windows': 'windows-2022',
            'web-amd64': 'ubuntu-24.04', 'web-arm64': 'ubuntu-24.04-arm',
            'linux-amd64': 'ubuntu-22.04', 'linux-arm64': 'ubuntu-22.04-arm',
        })
        for channel in release.ABIS:
            target = self.candidate(channel)
            files = [a['name'] for a in target['assets']]
            self.assertCountEqual(files, ['SHA256SUMS.txt'] + ['Clash-X-1.2.9-' + name for name in (
                'android-arm64-v8a.apk', 'windows-amd64.zip', 'source.tar.gz',
                'linux-amd64.tar.gz', 'linux-arm64.tar.gz', 'web-linux-amd64.tar.gz', 'web-linux-arm64.tar.gz',
                'macos-x64.dmg', 'macos-x64.zip', 'macos-arm64.dmg', 'macos-arm64.zip',
            )])
            unsigned = self.root / channel / 'artifacts' / f'artifact-{channel}-123-android'
            (unsigned / 'app-x86_64-release.apk').write_text('unexpected')
            with self.assertRaises(ValueError):
                release.unsigned_apks(channel, unsigned)

    def test_split_scopes_partition_the_matrix(self):
        non_macos = release.matrix('non-macos')['include']
        macos = release.matrix('macos')['include']
        self.assertEqual([job['target'] for job in non_macos],
                         ['android', 'source', 'windows', 'web-amd64', 'web-arm64', 'linux-amd64', 'linux-arm64'])
        self.assertEqual([job['target'] for job in macos], ['macos-x64', 'macos-arm64'])
        self.assertEqual(non_macos + macos, release.matrix()['include'])
        self.assertCountEqual(release.archive_names('non-macos'),
                              ['source', 'windows', 'web-amd64', 'web-arm64', 'linux-amd64', 'linux-arm64'])
        self.assertCountEqual(release.archive_names('macos'), ['macos-x64', 'macos-arm64'])
        for channel in release.ABIS:
            self.assertEqual(len(release.release_files(channel, 'non-macos')), 7)
            self.assertEqual(len(release.release_files(channel, 'all')), 11)

    def test_non_macos_stage_accepts_only_its_own_files(self):
        for channel in release.ABIS:
            with self.subTest(channel=channel):
                target, dist = self.non_macos_candidate(channel)
                self.assertCountEqual([p.name for p in dist.iterdir()],
                                      ['SHA256SUMS.txt'] + release.release_files(channel, 'non-macos'))
                release.check_published(channel, '7', '456', '2026-01-02T11:00:00Z',
                                        [[target]], dist, scope='non-macos')
                with self.assertRaises(ValueError):
                    release.check_published(channel, '7', '456', '2026-01-02T11:00:00Z',
                                            [[target]], dist)
                base = self.root / f'{channel}-non-macos'
                with self.assertRaises(ValueError):
                    release.manifest(channel, '123', base / 'artifacts', base / 'signed',
                                     self.root / f'{channel}-bad', scope='macos')
                release.check_draft(channel, dict(target, draft=True, published_at=None),
                                    dist, True, scope='non-macos')

    def test_macos_stage_combines_non_macos_release_and_candidate(self):
        for channel in release.ABIS:
            with self.subTest(channel=channel):
                _, non_dist = self.non_macos_candidate(channel)
                artifacts = self.macos_artifacts(channel)
                dist = self.root / f'{channel}-final'
                release.manifest_macos(channel, '124', artifacts, non_dist, dist)
                self.assertCountEqual([p.name for p in dist.iterdir()],
                                      ['SHA256SUMS.txt'] + release.release_files(channel, 'all'))
                self.assertEqual(len((dist / 'SHA256SUMS.txt').read_text().splitlines()), 11)
                rerun = self.root / f'{channel}-rerun'
                release.manifest_macos(channel, '124', artifacts, dist, rerun)
                self.assertEqual((rerun / 'SHA256SUMS.txt').read_text(),
                                 (dist / 'SHA256SUMS.txt').read_text())
                tampered = self.root / f'{channel}-tampered'
                shutil.copytree(dist, tampered)
                mac = release.archive_names('macos')['macos-x64'][0]
                (tampered / mac).write_text('changed')
                with self.assertRaises(ValueError):
                    release.manifest_macos(channel, '124', artifacts, tampered,
                                           self.root / f'{channel}-tampered-dist')
                extra = self.root / f'{channel}-extra'
                shutil.copytree(non_dist, extra)
                (extra / 'unexpected.txt').write_text('x')
                with self.assertRaises(ValueError):
                    release.manifest_macos(channel, '124', artifacts, extra,
                                           self.root / f'{channel}-extra-dist')
                missing = self.root / f'{channel}-missing'
                shutil.copytree(non_dist, missing)
                (missing / 'SHA256SUMS.txt').unlink()
                with self.assertRaises(ValueError):
                    release.manifest_macos(channel, '124', artifacts, missing,
                                           self.root / f'{channel}-missing-dist')
                mixed = self.root / f'{channel}-mixed'
                shutil.copytree(artifacts, mixed)
                (mixed / f'artifact-{channel}-124-windows').mkdir()
                with self.assertRaises(ValueError):
                    release.manifest_macos(channel, '124', mixed, non_dist,
                                           self.root / f'{channel}-mixed-dist')

    def test_macos_stage_checks_public_release_state(self):
        for channel in release.ABIS:
            with self.subTest(channel=channel):
                final, dist, non_dist = self.final_candidate(channel)
                pending = dict(final, body='Release notes\n\n' + release.PENDING_LINE +
                                           '\n\n<!-- clashx-publish-run: 456 -->\n')
                release.check_macos_source(channel, '7', pending)
                release.check_macos_source(channel, '7', final)
                for bad in (dict(final, draft=True), dict(final, published_at=None),
                            dict(final, id=8), dict(final, body='Release notes'),
                            dict(final, tag_name='v1.2.8'), dict(final, prerelease=channel != 'prerelease'),
                            dict(final, assets=final['assets'][:-1]),
                            dict(final, assets=[*final['assets'], dict(name='extra.txt', state='uploaded',
                                                                       digest='sha256:' + '0' * 64)]),
                            dict(final, assets=[dict(final['assets'][0], state='starter'), *final['assets'][1:]])):
                    with self.assertRaises(ValueError):
                        release.check_macos_source(channel, '7', bad)
                older = dict(final, id=6, tag_name='v1.2.8', published_at='2026-01-01T12:00:00Z')
                release.check_macos_published(channel, '7', [[final], [older]], dist)
                with self.assertRaises(ValueError):
                    release.check_macos_published(channel, '7', [[pending], [older]], dist)
                with self.assertRaises(ValueError):
                    release.check_macos_published(channel, '7',
                                                  [[dict(final, assets=non_dist_assets(non_dist))], [older]],
                                                  dist)
                newer = dict(final, id=8, tag_name='v1.2.10', prerelease=False,
                             published_at='2026-01-03T12:00:00Z')
                with self.assertRaises(ValueError):
                    release.check_macos_published(channel, '7', [[final], [newer]], dist)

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


def non_dist_assets(dist: Path) -> list:
    return [dict(name=p.name, state='uploaded', digest='sha256:' + release.sha256(p))
            for p in sorted(dist.iterdir())]


if __name__ == '__main__':
    unittest.main()
