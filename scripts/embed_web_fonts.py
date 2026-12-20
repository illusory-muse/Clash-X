#!/usr/bin/env python3
"""Register Web-only fonts in the temporary Flutter bundle before Go embedding."""

import json
from pathlib import Path
import shutil
import sys


FONTS = {'Roboto': 'Roboto-Regular.ttf', 'Droid Sans Fallback': 'DroidSansFallbackFull.ttf'}


def embed(assets: Path) -> None:
    source = Path(__file__).resolve().parents[1] / 'assets/fonts/web'
    manifest = assets / 'FontManifest.json'
    families = json.loads(manifest.read_bytes())
    for family, name in FONTS.items():
        if any(f['family'] == family for f in families):
            raise ValueError(f'Font family already registered: {family}')
        destination = assets / 'fonts' / name
        with (source / name).open('rb') as src, destination.open('xb') as dst:
            shutil.copyfileobj(src, dst)
        families.append({'family': family, 'fonts': [{'asset': f'fonts/{name}'}]})
    manifest.write_text(json.dumps(families, separators=(',', ':')), encoding='utf-8')


if __name__ == '__main__':
    embed(Path(sys.argv[1]))
