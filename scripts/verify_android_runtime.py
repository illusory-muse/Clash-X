#!/usr/bin/env python3
"""Exercise process death on a dedicated Android test AVD with an active DIRECT profile."""
import argparse
from contextlib import contextmanager
from pathlib import Path
import random
import re
import subprocess
import time

PACKAGE = 'com.clashx.app'
VPN = PACKAGE + ':vpn'
ENGINE = PACKAGE + ':engine'


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


class Emulator:
    def __init__(self, adb, serial, name, port):
        require(re.fullmatch('emulator-[0-9]+', serial), 'A local emulator serial is required')
        require(name.startswith('CXCheck'), 'Only disposable CXCheck* AVDs are supported')
        require(0 < port < 65536, 'Invalid mixed port')
        self.command = [adb, '-s', serial]
        self.name = name
        self.port = port
        self.verify_target()

    def run(self, *args):
        return subprocess.check_output([*self.command, *args], timeout=15).decode().strip()

    def shell(self, *args):
        return self.run('shell', *args)

    def verify_target(self):
        actual = self.run('emu', 'avd', 'name').splitlines()[0].strip()
        require(actual == self.name == self.shell('getprop', 'ro.boot.qemu.avd_name'), 'Unexpected AVD')
        require(self.shell('getprop', 'sys.boot_completed') == '1', 'AVD has not booted')

    def pid(self, process):
        value = self.shell(f'pidof {process} || true')
        if value:
            require(value.isdecimal() and int(value) > 1, 'Expected exactly one process')
        return value

    def network(self):
        match = re.search(r'network\{(\d+)\}[^\n]+VPN CONNECTED extra: VPN:com\.clashx\.app\b',
                          self.shell('dumpsys', 'connectivity'))
        return match[1] if match else None

    def crash(self, process):
        self.verify_target()
        target = self.pid(process)
        require(target and process in (PACKAGE, VPN, ENGINE), 'No target process')
        require(self.pid(process) == target, 'Target changed before fault injection')
        self.shell('am', 'crash', target)
        return target

    @contextmanager
    def peer(self, command):
        with subprocess.Popen([*self.command, 'shell', '-T', command], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE) as peer:
            try:
                yield peer
            finally:
                peer.stdin.close()
                peer.terminate()

    @contextmanager
    def echo(self):
        # Windows adb shell treats Ctrl-Z as EOF and translates LF even in
        # non-PTY mode. Use a text-safe port and a printable random payload.
        dst = (random.randrange(140, 170) << 8) | random.randrange(48, 123)
        # Both sockets live on emulator loopback. This tests mixed-port
        # forwarding independently of the continued existence of the TUN.
        with self.peer(f'toybox nc -l -s 127.0.0.1 -p {dst} -W 30 /system/bin/cat'):
            time.sleep(0.4)
            with self.peer(f'toybox nc -W 12 -w 4 127.0.0.1 {self.port}') as client:
                def exchange(data, count):
                    client.stdin.write(data)
                    client.stdin.flush()
                    return client.stdout.read(count)

                require(exchange(b'\x05\x01\x00', 2) == b'\x05\x00', 'SOCKS authentication failed')
                request = b'\x05\x01\x00\x01\x7f\x00\x00\x01' + dst.to_bytes(2, 'big')
                require(exchange(request, 10)[:2] == b'\x05\x00', 'SOCKS connect failed')

                def probe():
                    data = random.randbytes(32).hex().encode()
                    require(exchange(data, len(data)) == data, 'Lost data on the existing connection')

                probe()
                yield probe
                probe()

    def foreground(self):
        state = self.shell('dumpsys', 'activity', 'services', PACKAGE + '/.ClashXVpnService')
        return 'isForeground=true' in state and 'app=ProcessRecord{' in state

    def verify(self, fault):
        owner, engine, network = self.pid(VPN), self.pid(ENGINE), self.network()
        require(owner and engine and network and self.foreground(), 'Start the test VPN first')
        if fault == 'ui':
            require(self.pid(PACKAGE), 'Open the UI first')
            self.shell('input', 'keyevent', 'HOME')
            time.sleep(1)
            with self.echo() as probe:
                old = self.crash(PACKAGE)
                for _ in range(10):
                    time.sleep(0.2)
                    probe()
                require(self.pid(PACKAGE) != old, 'UI did not exit')
                self.shell('am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
                time.sleep(2)
                require(self.pid(PACKAGE) and self.pid(ENGINE) == engine, 'Engine restarted or UI failed')
            require(self.pid(VPN) == owner and self.network() == network, 'VPN replaced on reattach')
        else:
            require('.MainActivity' not in self.shell('dumpsys', 'activity', 'activities', PACKAGE),
                    'Remove the test Activity from recents before the service check')
            process = ENGINE if fault == 'engine' else VPN
            with self.echo():
                pass
            old = self.crash(process)
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                current = self.network()
                if fault == 'engine':
                    require(self.pid(VPN) == owner and current == network, 'Lost supervisor or VPN')
                if current and self.pid(process) not in ('', old) and self.foreground():
                    if re.search(rf':{self.port}\s', self.shell('ss -ltn 2>/dev/null || true')):
                        break
                time.sleep(0.3)
            else:
                raise RuntimeError('No recovery within 30 seconds')
            with self.echo():
                pass
        require(self.foreground(), 'VPN is not running as a foreground service')
        print(f'{fault}: forwarding OK, network {network} -> {self.network()}, '
              f'owner {owner} -> {self.pid(VPN)}, engine {engine} -> {self.pid(ENGINE)}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--adb', default='adb', type=Path)
    parser.add_argument('--serial', required=True)
    parser.add_argument('--avd', required=True)
    parser.add_argument('--port', type=int, default=7890)
    parser.add_argument('--crash-test-process', required=True, choices=['ui', 'vpn', 'engine'])
    args = parser.parse_args()
    Emulator(str(args.adb), args.serial, args.avd, args.port).verify(args.crash_test_process)
