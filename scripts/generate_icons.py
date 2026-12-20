#!/usr/bin/env python3
"""Render all native icons from the transparent SVG. Requires rsvg-convert and ImageMagick."""

from functools import cache
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / 'assets/icon'
RES = ROOT / 'android/app/src/main/res'
SVG = (ICON / 'clash-x-logo.svg').read_text()


@cache
def render(size, *, plate=False, inset=0, radius=0):
    doc = SVG
    if plate:
        side = 100 - 2 * inset
        background = f'<rect x="{inset}" y="{inset}" width="{side}" height="{side}" rx="{radius}" fill="white"/>'
        # The bounds of the three strokes are centered at roughly (48, 52).
        scale = 0.88 * side / 100
        group = f'<g transform="translate({50 - 48 * scale} {50 - 52 * scale}) scale({scale})">'
        head, body = SVG.split('</defs>')
        doc = head + '</defs>' + background + group + body.replace('</svg>', '</g></svg>')
    return subprocess.check_output(['rsvg-convert', '-w', str(size), '-h', str(size)], input=doc.encode())


def ico(path, sizes, **options):
    with tempfile.TemporaryDirectory() as directory:
        images = []
        for size in sizes:
            p = Path(directory) / f'{size}.png'
            p.write_bytes(render(size, **options))
            images.append(p)
        subprocess.run(['convert', *images, path], check=True)


def notification():
    # Android masks small notification icons, so keep the silhouette only.
    root = ET.fromstring(SVG)
    paths = []
    for node in root:
        p = node.attrib
        if node.tag.endswith('}line'):
            paths.append(f'    <path android:pathData="M{p["x1"]},{p["y1"]} L{p["x2"]},{p["y2"]}"\n'
                         f'        android:strokeColor="#FFFFFFFF" android:strokeWidth="{p["stroke-width"]}" android:strokeLineCap="round" />')
        elif node.tag.endswith('}circle'):
            r = float(p['r'])
            x, y = float(p['cx'])-r, float(p['cy'])
            paths.append(f'    <path android:fillColor="#FFFFFFFF"\n'
                         f'        android:pathData="M{x:g},{y:g} a{r},{r} 0,1 0,{2*r:g},0 a{r},{r} 0,1 0,-{2*r:g},0 Z" />')
    xml = ['<vector xmlns:android="http://schemas.android.com/apk/res/android"',
           '    android:width="24dp" android:height="24dp"',
           '    android:viewportWidth="100" android:viewportHeight="100">', *paths, '</vector>']
    (RES / 'drawable/ic_stat_clashx.xml').write_text('\n'.join(xml) + '\n')


def main():
    app = dict(plate=True, radius=22)
    (ICON / 'clashx.png').write_bytes(render(512, **app))
    (ICON / 'tray_icon.png').write_bytes(render(64))
    ico(ICON / 'tray_icon.ico', [16, 20, 24, 32, 40, 48, 64])
    ico(ROOT / 'windows/runner/resources/app_icon.ico', [16, 20, 24, 32, 40, 48, 64, 128, 256], **app)
    (ROOT / 'web/favicon.png').write_bytes(render(32))
    for size in (192, 512):
        (ROOT / f'web/icons/Icon-{size}.png').write_bytes(render(size, **app))
        (ROOT / f'web/icons/Icon-maskable-{size}.png').write_bytes(render(size, plate=True))
    for density, size in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]:
        (RES / f'mipmap-{density}/ic_launcher.png').write_bytes(render(size, **app))
    notification()
    mac = ROOT / 'macos/Runner/Assets.xcassets/AppIcon.appiconset'
    for size in (16, 32, 64, 128, 256, 512, 1024):
        (mac / f'app_icon_{size}.png').write_bytes(render(size, plate=True, inset=9, radius=18))


if __name__ == '__main__':
    main()
