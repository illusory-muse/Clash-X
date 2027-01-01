#!/usr/bin/env python3
"""Desktop smoke: clashx-core host + concord subprocess.

Starts the host the way the Flutter app does and exercises the protocol
surface: /cx/v1 snapshot/runtime transactions, standard REST proxying,
mixed-port proxy loopback and switch, selection, delay, PATCH,
shutdown, and host exit when the concord child is killed. Also checks
the EasyTier node loads in concord -t with no warning.
Usage: host_smoke.py <clashx-core-binary>
"""
import http.server
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path


def free_port():
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


def concord_child(parent_pid):
    """PID of the concord subprocess of the host (Linux /proc scan)."""
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            stat = (entry / "stat").read_text()
            ppid = int(stat.rsplit(") ", 1)[1].split()[1])
            if ppid != parent_pid:
                continue
            cmdline = (entry / "cmdline").read_bytes().split(b"\0")
            if cmdline and b"concord" in cmdline[0]:
                return int(entry.name)
        except (OSError, ValueError, IndexError):
            continue
    return None


def main():
    host = Path(sys.argv[1]).resolve()
    concord = host.parent / ("concord.exe" if os.name == "nt" else "concord")
    assert concord.is_file(), f"concord binary missing beside host: {concord}"
    work = Path(tempfile.mkdtemp(prefix="clashx-smoke-"))
    home = work / "home"
    home.mkdir()
    mixed, ctrl = free_port(), free_port()
    secret = "smoke-secret"
    cfg = f"""mixed-port: {mixed}
mode: rule
log-level: info
proxies:
  - name: direct-node
    type: direct
  - name: EasyTier
    type: easytier
    network-name: clashx-smoke
    network-secret: smoke-secret
    hostname: clashx-smoke
    ipv4: 10.144.144.1/24
    listeners: [tcp://127.0.0.1:{free_port()}]
proxy-groups:
  - name: PROXY
    type: select
    proxies: [direct-node, EasyTier, DIRECT]
rules:
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - MATCH,PROXY
"""
    (work / "runtime.yaml").write_text(cfg)
    check = subprocess.run([str(concord), "-t", "-c", str(work / "runtime.yaml")],
                           capture_output=True, text=True, timeout=30)
    print("concord -t:", check.stdout.strip())
    assert check.returncode == 0, check.stderr
    # EasyTier is built into the core since concord 7305c41.
    assert "easytier" not in check.stdout.lower(), \
        "EasyTier node parked or warned"

    (home / "runtime.yaml").write_text(cfg)
    credential = home / "credential"
    credential.write_text(secret)
    credential.chmod(0o600)
    proc = subprocess.Popen(
        [str(host), "--home", str(home), "--config", str(home / "runtime.yaml"),
         "--controller", f"127.0.0.1:{ctrl}", "--secret-file", str(credential),
         "--parent-pid", str(os.getpid())],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def req(method, path, body=None, auth=True):
        data = json.dumps(body).encode() if body is not None else None
        request = urllib.request.Request(
            f"http://127.0.0.1:{ctrl}{path}", data=data, method=method,
            headers={"Content-Type": "application/json",
                     **({"Authorization": f"Bearer {secret}"} if auth else {})})
        try:
            with urllib.request.urlopen(request, timeout=10) as resp:
                return resp.status, resp.read().decode()
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode()

    try:
        deadline = time.time() + 30
        while True:
            try:
                status, body = req("GET", "/cx/v1/snapshot")
                if status == 200:
                    break
            except Exception as error:  # noqa: BLE001 - startup polling
                body = str(error)
            if proc.poll() is not None or time.time() > deadline:
                print("host failed to start:", proc.poll(), body)
                print(proc.stdout.read())
                return 1
            time.sleep(0.2)
        snap = json.loads(body)
        assert snap["host"] == "desktop" and snap["mixedPort"] == mixed, snap
        assert req("GET", "/version")[0] == 200
        assert req("GET", "/proxies", auth=False)[0] == 401
        status, body = req("GET", "/proxies")
        assert status == 200 and "EasyTier" in body, body[:200]

        server = http.server.HTTPServer(("127.0.0.1", 0),
                                        http.server.SimpleHTTPRequestHandler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        target = server.server_address[1]
        opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({"http": f"http://127.0.0.1:{mixed}"}))
        assert opener.open(f"http://127.0.0.1:{target}/", timeout=5).status == 200

        def command(change, ident):
            status, body = req("GET", "/cx/v1/snapshot")
            snap = json.loads(body)
            status, body = req("PUT", "/cx/v1/runtime", {
                **change, "id": ident, "sessionId": snap["sessionId"],
                "expectedSequence": snap["sequence"]})
            return status, json.loads(req("GET", "/cx/v1/snapshot")[1])

        status, snap = command({"mode": "global"}, "smoke-command-0001")
        assert status == 200 and snap["mode"] == "global", snap
        status, snap = command({"payload": cfg.replace("mode: rule", "mode: direct")},
                               "smoke-command-0002")
        assert status == 200 and snap["mode"] == "direct", snap
        status, snap = command({"payload": cfg.replace("MATCH,PROXY", "MATCH,NOPE")},
                               "smoke-command-0003")
        assert status == 400 and snap["mode"] == "direct", (status, snap)
        assert snap["lastOperation"]["outcome"] == "rejected", snap

        assert req("PUT", "/proxies/PROXY", {"name": "DIRECT"})[0] == 204
        assert req("PUT", "/proxies/NOPE", {"name": "DIRECT"})[0] == 404
        status, body = req("GET", f"/proxies/direct-node/delay"
                           f"?url=http://127.0.0.1:{target}/&timeout=3000&expected=200")
        assert status == 200 and "delay" in body, (status, body)
        assert req("PATCH", "/configs", {"mode": "rule"})[0] == 204

        # Probe job (upstream /cx/v1/probes) on concord REST.
        status, body = req("POST", "/cx/v1/probes",
                           {"group": "PROXY", "url": f"http://127.0.0.1:{target}/",
                            "timeout": 3000, "expected": "200"})
        assert status == 200, (status, body)
        job = json.loads(body)
        deadline = time.time() + 15
        while job["state"] == "running" and time.time() < deadline:
            time.sleep(0.2)
            job = json.loads(req("GET", f"/cx/v1/probes/{job['id']}")[1])
        assert job["state"] == "done", job
        assert any(leaf["ref"]["name"] == "direct-node"
                   and leaf["outcome"] == "ok" for leaf in job["leaves"]), job

        # Provider refresh with no HTTP providers is an empty success.
        status, body = req("POST", "/cx/v1/providers/refresh", {})
        assert status == 200 and json.loads(body)["updated"] == [], (status, body)

        # Unavailable node stays in its group (concord 7372071) and a
        # profile concord refuses leaves the running config in place.
        bad = cfg.replace("type: direct", "type: no-such-type")
        status, snap = command({"payload": bad}, "smoke-command-0004")
        if status == 200:
            body = req("GET", "/proxies")[1]
            assert "unavailable" in body, body[:400]
            status, snap = command({"payload": cfg}, "smoke-command-0005")
            assert status == 200, snap
        status, snap = command(
            {"payload": cfg + "tun: {enable: false, stack: bogus}\n"},
            "smoke-command-0006")
        assert status == 400, (status, snap)
        # Whole-profile apply must move the mixed listener (PUT /configs
        # ?force=true): without force concord keeps the old listener
        # settings and host verification rolls the change back.
        mixed2 = free_port()
        status, snap = command(
            {"payload": cfg.replace(f"mixed-port: {mixed}", f"mixed-port: {mixed2}")},
            "smoke-command-0007")
        assert status == 200 and snap["mixedPort"] == mixed2, (status, snap)
        opener2 = urllib.request.build_opener(
            urllib.request.ProxyHandler({"http": f"http://127.0.0.1:{mixed2}"}))
        assert opener2.open(f"http://127.0.0.1:{target}/", timeout=5).status == 200
        status, snap = command({"payload": cfg}, "smoke-command-0008")
        assert status == 200 and snap["mixedPort"] == mixed, (status, snap)

        assert req("POST", "/cx/shutdown")[0] == 204
        assert proc.wait(timeout=10) == 0

        # A concord child that dies on its own must take the host down so
        # the supervisor restart path runs, instead of the host serving
        # snapshots while every proxied call 502s.
        proc2 = subprocess.Popen(
            [str(host), "--home", str(home), "--config", str(home / "runtime.yaml"),
             "--controller", f"127.0.0.1:{ctrl}", "--secret-file", str(credential),
             "--parent-pid", str(os.getpid())],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            deadline = time.time() + 30
            while True:
                try:
                    if req("GET", "/cx/v1/snapshot")[0] == 200:
                        break
                except Exception:  # noqa: BLE001 - startup polling
                    pass
                assert proc2.poll() is None and time.time() < deadline, \
                    "host failed to restart for child-kill check"
                time.sleep(0.2)
            child = concord_child(proc2.pid)
            assert child is not None, "concord child not found"
            os.kill(child, 9)
            assert proc2.wait(timeout=10) is not None
        finally:
            if proc2.poll() is None:
                proc2.kill()
        print("host smoke OK")
        return 0
    finally:
        if proc.poll() is None:
            proc.kill()


if __name__ == "__main__":
    sys.exit(main())
