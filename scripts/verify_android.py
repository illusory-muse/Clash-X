#!/usr/bin/env python3
"""Check signed release APKs against the unsigned artifacts from a trusted CI run."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
from zipfile import ZipFile

# In isolated mode import only the helper beside this trusted script, not the APK directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import release

FINGERPRINT = 'e0622d972f1a2ab2c0c8c8c8e0a222abd125c34a778dc2b8e9b344077885df83'
ABI_OFFSETS = {'arm64-v8a': 2000, 'armeabi-v7a': 1000, 'x86_64': 4000}


def payload(path: Path) -> dict[str, str]:
    result = {}
    with ZipFile(path) as apk:
        for item in apk.infolist():
            if re.fullmatch(r'META-INF/(MANIFEST\.MF|[^/]+\.(SF|RSA|EC|DSA))', item.filename):
                continue
            if item.filename in result:
                raise ValueError(f'Duplicate APK entry: {item.filename}')
            with apk.open(item) as stream:
                result[item.filename] = hashlib.file_digest(stream, 'sha256').hexdigest()
    return result


def verify(channel: str, unsigned: Path, signed: Path) -> None:
    release.unsigned_apks(channel, unsigned)
    release.require_files(signed, release.apk_names(channel))
    tools = Path(os.environ.get('ANDROID_BUILD_TOOLS') or
                 (Path(os.environ['ANDROID_HOME']) / 'build-tools' / '36.0.0'))
    version, build = release.version()
    for abi in release.ABIS[channel]:
        offset = ABI_OFFSETS[abi]
        apk = signed / f'Clash-X-{version}-android-{abi}.apk'
        certs = subprocess.check_output([tools / 'apksigner', 'verify', '--min-sdk-version',
                                       '24', '--print-certs', apk], text=True)
        if (sum('certificate SHA-256 digest:' in line for line in certs.splitlines()) != 1 or
                re.findall(r'Signer #\d+ certificate SHA-256 digest: (\w+)', certs) != [FINGERPRINT]):
            raise ValueError(f'{abi}: unexpected signing certificate')
        subprocess.run([tools / 'zipalign', '-c', '-P', '16', '4', apk], check=True)
        info = subprocess.check_output([tools / 'aapt', 'dump', 'badging', apk], text=True)
        expected = f"package: name='com.clashx.app' versionCode='{build + offset}' versionName='{version}'"
        if not info.startswith(expected) or f"native-code: '{abi}'" not in info.splitlines():
            raise ValueError(f'{abi}: unexpected package, version or ABI')
        contents = payload(apk)
        if f'lib/{abi}/libclashx_core.so' not in contents or 'assets/flutter_assets/LICENSE' not in contents:
            raise ValueError(f'{abi}: missing core or license')
        if contents != payload(unsigned / f'app-{abi}-release.apk'):
            raise ValueError(f'{abi}: signed payload differs from build')
        print(f'{apk.name}: certificate, version, ABI, alignment and payload verified')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=release.ABIS)
    parser.add_argument('unsigned', type=Path)
    parser.add_argument('signed', type=Path)
    args = parser.parse_args()
    verify(args.channel, args.unsigned, args.signed)
