#!/usr/bin/env python3
"""Exercise a locally built Linux web release without the Flutter build tree nearby."""

from contextlib import ExitStack, closing, contextmanager
from http.client import HTTPConnection
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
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
    request('/api/cx/shutdown', 403, {**session, **origin}, 'POST')
    request('/api/traffic', 101, {**session, 'Origin': f'http://127.0.0.1:{port}',
                                  'Connection': 'Upgrade', 'Upgrade': 'websocket',
                                  'Sec-WebSocket-Version': '13',
                                  'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ=='})
    request('/api/cx/network', 403, {**session, 'Connection': 'Upgrade',
                                     'Upgrade': 'websocket',
                                     'Sec-WebSocket-Version': '13',
                                     'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ=='})
    request('/api/cx/network', 101, {**session, 'Origin': f'http://127.0.0.1:{port}',
                                     'Connection': 'Upgrade', 'Upgrade': 'websocket',
                                     'Sec-WebSocket-Version': '13',
                                     'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ=='})

    # Keep an ordinary streaming request active across SIGTERM. Unlike a
    # WebSocket, it counts as an in-flight request during server shutdown.
    stream = stack.enter_context(closing(HTTPConnection('127.0.0.1', port, timeout=5)))
    stream.request('GET', '/api/traffic', headers=session)
    response = stack.enter_context(stream.getresponse())
    if response.status != 200 or 'down' not in json.loads(response.readline()):
        raise RuntimeError('Missing HTTP traffic sample')


def verify(archive: Path, web: Path) -> None:
    if not (web / 'index.html').is_file():
        raise ValueError('Missing Flutter web build')
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        binary = root / 'bin' / 'clashx-web'
        binary.parent.mkdir()
        with tarfile.open(archive, 'r|gz') as tar:
            entry = tar.next()
            if not entry or entry.name != binary.name or not entry.isfile() or not entry.mode & 0o100:
                raise ValueError('Expected a single clashx-web executable')
            with tar.extractfile(entry) as src, binary.open('xb') as dst:
                shutil.copyfileobj(src, dst)
            if tar.next() is not None:
                raise ValueError('Unexpected extra archive member')
        binary.chmod(0o700)
        cwd = root / 'empty'
        cwd.mkdir()
        home = root / 'data'
        home.mkdir()
        (home / 'config.yaml').write_text('mixed-port: 0\ntun: {enable: false}\nrules: ["MATCH,DIRECT"]\n')
        for args, expected in [(['--help'], 0), (['unexpected'], 2)]:
            result = subprocess.run([binary, *args], cwd=cwd, env={'HOME': str(root)},
                                    capture_output=True, timeout=5)
            if result.returncode != expected or b'clashx-web' not in result.stderr:
                raise RuntimeError('Unexpected standalone CLI usage')
        log = root / 'startup.log'
        @contextmanager
        def instance():
            with log.open('wb') as output, subprocess.Popen(
                [binary, '--listen', '127.0.0.1:0', '--home', home], cwd=cwd,
                env={'HOME': str(root), 'CLASHX_SECRET': 'demo+test&only'},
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
                    yield int(match[1]), match[2].decode('ascii')
                finally:
                    server.terminate()
                    try:
                        server.wait(timeout=6)
                    except subprocess.TimeoutExpired:
                        server.kill()
                        raise
                if server.returncode or list(cwd.iterdir()) or list(binary.parent.iterdir()) != [binary]:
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
        with instance() as (port, login_path), ExitStack() as stack:
            check_service(port, login_path, web, stack)
            api_request(port, '/api/configs?force=true', 204, headers, 'PUT', json.dumps({'payload': profile}))
            api_request(port, '/api/configs?force=true', 400, headers, 'PUT', json.dumps({'payload': 'rules: ['}))
            api_request(port, '/active.yaml', 404)
        with instance() as (port, _):
            _, body = api_request(port, '/api/proxies', headers=headers)
            if set(json.loads(body)['proxies']['restored']['all']) != {'local-node', 'provider-node'}:
                raise RuntimeError('Missing saved proxy or provider after restart')
    print('Standalone web release: embedded assets, login, API, WebSocket and restart verified')


if __name__ == '__main__':
    verify(Path(sys.argv[1]), Path(sys.argv[2]))
