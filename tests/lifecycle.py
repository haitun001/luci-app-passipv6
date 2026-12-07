#!/usr/bin/env python3
"""Run ONLY inside the disposable ImmortalWrt VM after installing the package."""
import json
import os
import pathlib
import signal
import subprocess
import time


def run(*args, check=True):
    result = subprocess.run(args, text=True, capture_output=True)
    if check and result.returncode:
        raise AssertionError(f'{args}: {result.stderr} {result.stdout}')
    return result


def status():
    return json.loads(run('ubus', 'call', 'luci.passipv6', 'status').stdout)


def rules():
    return '\n'.join(run('nft', '-s', 'list', 'table', family, 'passipv6').stdout for family in ['inet', 'bridge'])


def helper_pid():
    for p in pathlib.Path('/proc').glob('[0-9]*/cmdline'):
        try:
            if p.read_bytes().split(b'\0')[:2] == [b'/usr/libexec/passipv6-ra', b'daemon']:
                return int(p.parent.name)
        except FileNotFoundError:
            pass
    return None


def wait_applied():
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if status()['applied']:
            return
        time.sleep(.2)
    raise AssertionError('The service did not recover')


assert os.environ.get('PASSIPV6_TEST_VM') == '1', 'Explicit disposable VM opt-in is required'
assert run('uci', '-q', 'get', 'system.@system[0].hostname').stdout.strip() == 'ImmortalWrt', 'Use the test VM only'
assert status()['applied']
assert status()['ra_ready']
before = rules()
run('uci', 'set', 'passipv6.main.mac=invalid')
run('uci', 'commit', 'passipv6')
result = run('/usr/libexec/passipv6', 'reload', check=False)
assert result.returncode != 0
assert rules() == before
assert status()['error']
run('uci', 'set', 'passipv6.main.mac=52:55:c0:a8:01:02')
run('uci', 'commit', 'passipv6')
assert json.loads(run('ubus', 'call', 'luci.passipv6', 'apply').stdout)['success']
assert status()['applied']
print('PASS: invalid configuration retains policy and a no-delta retry recovers', flush=True)
for action in ['reload', 'restart']:
    before = rules()
    run('/etc/init.d/firewall', action)
    assert status()['applied']
    assert rules() == before
    print(f'PASS: firewall {action} preserves the allowlist', flush=True)
processes = [subprocess.Popen(['/usr/libexec/passipv6', 'reload']) for _ in range(3)]
assert all(p.wait(timeout=15) == 0 for p in processes)
assert status()['applied']
assert rules() == before
assert json.loads(run('ubus', 'call', 'luci.passipv6', 'devices').stdout)['devices']
print('PASS: concurrent reloads, RPC device enumeration and policy consistency', flush=True)

checkpoint = pathlib.Path('/etc/passipv6/last-good.json').read_bytes()
snapshot = pathlib.Path('/var/run/passipv6/ra-active.json').read_bytes()
helper = pathlib.Path('/usr/libexec/passipv6-ra')
real = helper.with_suffix('.real')
helper.rename(real)
try:
    helper.write_text('#!/bin/sh\n[ "$1" != commit ] || exit 1\nexec /usr/libexec/passipv6-ra.real "$@"\n')
    helper.chmod(0o755)
    run('uci', 'add_list', 'passipv6.main.mac=02:00:00:00:00:0c')
    run('uci', 'commit', 'passipv6')
    assert run('/usr/libexec/passipv6', 'reload', check=False).returncode != 0
    assert rules() == before
    assert pathlib.Path('/etc/passipv6/last-good.json').read_bytes() == checkpoint
    assert pathlib.Path('/var/run/passipv6/ra-active.json').read_bytes() == snapshot
    assert status()['ra_ready'] and not status()['applied']
finally:
    helper.unlink()
    real.rename(helper)
    run('uci', 'set', 'passipv6.main.mac=52:55:c0:a8:01:02')
    run('uci', 'commit', 'passipv6')
run('/usr/libexec/passipv6', 'reload')
assert status()['applied']
print('PASS: failed helper commit restores both tables, active RA snapshot and last-good configuration', flush=True)

for family in ['inet', 'bridge']:
    original = json.loads(run('nft', '-j', 'list', 'table', family, 'passipv6').stdout)
    for index in range(sum('rule' in entry for entry in original['nftables'])):
        table = json.loads(run('nft', '-j', 'list', 'table', family, 'passipv6').stdout)
        rule = [entry['rule'] for entry in table['nftables'] if 'rule' in entry][index]
        command = ['nft', 'replace', 'rule', family, 'passipv6', rule['chain'],
                   'handle', str(rule['handle']), 'counter', 'accept']
        if rule.get('comment'):
            command.extend(['comment', '"' + rule['comment'] + '"'])
        run(*command)
        assert not status()['active'], f'Replaced {family}/{rule["chain"]} rule was accepted'
        run('/usr/libexec/passipv6', 'reload')
        assert status()['applied']
run('nft', 'delete', 'element', 'bridge', 'passipv6', 'lan_ports', '{', '"eth0"', '}')
assert not status()['active'], 'Missing protected bridge ports must be detected'
run('/usr/libexec/passipv6', 'reload')
assert status()['applied']
print('PASS: status detects replaced ingress, egress, RA and DHCPv6 rules with unchanged rule counts, and missing LAN ports', flush=True)

daemon = helper_pid()
assert daemon
os.kill(daemon, signal.SIGSTOP)
try:
    assert not status()['ra_ready'] and not status()['applied']
    assert rules() == before
finally:
    os.kill(daemon, signal.SIGKILL)
wait_applied()
assert rules() == before
print('PASS: helper failure keeps filtering enforced, reports failure and recovers through procd', flush=True)

wrapper = pathlib.Path('/usr/share/passipv6/daemon.sh')
original = wrapper.read_bytes()
previous_pid = helper_pid()
try:
    wrapper.write_bytes(original + b'\n# changed package file\n')
    run('/etc/init.d/passipv6', 'start')
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if helper_pid() not in [None, previous_pid] and status()['applied']:
            break
        time.sleep(.2)
    else:
        raise AssertionError('Changed program files did not replace the running helper')
finally:
    wrapper.write_bytes(original)
    run('/etc/init.d/passipv6', 'start')
wait_applied()
assert rules() == before
print('PASS: package file changes replace the helper without removing the policy', flush=True)


def set_enabled(value):
    run('uci', 'set', 'passipv6.main.enabled=' + value)
    run('uci', 'commit', 'passipv6')


def assert_disabled():
    s = status()
    assert s['enabled'] is False and s['applied'] and not s['active'] and not s['ra_ready'], s
    assert helper_pid() is None
    assert not pathlib.Path('/var/run/passipv6/ra-active.json').exists()
    tables = json.loads(run('nft', '-j', 'list', 'tables').stdout)['nftables']
    assert not any(e.get('table', {}).get('name') == 'passipv6' for e in tables)
    services = json.loads(run('ubus', 'call', 'service', 'list', '{"name":"passipv6"}').stdout)
    assert not services.get('passipv6', {}).get('instances', {}).get('ra')


allowlist = run('uci', 'get', 'passipv6.main.mac').stdout
unrelated = run('nft', '-s', 'list', 'table', 'inet', 'fw4').stdout
checkpoint = pathlib.Path('/etc/passipv6/last-good.json').read_bytes()
nft_binary = pathlib.Path('/usr/sbin/nft')
nft_real = nft_binary.with_suffix('.real')
nft_binary.rename(nft_real)
try:
    nft_binary.write_text('#!/bin/sh\ncase "$*" in *--file*) exit 1 ;; esac\nexec /usr/sbin/nft.real "$@"\n')
    nft_binary.chmod(0o755)
    set_enabled('0')
    assert run('/usr/libexec/passipv6', 'reload', check=False).returncode != 0
    assert rules() == before and helper_pid() is not None
    assert pathlib.Path('/etc/passipv6/last-good.json').read_bytes() == checkpoint
    assert not status()['applied']
finally:
    nft_binary.unlink()
    nft_real.rename(nft_binary)
run('/usr/libexec/passipv6', 'reload')
assert_disabled()
assert run('uci', 'get', 'passipv6.main.mac').stdout == allowlist
print('PASS: failed disable retains both tables, helper and recovery state; retry removes the policy', flush=True)

for action in ['reload', 'restart']:
    run('/etc/init.d/firewall', action)
    assert_disabled()
run('/etc/init.d/passipv6', 'restart')
assert_disabled()
processes = [subprocess.Popen(['/usr/libexec/passipv6', 'reload']) for _ in range(3)]
assert all(p.wait(timeout=15) == 0 for p in processes)
assert_disabled()
print('PASS: disabled service stays stopped across firewall and service lifecycle and concurrent reapply', flush=True)

run('uci', 'set', 'firewall.@defaults[0].flow_offloading_hw=1')
run('uci', 'set', 'network.lan.device=missing-bridge')
run('uci', 'commit', 'firewall')
run('uci', 'commit', 'network')
try:
    run('/usr/libexec/passipv6', 'check')
    run('/usr/libexec/passipv6', 'reload')
    assert_disabled()
    assert json.loads(run('ubus', 'call', 'luci.passipv6', 'devices').stdout)['devices']
finally:
    run('uci', 'set', 'firewall.@defaults[0].flow_offloading_hw=0')
    run('uci', 'set', 'network.lan.device=br-lan')
    run('uci', 'commit', 'firewall')
    run('uci', 'commit', 'network')
print('PASS: disable and offline allowlist discovery do not require a supported filtering path', flush=True)

run('uci', 'set', 'network.passipv6_test=device')
run('uci', 'set', 'network.passipv6_test.name=br-p6-missing')
run('uci', 'set', 'network.passipv6_test.type=bridge')
run('uci', 'set', 'network.lan.device=br-p6-missing')
run('uci', 'commit', 'network')
try:
    set_enabled('1')
    assert run('/usr/libexec/passipv6', 'reload', check=False).returncode != 0
    assert helper_pid() is None
    assert run('nft', 'list', 'table', 'bridge', 'passipv6', check=False).returncode != 0
    assert run('nft', 'list', 'table', 'inet', 'passipv6', check=False).returncode != 0
finally:
    run('uci', 'delete', 'network.passipv6_test')
    run('uci', 'set', 'network.lan.device=br-lan')
    run('uci', 'commit', 'network')
    set_enabled('0')
    run('/usr/libexec/passipv6', 'reload')
assert_disabled()
print('PASS: enabling without a live bridge retains the previously disabled policy', flush=True)

checkpoint = pathlib.Path('/etc/passipv6/last-good.json').read_bytes()
helper.rename(real)
try:
    helper.write_text('#!/bin/sh\nexit 1\n')
    helper.chmod(0o755)
    set_enabled('1')
    assert run('/usr/libexec/passipv6', 'reload', check=False).returncode != 0
    assert helper_pid() is None and not status()['applied']
    assert pathlib.Path('/etc/passipv6/last-good.json').read_bytes() == checkpoint
finally:
    helper.unlink()
    real.rename(helper)
run('/usr/libexec/passipv6', 'reload')
assert status()['applied'] and status()['ra_ready']
assert rules() == before
assert run('nft', '-s', 'list', 'table', 'inet', 'fw4').stdout == unrelated
print('PASS: failed enable restores disabled state; retry restores the preserved allowlist without changing fw4', flush=True)

os.kill(helper_pid(), signal.SIGSTOP)
set_enabled('0')
run('/usr/libexec/passipv6', 'reload')
assert_disabled()
set_enabled('1')
run('/usr/libexec/passipv6', 'reload')
assert status()['applied'] and status()['ra_ready']
print('PASS: disabling stops even a suspended helper and re-enabling restores confirmed protection', flush=True)
