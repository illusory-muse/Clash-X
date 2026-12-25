"""Run one full CI race suite. Keep the original reports in the build log."""

import json
import re
import subprocess
import sys

CORE = 'clashx/core/internal/cxcore'
MIHOMO = 'github.com/metacubex/mihomo/'
KNOWN = {
    frozenset(pair) for pair in (
        ('log.SetLevel', 'log.print'),
        ('listener/auth.(*authStore).SetAuthenticator', 'listener/auth.(*authStore).Authenticator'),
        ('adapter/inbound.SetAllowedIPs', 'adapter/inbound.isAllowed'),
        ('adapter/inbound.SetDisAllowedIPs', 'adapter/inbound.isDisAllowed'),
        ('adapter/inbound.SetSkipAuthPrefixes', 'adapter/inbound.skipAuth'),
        ('adapter/inbound.prefixesContains', 'config.DefaultRawConfig'),
        ('adapter/inbound.prefixesContains', 'reflect.typedmemmove'),
    )
}
REPORT = re.compile(r'(?ms)^={18}\nWARNING: DATA RACE\n(.*?)^={18}\n')
ACCESS = re.compile(r'(?m)^(?:Previous )?[RrWw]\w+ at 0x[^\n]+\n  (.+)\(\)\n +(.+)')


def known_report(report):
    # Match both accesses, never a caller lower down in the stack.
    frames = ACCESS.findall(report)
    if len(frames) != 2:
        return False
    for name, source in frames:
        if name == 'reflect.typedmemmove':
            if '  clashx/core/internal/cxcore.decodeRuntime()' not in report:
                return False
        elif not name.startswith(MIHOMO) or '/mihomo@v1.19.36/' not in source:
            return False
    return frozenset(name.removeprefix(MIHOMO) for name, _ in frames) in KNOWN


def only_known_races(events):
    failed, detected = set(), set()
    output = []
    for event in events:
        action = event['Action']
        if action == 'build-fail' or (action == 'fail' and event['Package'] != CORE):
            return False
        if event.get('Package') != CORE:
            continue
        test = event.get('Test', '')
        if action == 'fail':
            failed.add(test)
        line = event.get('Output', '')
        if re.fullmatch(r'\s*testing\.go:\d+: race detected during execution of test\s*', line):
            detected.add(test)
        elif re.match(r'^\s*(?:\S+\.go:\d+: |panic:|fatal error:)', line):
            return False
        output.append(line)

    # A subtest failure also fails its parents and its package.
    if '' not in failed or not detected or not detected.issubset(failed):
        return False
    if any(test and not any((case + '/').startswith(test + '/') for case in detected) for test in failed):
        return False
    log = ''.join(output)
    reports = REPORT.findall(log)
    return (bool(reports) and len(reports) == log.count('WARNING: DATA RACE')
            and all(known_report(report) for report in reports))


if __name__ == '__main__':
    result = subprocess.run(['go', 'test', '-race', '-json', *sys.argv[1:]], stdout=subprocess.PIPE)
    if result.returncode:
        events = [json.loads(line) for line in result.stdout.splitlines()]
        for event in events:
            sys.stdout.write(event.get('Output', ''))
        if result.returncode != 1 or not only_known_races(events):
            sys.exit(1)
        print('::warning::Mihomo v1.19.36 reported known data races. See the full stacks above.')
