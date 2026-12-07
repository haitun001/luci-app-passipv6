'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import { connect, error as ubusError } from 'ubus';

const runDir = '/var/run/passipv6';
const checkpoint = '/etc/passipv6/last-good.json';
const raActive = runDir + '/ra-active.json';
const emptyRules = 'destroy table inet passipv6\ndestroy table bridge passipv6\n';

function normalizeMac(value) {
	if (type(value) != 'string' || !match(value, /^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/))
		die('Invalid MAC address');
	let mac = lc(value);
	if (mac == '00:00:00:00:00:00' || (int(substr(mac, 0, 2), 16) & 1))
		die('A unicast device MAC address is required');
	return mac;
}

function normalizeConfig(value) {
	if (type(value) != 'object' || type(value.network) != 'string' ||
	    !match(value.network, /^[a-zA-Z0-9_]{1,32}$/))
		die('Invalid managed network');
	let enabled = value.enabled ?? true;
	if (enabled !== true && enabled !== false && enabled !== '1' && enabled !== '0')
		die('Invalid enable setting');
	let macs = value.mac ?? [];
	if (type(macs) == 'string') macs = [macs];
	if (type(macs) != 'array' || length(macs) > 4096)
		die('Invalid MAC allowlist');
	let unique = {};
	for (let mac in macs) unique[normalizeMac(mac)] = true;
	return { enabled: enabled === true || enabled === '1', network: value.network, mac: sort(keys(unique)) };
}

function readConfig() {
	let uci = cursor();
	return normalizeConfig({
		enabled: uci.get('passipv6', 'main', 'enabled'),
		network: uci.get('passipv6', 'main', 'network'),
		mac: uci.get('passipv6', 'main', 'mac')
	});
}

function readJSON(path) {
	let content = fs.readfile(path);
	if (content == null) return null;
	try { return json(content); } catch (e) { return null; }
}

function command(commandLine) {
	let pipe = fs.popen(commandLine, 'r');
	if (!pipe) die('Unable to execute system command');
	let output = pipe.read('all');
	let code = pipe.close();
	if (code != 0) die('System command failed');
	return output;
}

function safeInterface(name) {
	if (type(name) != 'string' || !match(name, /^[a-zA-Z0-9_.:-]{1,15}$/))
		die('Invalid network device');
	return name;
}

function checkOffload(context, ruleset, hardware) {
	if (hardware == '1') die('Hardware flow offload is not supported');
	for (let entry in ruleset.nftables ?? []) {
		let ft = entry.flowtable;
		if (!ft) continue;
		let devices = ft.dev ?? ft.devices ?? [];
		if (type(devices) == 'string') devices = [devices];
		if (length(filter(context.ports, port => index(devices, port) >= 0)))
			die('Direct flow offload on LAN bridge ports is not supported');
		if (index(devices, context.bridge) >= 0 &&
		    (index(ft.flags ?? [], 'offload') >= 0 || (ft.prio ?? 0) <= -500))
			die('The LAN flowtable bypasses the supported filtering path');
	}
}

function context(config, validate) {
	let uci = cursor();
	if (validate) uci.foreach('dhcp', 'dhcp', section => {
		if (section.interface == config.network && (section.ra == 'relay' || section.ra == 'hybrid'))
			die('RA relay and hybrid modes are not supported');
	});
	let bridge = safeInterface(uci.get('network', config.network, 'device'));
	let definition;
	uci.foreach('network', 'device', section => {
		if (section.name == bridge && section.type == 'bridge') definition = section;
	});
	if (!definition) die('The managed network must use a configured Linux bridge');
	let ports = {};
	let configured = definition.ports ?? [];
	if (type(configured) == 'string') configured = [configured];
	for (let port in [...configured, ...(fs.lsdir(`/sys/class/net/${bridge}/brif`) ?? [])])
		ports[safeInterface(port)] = true;
	let result = { bridge, ports: sort(keys(ports)) };
	result.devices = filter([bridge, ...result.ports], device => fs.stat(`/sys/class/net/${device}`) != null);
	if (validate) checkOffload(result, json(command('/usr/sbin/nft -j list flowtables 2>/dev/null')),
		uci.get('firewall', '@defaults[0]', 'flow_offloading_hw'));
	return result;
}

function elements(values, quoted) {
	if (!length(values)) return '';
	return 'elements = { ' + join(', ', map(values, value => quoted ? sprintf('"%s"', value) : value)) + ' };';
}

function renderRules(config, ctx) {
	config = normalizeConfig(config);
	if (!config.enabled) return emptyRules;
	let bridge = safeInterface(ctx.bridge);
	let ports = map(ctx.ports, safeInterface);
	let devices = map(ctx.devices, safeInterface);
	let allow = `set allowed_macs { type ether_addr; ${elements(config.mac, false)} }`;
	// Switched LAN frames never enter the bridge master's IP receive path.
	let ingress = index(devices, bridge) >= 0 ? `
    chain lan_ingress {
        type filter hook ingress device "${bridge}" priority -500; policy accept;
        meta nfproto ipv6 ether saddr != @allowed_macs counter drop
    }` : '';
	return `destroy table inet passipv6
destroy table bridge passipv6
table inet passipv6 {
    ${allow}
    ${ingress}
}
table bridge passipv6 {
    ${allow}
    set lan_ports { type ifname; ${elements(ports, true)} }
    chain lan_prerouting {
        type filter hook prerouting priority -310; policy accept;
        iifname @lan_ports ether type ip6 meta l4proto udp udp dport 547 ether saddr != @allowed_macs counter drop
    }
    chain lan_output {
        type filter hook output priority 310; policy accept;
        oifname @lan_ports ether type ip6 ether daddr & 01:00:00:00:00:00 == 00:00:00:00:00:00 ether daddr != @allowed_macs counter drop
    }
    chain lan_postrouting {
        type filter hook postrouting priority 310; policy accept;
        oifname @lan_ports ether type ip6 meta l4proto ipv6-icmp icmpv6 type nd-router-advert ether daddr != @allowed_macs counter drop comment "passipv6-ra-guard"
        oifname @lan_ports ether type ip6 meta l4proto udp udp dport 546 ether daddr != @allowed_macs counter drop
    }
}
`;
}

function writeAtomic(path, data) {
	let file = fs.open(path + '.new', 'w', 0600);
	if (!file) die('Unable to write state');
	let size = file.write(data);
	file.close();
	if (size != length(data) || !fs.rename(path + '.new', path))
		die('Unable to persist state');
}

function check(helper) {
	helper ??= '/usr/libexec/passipv6-ra';
	if (!match(helper, /^\/[a-zA-Z0-9_./-]+$/)) die('Invalid RA helper path');
	let config = fs.stat('/etc/config/passipv6') ? readConfig() : normalizeConfig({ network: 'lan', mac: [] });
	let ctx = config.enabled ? context(config, true) : null;
	if (config.enabled && (index(ctx.devices, ctx.bridge) < 0 || !length(ctx.ports)))
		die('The managed LAN bridge must be available');
	let pipe = fs.popen('/usr/sbin/nft --check --file -', 'w');
	if (!pipe) die('Unable to check nftables support');
	let rules = renderRules(config, ctx);
	let written = pipe.write(rules);
	let code = pipe.close();
	if (written != length(rules) || code != 0)
		die('The kernel or nftables does not support the required IPv6 filtering rules');
	if (!config.enabled) return true;
	pipe = fs.popen(`'${helper}' check`, 'w');
	if (!pipe) die('Unable to check RA delivery support');
	let snapshot = sprintf('%J', { bridge: ctx.bridge, mac: config.mac, generation: 1 });
	written = pipe.write(snapshot);
	code = pipe.close();
	if (written != length(snapshot) || code != 0) die('Native RA capture is not supported');
	return true;
}

function nftApply(text) {
	writeAtomic(runDir + '/candidate.nft', text);
	for (let mode in ['--check ', '']) {
		if (system(`/usr/sbin/nft ${mode}--file ${runDir}/candidate.nft >${runDir}/nft-error 2>&1`) != 0)
			die('nftables rejected the policy: ' + (fs.readfile(runDir + '/nft-error') ?? 'unknown error'));
	}
}

function ownTable(family) {
	try { return json(command(`/usr/sbin/nft -j list table ${family} passipv6 2>/dev/null`)); }
	catch (e) { return null; }
}

function tablesAbsent() {
	let entries = json(command('/usr/sbin/nft -j list tables')).nftables;
	if (type(entries) != 'array') die('Unable to inspect nftables');
	return !length(filter(entries, entry => entry.table?.name == 'passipv6' &&
		index(['inet', 'bridge'], entry.table.family) >= 0));
}

function tableMacs(table) {
	for (let entry in table?.nftables ?? [])
		if (entry.set?.name == 'allowed_macs') return sort(entry.set.elem ?? []);
	return null;
}

function same(a, b) { return sprintf('%J', a) == sprintf('%J', b); }

function raCommand(action) {
	if (index(['prepare', 'commit', 'abort', 'restore', 'clear', 'status'], action) < 0)
		die('Invalid RA service operation');
	let pipe = fs.popen(`/usr/libexec/passipv6-ra ${action}`, 'r');
	if (!pipe) die('RA service is unavailable');
	let output = pipe.read('all'), code = pipe.close(), result;
	try { result = json(output); } catch (e) { die('Invalid RA service response'); }
	if (code != 0 || !result.success) die(result.error ?? 'RA service operation failed');
	return result;
}

function raStatus() {
	try { return raCommand('status'); }
	catch (e) { return { ready: false, error: e.message }; }
}

function serviceCall(method, data) {
	let bus = connect();
	if (!bus) die('Unable to contact the service manager');
	let result = bus.call('service', method, data);
	let failure = ubusError();
	bus.disconnect();
	if (failure) die('Unable to update the RA service: ' + failure);
	return result ?? {};
}

function helperRunning() {
	if (serviceCall('list', { name: 'passipv6' }).passipv6?.instances?.ra?.running) return true;
	for (let path in fs.glob('/proc/[0-9]*/cmdline') ?? []) {
		let args = split(fs.readfile(path) ?? '', chr(0));
		if ((args[0] == '/usr/libexec/passipv6-ra' && args[1] == 'daemon') ||
		    (args[0] == '/bin/sh' && args[1] == '/usr/share/passipv6/daemon.sh')) return true;
	}
	return false;
}

function waitStopped() {
	for (let attempt = 0; attempt < 50; attempt++) {
		if (!helperRunning()) return;
		sleep(100);
	}
	die('RA service did not stop');
}

function setService(enabled, network) {
	let program = enabled ? command('sha256sum /usr/libexec/passipv6-ra /usr/share/passipv6/daemon.sh') : null;
	let old = serviceCall('list', { name: 'passipv6' }).passipv6?.instances?.ra;
	if (enabled && old && old.data?.program != program) {
		serviceCall('delete', { name: 'passipv6', instance: 'ra' });
		waitStopped();
	}
	let triggers = [];
	for (let package in enabled ? ['passipv6', 'network', 'firewall'] : ['passipv6'])
		push(triggers, ['config.change', ['if', ['eq', 'package', package],
			['run_script', '/etc/init.d/passipv6', 'reload']], 1000]);
	if (enabled) push(triggers, ['interface.*', ['if', ['eq', 'interface', network],
		['run_script', '/etc/init.d/passipv6', 'reload']], 1000]);
	// procd owns this object; calling it never re-enters rpcd or an init-script lock.
	serviceCall('set', {
		name: 'passipv6', script: '/etc/init.d/passipv6', triggers,
		instances: enabled ? { ra: {
			command: ['/bin/sh', '/usr/share/passipv6/daemon.sh'],
			file: ['/usr/libexec/passipv6-ra', '/usr/share/passipv6/daemon.sh'],
			respawn: ['3600', '2', '0'], term_timeout: 2, stdout: true, stderr: true,
			data: { program }
		} } : {}
	});
}

function stopService() {
	if (serviceCall('list', { name: 'passipv6' }).passipv6)
		serviceCall('delete', { name: 'passipv6' });
	waitStopped();
}

function policyMatches(inet, bridge, ctx) {
	function matchExpr(left, right, op) { return { match: { op: op ?? '==', left, right } }; }
	function payload(protocol, field) { return { payload: { protocol, field } }; }
	let incoming = matchExpr({ meta: { key: 'iifname' } }, '@lan_ports');
	let outgoing = matchExpr({ meta: { key: 'oifname' } }, '@lan_ports');
	let ipv6 = matchExpr(payload('ether', 'type'), 'ip6');
	let deniedSource = matchExpr(payload('ether', 'saddr'), '@allowed_macs', '!=');
	let deniedTarget = matchExpr(payload('ether', 'daddr'), '@allowed_macs', '!=');
	// nft JSON omits protocol dependencies implied by the transport expression.
	let expected = {
		inet: {
			lan_ingress: { hook: 'ingress', prio: -500, rules: [[
				matchExpr({ meta: { key: 'nfproto' } }, 'ipv6'), deniedSource, { drop: null }
			]] }
		},
		bridge: {
			lan_prerouting: { hook: 'prerouting', prio: -310, rules: [[
				incoming, ipv6, matchExpr(payload('udp', 'dport'), 547), deniedSource, { drop: null }
			]] },
			lan_output: { hook: 'output', prio: 310, rules: [[
				outgoing, ipv6,
				matchExpr({ '&': [payload('ether', 'daddr'), '01:00:00:00:00:00'] }, '00:00:00:00:00:00'),
				deniedTarget, { drop: null }
			]] },
			lan_postrouting: { hook: 'postrouting', prio: 310, rules: [
				[outgoing, matchExpr(payload('icmpv6', 'type'), 'nd-router-advert'), deniedTarget, { drop: null }],
				[outgoing, ipv6, matchExpr(payload('udp', 'dport'), 546), deniedTarget, { drop: null }]
			] }
		}
	};
	for (let family, table in { inet, bridge }) {
		let entries = table?.nftables ?? [];
		let chains = filter(entries, entry => entry.chain != null);
		let rules = filter(entries, entry => entry.rule != null);
		if (length(chains) != length(keys(expected[family]))) return false;
		let count = 0;
		for (let entry in chains) {
			let chain = entry.chain, wanted = expected[family][chain.name];
			if (!wanted || chain.type != 'filter' || chain.policy != 'accept' ||
			    chain.hook != wanted.hook || chain.prio != wanted.prio) return false;
			if (family == 'inet') {
				let devices = chain.dev ?? [];
				if (type(devices) == 'string') devices = [devices];
				if (!same(devices, [ctx.bridge])) return false;
			}
			let actual = map(filter(rules, entry => entry.rule.chain == chain.name),
				entry => filter(entry.rule.expr ?? [], expr => expr.counter == null));
			if (!same(actual, wanted.rules)) return false;
			count += length(wanted.rules);
		}
		if (length(rules) != count) return false;
		let sets = filter(entries, entry => entry.set != null);
		if (length(sets) != (family == 'inet' ? 1 : 2)) return false;
		for (let entry in sets) {
			let set = entry.set;
			if (set.name == 'allowed_macs') {
				if (set.type != 'ether_addr') return false;
			} else if (family == 'bridge' && set.name == 'lan_ports') {
				if (set.type != 'ifname' || !same(sort(set.elem ?? []), sort([...ctx.ports]))) return false;
			} else return false;
		}
	}
	return true;
}

function reload() {
	fs.mkdir(runDir, 0700);
	fs.mkdir('/etc/passipv6', 0700);
	let previous = readJSON(checkpoint);
	let config, ctx, failure;
	try {
		config = readConfig();
		ctx = config.enabled ? context(config, true) : null;
	} catch (e) {
		failure = e.message;
		if (ownTable('inet') && ownTable('bridge')) {
			writeAtomic(runDir + '/status.json', sprintf('%J', { error: failure }));
			die(failure);
		}
		config = normalizeConfig(previous ?? { network: 'lan', mac: [] });
		ctx = config.enabled ? context(config, true) : null;
	}
	let oldState = readJSON(runDir + '/status.json') ?? {};
	let oldRa = fs.readfile(raActive);
	let rollback = emptyRules;
	for (let family in ['inet', 'bridge'])
		if (ownTable(family)) rollback += command(`/usr/sbin/nft -s list table ${family} passipv6`);
	let installed = false, checkpointChanged = false;
	try {
		let changed = !same(previous, config);
		if (changed) writeAtomic(checkpoint + '.pending', sprintf('%J', config));
		if (config.enabled) {
			setService(true, config.network);
			// Install the multicast guard even when netifd has not created the bridge yet.
			if (index(ctx.devices, ctx.bridge) < 0) {
				if (previous?.enabled !== false && (!ownTable('inet') || !ownTable('bridge')))
					nftApply(renderRules(config, ctx));
				die('The managed LAN bridge is not available yet');
			}
			let snapshot = { bridge: ctx.bridge, mac: config.mac, generation: (readJSON(raActive)?.generation ?? 0) + 1 };
			writeAtomic(runDir + '/ra-candidate.json', sprintf('%J', snapshot));
			raCommand('prepare');
			nftApply(renderRules(config, ctx));
			installed = true;
			writeAtomic(raActive, sprintf('%J', snapshot));
			raCommand('commit');
			let ready = raStatus();
			if (!ready.ready || !same(ready.config, snapshot)) die('RA delivery could not be confirmed');
		} else {
			if (!tablesAbsent()) nftApply(emptyRules);
			installed = true;
			setService(false, config.network);
			waitStopped();
			if (fs.stat(raActive) && !fs.unlink(raActive)) die('Unable to clear the RA snapshot');
			fs.unlink(runDir + '/ra-candidate.json');
			if (!tablesAbsent()) die('IPv6 filtering is still present');
		}
		if (changed && !fs.rename(checkpoint + '.pending', checkpoint))
			die('Policy is active but recovery state could not be committed');
		checkpointChanged = changed;
		writeAtomic(runDir + '/status.json', sprintf('%J', {
			error: failure ?? null, applied_at: time(), context: ctx
		}));
	} catch (e) {
		let message = e.message;
		try { raCommand('abort'); } catch (ignored) {}
		if (installed) {
			try {
				nftApply(rollback);
				if (oldRa != null) {
					writeAtomic(raActive, oldRa);
					writeAtomic(runDir + '/ra-candidate.json', oldRa);
					setService(true, previous?.network ?? config.network);
					raCommand('prepare');
					raCommand('restore');
				} else {
					fs.unlink(raActive);
					setService(false, previous?.network ?? config.network);
					waitStopped();
				}
				if (checkpointChanged) {
					if (previous != null) writeAtomic(checkpoint, sprintf('%J', previous));
					else fs.unlink(checkpoint);
				}
			} catch (recovery) { message += '; recovery failed: ' + recovery.message; }
		} else if (previous?.enabled === false) {
			try { setService(false, previous.network); waitStopped(); }
			catch (recovery) { message += '; recovery failed: ' + recovery.message; }
		}
		fs.unlink(checkpoint + '.pending');
		oldState.error = message;
		writeAtomic(runDir + '/status.json', sprintf('%J', oldState));
		die(message);
	}
	if (failure) die(failure);
	return true;
}

function remove() {
	fs.mkdir(runDir, 0700);
	stopService();
	fs.unlink(raActive);
	try { raCommand('clear'); } catch (ignored) {}
	nftApply(emptyRules);
	let uci = cursor();
	if (uci.get('firewall', 'passipv6', 'path') == '/usr/share/passipv6/firewall.include') {
		uci.delete('firewall', 'passipv6');
		if (!uci.commit('firewall')) die('Unable to remove firewall integration');
	}
	fs.unlink(runDir + '/status.json');
}

function status() {
	let state = readJSON(runDir + '/status.json') ?? {};
	let last = readJSON(checkpoint);
	let inet = ownTable('inet'), bridge = ownTable('bridge');
	let imac = tableMacs(inet), bmac = tableMacs(bridge);
	let config, ctx, error = state.error;
	try { config = readConfig(); ctx = config.enabled ? context(config, true) : null; }
	catch (e) { error = e.message; }
	if (config && !config.enabled) {
		let stopped = false;
		try {
			stopped = tablesAbsent() && !helperRunning() && !fs.stat(raActive) &&
				!serviceCall('list', { name: 'passipv6' }).passipv6?.instances?.ra;
		} catch (e) { error = e.message; }
		return {
			enabled: false, active: !!(inet || bridge), ra_ready: false,
			applied: !!(stopped && !error && same(config, last)),
			mac: last?.mac ?? [], network: config.network,
			error: error ?? null, applied_at: state.applied_at ?? null
		};
	}
	let live = ctx && index(ctx.devices, ctx.bridge) >= 0;
	let active = live && policyMatches(inet, bridge, ctx) &&
		imac != null && same(imac, bmac) && same(imac, last?.mac);
	let ra = raStatus(), snapshot = readJSON(raActive);
	let raReady = !!(ra.ready && snapshot && same(ra.config, snapshot) &&
		snapshot.bridge == ctx?.bridge && same(snapshot.mac, imac));
	if (!error && !raReady) error = ra.error ?? 'Router advertisement delivery is not ready';
	return {
		enabled: config?.enabled ?? true,
		active: !!active,
		ra_ready: raReady,
		applied: !!(active && raReady && !error && same(config, last) && same(ctx, state.context)),
		mac: imac ?? [], network: config?.network ?? last?.network ?? 'lan',
		error: error ?? null, applied_at: state.applied_at ?? null
	};
}

function mergeDevices(hints, leases, neighbors, fdb, allowed, ownMacs) {
	let hosts = {};
	function add(mac, source) {
		try { mac = normalizeMac(mac); } catch (e) { return null; }
		if (index(ownMacs, mac) >= 0) return null;
		let row = hosts[mac] ??= { mac, name: '', ipv4: [], ipv6: [], seen: false };
		if (source) row.seen = true;
		return row;
	}
	for (let mac in allowed) add(mac, false);
	for (let mac in fdb) add(mac, true);
	for (let entry in neighbors) {
		if (index(entry.state ?? [], 'FAILED') >= 0 || index(entry.state ?? [], 'INCOMPLETE') >= 0) continue;
		let row = add(entry.lladdr, true);
		if (!row || type(entry.dst) != 'string') continue;
		push(index(entry.dst, ':') >= 0 ? row.ipv6 : row.ipv4, entry.dst);
	}
	for (let lease in leases) {
		let row = add(lease.macaddr, false);
		if (!row) continue;
		if (lease.hostname) row.name = lease.hostname;
		if (lease.ipaddr) push(row.ipv4, lease.ipaddr);
	}
	for (let mac, hint in hints) {
		let row;
		try { row = hosts[normalizeMac(mac)]; } catch (e) { continue; }
		if (!row) continue;
		row.name = hint.name ?? row.name;
	}
	for (let mac, row in hosts) {
		for (let family in ['ipv4', 'ipv6']) {
			let ips = {};
			for (let ip in row[family]) ips[ip] = true;
			row[family] = sort(keys(ips));
		}
	}
	return map(sort(keys(hosts)), mac => hosts[mac]);
}

function parseLeases(content, now) {
	let leases = [];
	for (let line in split(content, '\n')) {
		let fields = split(trim(line), /\s+/);
		if (length(fields) < 4 || !match(fields[0], /^[0-9]+$/)) continue;
		let expires = int(fields[0]);
		if (expires != 0 && expires <= now) continue;
		push(leases, { macaddr: fields[1], ipaddr: fields[2], hostname: fields[3] == '*' ? '' : fields[3] });
	}
	return leases;
}

function devices() {
	let config = readConfig(), ctx;
	try { ctx = context(config, false); }
	catch (e) { return { devices: mergeDevices({}, [], [], [], config.mac, []) }; }
	let uci = cursor(), hints = {}, leases = [], leasefiles = {};
	uci.foreach('dhcp', 'dnsmasq', section => {
		leasefiles[section.leasefile ?? '/tmp/dhcp.leases'] = true;
	});
	for (let path in keys(leasefiles))
		push(leases, ...parseLeases(fs.readfile(path) ?? '', time()));
	uci.foreach('dhcp', 'host', section => {
		let macs = section.mac ?? [];
		if (type(macs) == 'string') macs = [macs];
		for (let mac in macs) hints[mac] = { name: section.name };
	});
	let bus = connect();
	if (!bus) die('Unable to query connected devices');
	// Calling another rpcd object synchronously here would deadlock rpcd's event loop.
	let info = bus.call('network.interface', 'dump', {});
	bus.disconnect();
	let neighbors = json(command(`/sbin/ip -j neigh show dev '${ctx.bridge}'`));
	let macs = [], own = [];
	// Linux bridge FDB records are fixed 16-byte structures; no extra bridge tool is required.
	let fdb = fs.readfile(`/sys/class/net/${ctx.bridge}/brforward`) ?? '';
	for (let offset = 0; offset + 16 <= length(fdb); offset += 16) {
		if (ord(fdb, offset + 7)) continue;
		let parts = [];
		for (let i = 0; i < 6; i++) push(parts, sprintf('%02x', ord(fdb, offset + i)));
		push(macs, join(':', parts));
	}
	for (let device in [ctx.bridge, ...ctx.ports]) {
		let address = fs.readfile(`/sys/class/net/${device}/address`);
		if (address) push(own, lc(trim(address)));
	}
	let addresses = [];
	for (let iface in info?.interface ?? [])
		if (iface.interface == config.network) addresses = iface['ipv4-address'] ?? [];
	function ipv4num(ip) {
		let parts = split(ip ?? '', '.');
		if (length(parts) != 4) return -1;
		return (int(parts[0]) << 24) | (int(parts[1]) << 16) | (int(parts[2]) << 8) | int(parts[3]);
	}
	leases = filter(leases, lease => length(filter(addresses, addr => {
		let mask = addr.mask ? (0xffffffff << (32 - addr.mask)) & 0xffffffff : 0;
		return (ipv4num(lease.ipaddr) & mask) == (ipv4num(addr.address) & mask);
	})) > 0);
	return { devices: mergeDevices(hints, leases, neighbors, macs, config.mac, own) };
}

export { normalizeMac, normalizeConfig, checkOffload, renderRules, check, reload, remove, stopService, status, mergeDevices, devices, parseLeases };
