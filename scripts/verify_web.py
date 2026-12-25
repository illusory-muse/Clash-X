#!/usr/bin/env python3
"""Exercise a locally built Linux web release without the Flutter build tree nearby."""

import argparse
from contextlib import ExitStack, closing, contextmanager
from http.client import HTTPConnection
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import time
from urllib.parse import quote


def api_request(port, path, status=200, headers=None, method='GET', body=None):
    conn = HTTPConnection('127.0.0.1', port, timeout=5)
    try:
        conn.request(method, path, body=body, headers=headers or {})
        response = conn.getresponse()
        if response.status != status:
            raise RuntimeError(f'{path.split("?")[0]}: HTTP {response.status}, expected {status}')
        return response.headers, response.read()
    finally:
        conn.close()


def check_service(port: int, login_path: str, web: Path, stack: ExitStack) -> None:
    def request(path, status=200, headers=None, method='GET'):
        return api_request(port, path, status, headers, method)

    for file in web.rglob('*'):
        if not file.is_file() or file.name.startswith('.'):
            continue
        path = file.relative_to(web).as_posix()
        headers, body = request('/' if path == 'index.html' else '/' + quote(path))
        if path == 'assets/FontManifest.json':
            families = json.loads(body)
            original = json.loads(file.read_bytes())
            expected = {'Roboto': 'Roboto-Regular.ttf', 'Droid Sans Fallback': 'DroidSansFallbackFull.ttf'}
            extras = [{'family': family, 'fonts': [{'asset': f'fonts/{name}'}]}
                      for family, name in expected.items()]
            if families != original + extras:
                raise ValueError('Unexpected Web font manifest')
            for name in expected.values():
                _, font = request('/assets/fonts/' + name)
                if font != (Path(__file__).resolve().parents[1] / 'assets/fonts/web' / name).read_bytes():
                    raise ValueError(f'Embedded font differs: {name}')
        elif body != file.read_bytes():
            raise ValueError(f'Embedded asset differs: {path}')
        if path.endswith('.wasm') and headers.get_content_type() != 'application/wasm':
            raise ValueError(f'Incorrect MIME type: {path}')

    request('/config.yaml', 404)
    request('/api/version', 401)
    headers, _ = request(login_path, 302)
    cookie = headers['Set-Cookie']
    if headers['Location'] != '/' or 'HttpOnly' not in cookie:
        raise ValueError('Expected login redirect and HttpOnly session')
    session = {'Cookie': cookie.split(';', 1)[0]}
    _, body = request('/api/version', headers=session)
    if not json.loads(body)['version']:
        raise ValueError('Missing core version')
    origin = {'Origin': f'http://127.0.0.1:{port}'}
    _, info = request('/api/cx/info', headers=session)
    pid = json.loads(info)['pid']
    request('/api/cx/shutdown', 403, {**session, **origin}, 'POST')
    ws = {**session, 'Connection': 'Upgrade', 'Upgrade': 'websocket',
          'Sec-WebSocket-Version': '13', 'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ=='}
    request('/api/traffic', 101, {**ws, **origin})
    for stream_path in ('/api/cx/network', '/api/cx/traffic', '/api/cx/logs'):
        request(stream_path, 403, ws)
        request(stream_path, 101, {**ws, **origin})
    peer, _ = request(login_path, 302)
    _, info = request('/api/cx/info', headers={'Cookie': peer['Set-Cookie'].split(';', 1)[0]})
    if not pid or json.loads(info)['pid'] != pid:
        raise RuntimeError('Closing a Web client changed the running core')

    # Keep an ordinary streaming request active across SIGTERM. Unlike a
    # WebSocket, it counts as an in-flight request during server shutdown.
    stream = stack.enter_context(closing(HTTPConnection('127.0.0.1', port, timeout=5)))
    stream.request('GET', '/api/traffic', headers=session)
    response = stack.enter_context(stream.getresponse())
    if response.status != 200 or 'down' not in json.loads(response.readline()):
        raise RuntimeError('Missing HTTP traffic sample')


def check_mobile_canvas(port: int, login_path: str) -> None:
    from playwright.sync_api import sync_playwright

    # A desktop Chromium GPU may accept the full 3072 x 5382 bitmap even
    # though a phone clips it. Check the actual canvas as well as its CSS box.
    with sync_playwright() as playwright, closing(playwright.chromium.launch()) as browser:
        portrait = dict(width=400, height=701)
        page = browser.new_page(viewport=portrait, is_mobile=True, has_touch=True,
                                device_scale_factor=3)
        page.route('**/api/cx/exit-ip', lambda route: route.fulfill(json={'ip': '192.0.2.1'}))
        # Like an authenticated NAS gateway, require the browser's session
        # cookie even on the manifest. Never copy it into the test output.
        def manifest(route):
            if 'clashx_session=' in (route.request.header_value('cookie') or ''):
                route.continue_()
            else:
                route.fulfill(status=401)

        page.route('**/manifest.json', manifest)
        page.goto(f'http://127.0.0.1:{port}{login_path}')
        result = page.context.new_cdp_session(page).send('Page.getAppManifest')
        if not result.get('data') or json.loads(result['data']).get('name') != 'Clash-X':
            raise ValueError('Could not fetch the Web manifest with session cookies')
        for size in (portrait, dict(width=701, height=400), portrait):
            page.set_viewport_size(size)
            bitmap = page.wait_for_function('''portrait => {
                const frame = document.querySelector('iframe');
                const canvas = frame?.contentDocument?.querySelector('flt-glass-pane')
                    ?.shadowRoot?.querySelector('canvas');
                return canvas && frame.clientWidth === 1024 &&
                    (frame.clientHeight > frame.clientWidth) === portrait &&
                    Math.abs(canvas.clientWidth - frame.clientWidth) <= 1 &&
                    Math.abs(canvas.clientHeight - frame.clientHeight) <= 1 &&
                    [canvas.width, canvas.height, window.devicePixelRatio];
            }''', arg=size == portrait, timeout=15000)
            width, height, ratio = bitmap.json_value()
            if not (0 < width <= 4096 and 0 < height <= 4096 and ratio == 3):
                raise ValueError(f'Unexpected mobile canvas {width} x {height}, outer pixel ratio {ratio}')
        print('Mobile Web: desktop layout and canvas bounds verified across rotation')


def verify(archive: Path, web: Path, *, arch='amd64', emulator=None, browser=False) -> None:
    if not (web / 'index.html').is_file():
        raise ValueError('Missing Flutter web build')
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        binary = root / 'bin' / 'clashx-web'
        binary.parent.mkdir()
        # Random access: getmembers() then extractfile() seeks back.
        with tarfile.open(archive, 'r:gz') as tar:
            members = tar.getmembers()
            names = sorted(member.name for member in members)
            if names != ['clashx-web', 'concord']:
                raise ValueError(f'Unexpected archive members: {names}')
            for member in members:
                if not member.isfile() or not member.mode & 0o100:
                    raise ValueError(f'Archive member is not executable: {member.name}')
                with tar.extractfile(member) as src, (binary.parent / member.name).open('xb') as dst:
                    shutil.copyfileobj(src, dst)
                (binary.parent / member.name).chmod(0o700)
        machine = {'amd64': 62, 'arm64': 183}[arch]
        for name in ('clashx-web', 'concord'):
            with (binary.parent / name).open('rb') as executable:
                header = executable.read(20)
            if header[:6] != b'\x7fELF\x02\x01' or int.from_bytes(header[18:20], 'little') != machine:
                raise ValueError(f'Expected a Linux {arch} executable: {name}')
        command = [emulator, binary] if emulator else [binary]
        cwd = root / 'empty'
        cwd.mkdir()
        home = root / 'data'
        home.mkdir()
        direct_yaml = 'mixed-port: 0\ntun: {enable: false}\nrules: ["MATCH,DIRECT"]\n'
        (home / 'config.yaml').write_text(direct_yaml)
        unused = home / 'active.yaml'
        unused.write_text('rules: [')
        invalid_url = 'https://proxy.example/?token=private-fixture'
        for args, expected in [(['--help'], 0), (['unexpected'], 2)]:
            result = subprocess.run([*command, *args], cwd=cwd,
                                    env={'HOME': str(root), 'CLASHX_PUBLIC_URL': invalid_url},
                                    capture_output=True, timeout=5)
            if result.returncode != expected or b'clashx-web' not in result.stderr:
                raise RuntimeError('Unexpected standalone CLI usage')
            if b'private-fixture' in result.stdout + result.stderr:
                raise RuntimeError('Invalid login URL appeared in diagnostics')
        log = root / 'startup.log'
        @contextmanager
        def instance(public_url=None):
            env = {'HOME': str(root), 'CLASHX_SECRET': 'demo+test&only'}
            if public_url is not None:
                env['CLASHX_PUBLIC_URL'] = public_url
            with log.open('wb') as output, subprocess.Popen(
                [*command, '--listen', '127.0.0.1:0', '--home', home], cwd=cwd,
                env=env,
                stdout=output, stderr=subprocess.STDOUT,
            ) as server:
                try:
                    deadline = time.monotonic() + 15
                    while server.poll() is None and time.monotonic() < deadline:
                        match = re.search(rb'Login URL\): http://127\.0\.0\.1:(\d+)(/\?token=\S+)', log.read_bytes())
                        if match:
                            break
                        time.sleep(0.05)
                    else:
                        raise RuntimeError('Standalone web server did not start')
                    if b'private-fixture' in log.read_bytes():
                        raise RuntimeError('Invalid login URL appeared in startup log')
                    yield int(match[1]), match[2].decode('ascii')
                finally:
                    server.terminate()
                    try:
                        server.wait(timeout=6)
                    except subprocess.TimeoutExpired:
                        server.kill()
                        raise
                if server.returncode or list(cwd.iterdir()):
                    raise RuntimeError('Unexpected server exit or files written outside the data directory')

        headers = {'Authorization': 'Bearer demo+test&only', 'Content-Type': 'application/json'}
        profile = """mixed-port: 0
tun: {enable: false}
proxies:
  - {name: local-node, type: http, server: 127.0.0.1, port: 10001}
proxy-providers:
  inline:
    type: inline
    payload:
      - {name: provider-node, type: http, server: 127.0.0.1, port: 10002}
proxy-groups:
  - {name: restored, type: select, proxies: [local-node], use: [inline]}
rules: ["MATCH,DIRECT"]
"""
        endpoint = '/api/cx/profiles'
        def catalog(port, auth):
            response, body = api_request(port, endpoint, headers=auth)
            if 'no-store' not in response.get('Cache-Control', ''):
                raise RuntimeError('Profile response can be cached')
            return json.loads(body)

        def commit(port, auth, revision, active, status=200, **fields):
            data = dict(revision=revision, activeProfileId=active, **fields)
            _, body = api_request(port, endpoint, status, auth, 'PUT', json.dumps(data))
            return json.loads(body)['revision'] if status == 200 else None

        original = dict(id='p_1', name='NAS', rawYaml=profile, url='https://example.invalid/sub',
                        updatedAt='2026-01-01T00:00:00Z')
        other = dict(original, id='p_2', name='Local', url='', rawYaml='rules: []')
        with ExitStack() as stack, instance() as (port, login_path):
            check_service(port, login_path, web, stack)
            if browser:
                check_mobile_canvas(port, login_path)
            contender = subprocess.run(
                [*command, '--listen', '127.0.0.1:0', '--home', home], cwd=cwd,
                env={'HOME': str(root)}, capture_output=True, timeout=5)
            if contender.returncode != 2 or b'cannot lock data directory' not in contender.stderr:
                raise RuntimeError('Another service could open the active data directory')
            api_request(port, endpoint, 401)
            api_request(port, '/profiles.json', 404)
            api_request(port, '/active.yaml', 404)
            if catalog(port, headers) != dict(revision='0', activeProfileId='', profiles=[]):
                raise RuntimeError('Unexpected fresh profile catalog')
            rev = commit(port, headers, '0', 'p_1', profile=original, payload=profile)
            cookie, _ = api_request(port, login_path, 302)
            peer = {'Cookie': cookie['Set-Cookie'].split(';', 1)[0],
                    'Origin': f'http://127.0.0.1:{port}', 'Content-Type': 'application/json'}
            first = catalog(port, peer)
            if first['profiles'] != [original] or first['activeProfileId'] != 'p_1':
                raise RuntimeError('Second session did not see the original profile')
            rev = commit(port, peer, rev, 'p_2', profile=other,
                         payload=direct_yaml)
            commit(port, headers, first['revision'], 'p_1', 409, payload=profile)
            rev = commit(port, headers, rev, 'p_1', payload=profile)
            commit(port, peer, rev, 'p_1', 400, payload='rules: [')
            commit(port, peer, rev, 'p_1', 400,
                   profile=dict(original, rawYaml='{"code":403,"message":"expired"}'), payload=direct_yaml)
            api_request(port, endpoint + '?revision=' + quote(rev), 204, peer)
            old = {**peer, 'If-Match': f'"{rev}"'}
            result, _ = api_request(port, '/api/configs', 204, old, 'PATCH', '{"mode":"global"}')
            rev = catalog(port, headers)['revision']
            if result.get('ETag') != f'"{rev}"' or result['ETag'] == old['If-Match']:
                raise RuntimeError('Changing mode did not advance the server revision')
            api_request(port, '/api/configs', 409, old, 'PATCH', '{"mode":"direct"}')
            selector = '/api/proxies/restored'
            api_request(port, selector, 409, old, 'PUT', '{"name":"local-node"}')
            api_request(port, selector, 204, {**peer, 'If-Match': f'"{rev}"'}, 'PUT', '{"name":"provider-node"}')
            _, body = api_request(port, '/api/proxies', headers=headers)
            if json.loads(body)['proxies']['restored']['now'] != 'provider-node':
                raise RuntimeError('Version-checked selection did not reach the active group')
            api_request(port, '/api/cx/v1/runtime', 403, peer, 'PUT', '{}')
            _, body = api_request(port, '/api/cx/v1/snapshot', headers=peer)
            snapshot = json.loads(body)
            if (snapshot['protocol'] != 1 or snapshot['host'] != 'web' or snapshot['mode'] != 'global'
                    or snapshot['catalogRevision'] != rev or snapshot['recoveryRequired']):
                raise RuntimeError('Shared runtime snapshot does not match the committed catalog')
            if (home / 'profiles.json').stat().st_mode & 0o077:
                raise RuntimeError('Profile file is readable by other users')
        # An invalid hint must fall back to the detected address on restart.
        with instance(invalid_url) as (port, _):
            _, runtime = api_request(port, '/api/configs', headers=headers)
            if json.loads(runtime)['mode'] != 'global':
                raise RuntimeError('Server lost committed mode across restart')
            saved = catalog(port, headers)
            if saved != dict(revision=rev, activeProfileId='p_1', profiles=[other, original]):
                raise RuntimeError('Profile selection, original YAML or metadata lost on restart')
            _, body = api_request(port, '/api/proxies', headers=headers)
            if set(json.loads(body)['proxies']['restored']['all']) != {'local-node', 'provider-node'}:
                raise RuntimeError('Missing saved proxy or provider after restart')
            rev = commit(port, headers, rev, 'p_1', deleteId='p_2')
            rev = commit(port, headers, rev, '', deleteId='p_1',
                         payload=direct_yaml)
        with instance() as (port, _):
            if catalog(port, headers) != dict(revision=rev, activeProfileId='', profiles=[]):
                raise RuntimeError('Deleted profiles came back after restart')
            _, body = api_request(port, '/api/proxies', headers=headers)
            if 'restored' in json.loads(body)['proxies']:
                raise RuntimeError('Deleted runtime came back after restart')
        if unused.read_text() != 'rules: [' or (home / 'config.yaml').read_text() != direct_yaml:
            raise RuntimeError('Profile changes modified files outside the catalog')
    print('Standalone web release: embedded assets, login, API, WebSocket and restart verified')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('web', type=Path)
    parser.add_argument('--arch', choices=['amd64', 'arm64'], default='amd64')
    parser.add_argument('--emulator', help='user-mode emulator for a non-native executable')
    parser.add_argument('--browser', action='store_true', help='also check mobile layout with Playwright Chromium')
    args = parser.parse_args()
    verify(args.archive, args.web, arch=args.arch, emulator=args.emulator, browser=args.browser)
