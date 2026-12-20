#!/usr/bin/env python3
"""Collect license texts from the exact Go source tree used for a release."""

from pathlib import Path
import sys


def collect(vendor: Path) -> str:
    modules = [line[2:] for line in (vendor / 'modules.txt').read_text().splitlines()
               if line.startswith('# ')]
    texts = {}
    covered = {'github.com/metacubex/chacha'}  # separate upstream license under licenses/
    for path in sorted(vendor.rglob('*')):
        if not path.is_file() or not path.name.lower().startswith(
                ('license', 'licence', 'notice', 'copyright', 'copying')):
            continue
        text = '\n'.join(line.rstrip() for line in path.read_text().splitlines()).strip()
        relative = path.relative_to(vendor)
        texts.setdefault(text, []).append(relative.as_posix())
        covered.add(relative.parent.as_posix())
    missing = [entry for entry in modules if (vendor / entry.split()[0]).is_dir()
               and entry.split()[0] not in covered]
    if missing:
        raise SystemExit(f'No license found for {missing}')
    sections = ['Go modules (core/go.mod)', '\n'.join(modules),
                'github.com/metacubex/chacha: see MetaCubeX-chacha.txt']
    for text, paths in texts.items():
        sections.extend(['=' * 72, '\n'.join(paths), text])
    return '\n\n'.join(sections) + '\n'


if __name__ == '__main__':
    sys.stdout.write(collect(Path(sys.argv[1])))
