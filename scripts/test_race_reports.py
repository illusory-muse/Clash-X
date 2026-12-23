"""Exercise the release decision without depending on Go scheduler timing."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_race_reports import CORE, MIHOMO, only_known_races

REPORT = f"""==================
WARNING: DATA RACE
Read at 0x123 by goroutine 2:
  {MIHOMO}log.print()
      /cache/{MIHOMO[:-1]}@v1.19.35/log/log.go:42 +0x11

Previous write at 0x123 by goroutine 1:
  {MIHOMO}log.SetLevel()
      /cache/{MIHOMO[:-1]}@v1.19.35/log/log.go:79 +0x12
==================
"""


def events(log):
    return [
        dict(Package=CORE, Test='TestGroup/sub', Action='output', Output=log),
        dict(Package=CORE, Test='TestGroup/sub', Action='output',
             Output='    testing.go:1617: race detected during execution of test\n'),
        dict(Package=CORE, Test='TestGroup/sub', Action='fail'),
        dict(Package=CORE, Test='TestGroup', Action='fail'),
        dict(Package=CORE, Action='fail'),
    ]


class RaceReports(unittest.TestCase):
    def test_known_pair_and_failed_parent(self):
        self.assertTrue(only_known_races(events(REPORT)))

    def test_another_version_unknown_access_or_incomplete_report(self):
        for other in [REPORT.replace('v1.19.35', 'v1.19.36'), REPORT.replace('log.print', 'log.Level'),
                      REPORT.replace(MIHOMO, 'clashx/core/'), REPORT[:-10]]:
            with self.subTest(report=other):
                self.assertFalse(only_known_races(events(REPORT + other)))

    def test_other_failure_alongside_known_race(self):
        for extra in [dict(Package='other', Action='fail'), dict(Package=CORE, Test='TestOther', Action='fail'),
                      dict(Package=CORE, Test='TestGroup/sub', Action='output', Output='    main_test.go:21: failed\n'),
                      dict(Package=CORE, Action='output', Output='panic: failed\n'), dict(Action='build-fail')]:
            with self.subTest(event=extra):
                self.assertFalse(only_known_races(events(REPORT) + [extra]))


if __name__ == '__main__':
    unittest.main()
