# Verification

## 1.3.0

- UI regression tests cover the master checkbox, legacy default, save-only,
  disabled allowlist editing, confirmation of both settings, reload recovery,
  stale responses, permissions and keyboard focus. UI/installer fixtures,
  metadata/translations, native ucode policy tests and sanitized RA tests passed.
- An isolated ImmortalWrt 25.12.1 / Linux 6.12.94 VM confirmed native multicast
  RA reaches both clients with the policy disabled, and a previously denied
  client obtains DHCPv6 leases and routes IPv6. Re-enabling blocks DHCPv6 again.
  Existing real-OFFLOAD TCP/UDP revocation, LAN discovery across bridge ports,
  NDP/DAD, multicast snooping on/off and unrelated-table tests passed.
- Native lifecycle tests passed for removing both tables, stopping the helper
  including a suspended process, retaining the allowlist, disabled discovery
  without a usable bridge, and disabled preflight with unsupported offload.
  Concurrent reapply, firewall reload/restart, helper failure/recovery, changed
  program replacement, failed disable, failed enable and commit rollback passed.
  Enabling while a configured bridge is absent preserves the previously
  disabled state, including absence of the partial startup multicast guard.
  The procd process transition waits for termination before opening the new
  helper control socket; service calls do not acquire init-script locks.
- Native LuCI Save-only retained enabled filtering. Save & Apply immediately
  announced progress and confirmed disabled state after the native reload, with
  editable retained allowlist entries. Disabled same-version APK reinstall
  preserved configuration and remained disabled. Bootstrap-theme page-scope
  axe WCAG 2.2 AA checks passed in English and Simplified Chinese, including a
  320px mobile viewport without horizontal overflow and keyboard toggling.
- Native upgrade from published 1.2.0-r1 with no enable option preserved the
  configuration exactly and confirmed enabled filtering and RA readiness.
  Reboot with the disabled configuration recovered with both tables absent,
  no helper process and the allowlist preserved.
- Enabled reboot recovery and disabled net hotplug passed. Native uninstall
  removed the owned tables/include without changing fw4; reinstall preserved
  the populated configuration and restored confirmed filtering and RA delivery.
- The versioned installer passed native APK reinstall in both enabled and
  disabled states using locally supplied checksummed candidate downloads. It
  reported the correct state and preserved configuration in both cases.
- Main and 1.3.0 tag CI passed. The immutable public Release contains both APKs,
  the versioned installer and SHA256SUMS; all downloaded assets matched. The
  public latest installer also passed a disabled reinstall in the isolated VM.
- The public latest installer upgraded the reference router from 1.2.0-r1 to
  1.3.0-r1, preserving its plugin configuration exactly. Active/applied/RA-ready
  status, IPv4 HTTPS and local DNS passed. The immediate post-install comparison
  found unchanged unrelated rule structure and tracked service PIDs.
- A separate native LuCI session verified disable and re-enable on production,
  confirming both tables and the helper absent while disabled, the allowlist
  retained and editable, and enabled/applied/RA-ready status after re-enabling.
  The final setting is enabled. Against the baseline immediately before these
  toggles, unrelated configuration, rule structure and tracked PIDs were unchanged.
  Material-theme page-scope axe WCAG 2.2 AA checks passed in English at 1920px
  and Simplified Chinese at 320px, without horizontal overflow; apply progress
  appeared immediately and completed with the actual state.
- During the broader production verification window, changes to HomeProxy
  configuration and dnsmasq/cron PIDs were observed, including process/rule
  changes before the plugin upgrade. Their source was not traced. Do not infer
  that every unrelated setting/process stayed constant throughout this session.
  Network, DHCP and firewall configuration hashes were preserved; dynamic set
  members and counters were excluded from rule-structure comparisons.
- No new physical iOS/HomePod acceptance was performed. The isolated packet
  tests and successful production deployment do not extend previous hardware
  compatibility claims. Temporary build/VM dependencies and staging are cleaned
  after verification; final published packages and source records are retained.

## 1.2.0

- The policy now permits IPv6 between LAN peers while denying unauthorized
  routed access. Native packet tests on isolated ImmortalWrt 25.12.1 / Linux
  6.12.94 passed with clients behind a shared AP and on separate router LAN ports.
- The isolated run passed IPv4, link-local/ULA/global IPv6 between LAN peers,
  fresh neighbor resolution and DAD, and bidirectional TCP. The discovery
  transport matrix exercised IPv4/IPv6 mDNS, SSDP, LLMNR and PTP multicast
  addresses/ports with both unicast and multicast replies and snooping on/off.
  These are transport tests, not implementations of all those application protocols.
- Running the same regression against the extracted 1.1.0 policy reproduced the
  denied-client IPv6 peer failure across LAN bridge ports; 1.2.0 passed that path.
- Actual software-OFFLOAD TCP/UDP flows stopped in both directions on revocation.
  Unauthorized routed IPv6 and DHCPv6 allocation remained blocked; authorized
  IPv6, DHCPv6 and RA/PIO/RDNSS renewal passed. Empty allowlists, stale helper
  snapshots, failed transactions and unrelated table preservation also passed.
- UI regression/axe checks, installer fixtures, metadata/translation checks and
  sanitized native RA parser tests passed. Windows ran the UI tests; Bash
  installer tests ran under Linux because their paths are POSIX paths.
- During the initial production investigation, legacy-unicast IPv4 mDNS queries
  received AirPlay service records while ordinary multicast queries received no
  responses. AnyAirPlay's saved target can remain visible with "waiting for device"
  even when discovery has not resolved it. This does not establish that PassIPV6
  caused the complete reported application failure.
- Native candidate packages passed upgrade from 1.1.0 and same-version reinstall
  with the populated configuration and fw4 preserved. Invalid configuration,
  concurrent apply, firewall lifecycle, helper commit rollback, failure/recovery,
  changed program supervision and reboot recovery passed in the isolated VM.
  Uninstall removed the owned tables/include without changing fw4; reinstall
  restored the preserved configuration and active policy.
  Replacing each ingress, output, RA or DHCPv6 rule with accept, or removing a LAN
  port from the protected set, caused status to reject the policy as intended.
- Native Bootstrap LuCI passed page-scope axe WCAG 2.2 AA checks in English at
  1280px and Simplified Chinese at 320px, with no horizontal page overflow.
- Candidate deployment preserved the production allowlist, checked configuration
  hashes, unrelated rule structure and tracked service PIDs. Policy status, helper
  readiness, IPv4 HTTPS and local DNS passed. However, the user still reported
  HomePod discovery/connection failures. Physical application acceptance remains
  pending; candidate installation is not evidence of restored playback.
- The user also reported the connection/discovery failures with the helper stopped
  and both PassIPV6 tables removed. This comparison does not establish PassIPV6 as
  the cause, and the release makes no claim that physical HomePod playback is fixed.
- A subsequent production deployment upgraded 1.0.2-r1 directly to 1.2.0-r1 on
  the supported platform. The existing empty allowlist, checked configuration
  hashes, unrelated rule structure and tracked service PIDs were preserved.
  Native status and RPC both confirmed active filtering, applied configuration
  and RA readiness; service autostart was enabled. Uploaded APK checksums matched
  the successful CI build, and the deployment staging directory was removed.
- The main and 1.2.0 tag workflows passed, and the immutable public Release
  contains both APKs, install.sh and SHA256SUMS. All downloaded assets matched
  their checksums. The public latest bootstrap then reinstalled 1.2.0-r1 on the
  production router with configuration, allowlist and tracked service PIDs
  unchanged; active/applied/RA-ready status and autostart were confirmed again.

## 1.1.0

- Native C parser/configuration tests run with address and undefined-behavior
  sanitizers. UI regression checks include refusing application confirmation while
  RA delivery is unavailable and explaining the one-time client reconnect.
- The implementation keeps the original subnet/AP layout and odhcpd configuration.
  It blocks original multicast RAs and sends allowlisted copies through the same
  bridge so that destination filtering also applies to stale helper snapshots.
- Native packet tests passed on an isolated ImmortalWrt 25.12.1 / Linux 6.12.94 VM
  with two clients behind one pure-AP bridge and one shared router uplink. Only
  the allowed client received RA, PIO and RDNSS options and learned an RA default
  route. Renewals remained live across two router lifetimes. A stale helper
  snapshot could not deliver RAs to a removed MAC; reconnecting a denied client
  left it without an advertised default route or RDNSS option.
- The same run passed IPv4/IPv6 connectivity, actual DHCPv6 lease allocation,
  revocation of TCP/UDP with a real OFFLOAD conntrack flag, atomic transaction
  failure, repeated applies and unrelated table preservation.
- Native upgrade from 1.0.2 and same-version reinstall preserved the populated
  allowlist. Invalid configuration, concurrent reloads, firewall reload/restart,
  helper commit failure with rollback, altered guard detection, helper failure
  and procd recovery passed. Program file changes replaced the helper while
  preserving the policy. Reboot recovered active filtering and RA delivery.
- CI-built packages passed native reinstall with the populated allowlist intact.
  Uninstall removed the owned tables/include and left fw4 unchanged; reinstall
  after removal restored active filtering and RA delivery.
- Native Bootstrap LuCI passed page-scope axe WCAG 2.2 AA checks in English at
  1280px and Simplified Chinese at 320px, without horizontal overflow. Save-only
  retained the active policy; changed-selection Save & Apply confirmed the new
  allowlist after native reload. No-change apply immediately announced progress
  and then the active policy, without an intervening unsaved/save-only message.
- The published 1.1.0 bootstrap upgraded the reference router successfully.
  The populated allowlist, network/DHCP/firewall/proxy/ad-filter configuration
  hashes, unrelated nftables structure (excluding dynamic set members/counters)
  and all six tracked service PIDs were unchanged. IPv4 HTTPS and local DNS passed.
  Backend filtering, helper readiness and application confirmation were all true.
- Production counters recorded locally generated RAs being captured, allowlisted
  copies being sent, and original multicast RAs being dropped. These observations
  confirm router-side behavior; they do not prove a physical iOS client's state.
- The public Release contains both APKs, the version-pinned installer and checksums.
  Downloaded assets matched SHA256SUMS, and the public latest bootstrap matched
  the 1.1.0 installer. Both main and tag workflows passed.
- After deployment, the reference user reported that the affected, unselected
  iPhone returned to normal connectivity after one Wi-Fi reconnection. This
  evidence covers that user's reconnection/application check. The exact iOS
  version, resolver state, sleep/wake behavior and other physical clients were
  not independently recorded or tested.

## 1.0.2

- Native uclient-fetch timed out connecting directly to GitHub on the reference
  router; curl fetched the same release URL successfully. The bootstrap and
  installer now prefer curl when available and set explicit download timeouts.
- Installer tests additionally exercise curl preference, the uclient-fetch path,
  and bootstrap cleanup without executing incomplete downloads.
- The published one-line command successfully upgraded the reference router from
  1.0.0-r2 to 1.0.2-r1, then reinstalled the same version. Both runs preserved the
  populated allowlist and confirmed the active policy. Package checksums matched
  the [1.0.2 release](https://github.com/haitun001/luci-app-passipv6/releases/tag/1.0.2).
- Headless Chrome checked the installed Material-theme page in English at 1280px
  and Simplified Chinese at 320px. Both had zero page-scope axe WCAG 2.2 AA
  violations and no horizontal page overflow. No-change Save & Apply announced
  progress followed by the active policy, without unsaved or not-yet-applied
  announcements. Changed-selection and native apply-event paths have UI regression
  coverage; the live allowlist was not edited for these checks.
- The stock login page emitted an unauthenticated `uci/get` request for `luci`
  with Access denied; this also occurred when opening native Status Overview.
  Authenticated PassIPV6 checks had no page errors. The login-page issue is
  recorded separately and was not changed by this work.
- Before/after checks found unchanged network, DHCP, firewall, proxy and ad-filter
  configuration hashes, identical fw4 rules and unchanged proxy rule structure
  after excluding dynamic set members. All nine tracked service processes retained
  their PIDs and commands. DNS and IPv4 HTTPS checks passed.

## 1.0.1

- UI regression tests cover immediate save/apply announcements, backend confirmation,
  delayed and stale responses, reload recovery, cancellation, save/apply failures,
  timeouts, read-only permissions, keyboard focus and safe device-name rendering.
- Automated axe checks cover the relevant WCAG 2.2 AA structural rules. Browser
  contrast and narrow-screen checks were established on native bootstrap and
  Material themes in the development baseline; those scoped styles are retained.
- Installer fixtures cover first install, upgrade, same-version reinstall, preserving
  a populated allowlist, newer supported versions, incompatible targets, missing
  runtime dependencies, missing/duplicate checksums, corrupt downloads, failed
  preflight, solver failures, install failures and inactive policies.
- The candidate read-only preflight and policy tests passed on the reference
  ImmortalWrt 25.12.1 / Linux 6.12.94 router without applying rules.
- CI runs the source checks, UI and installer tests, builds both APKs with the
  ImmortalWrt SDK, and publishes checksummed assets only for version tags.
  See [workflow runs](https://github.com/haitun001/luci-app-passipv6/actions)
  and the [release](https://github.com/haitun001/luci-app-passipv6/releases/tag/1.0.1).

## Packet-filtering baseline

Versions through 1.0.2 retained the filtering rules from 1.0.0-r2. Its isolated
ImmortalWrt 25.12.1 / Linux 6.12.94 VM tests covered:

- IPv4 and IPv6 connectivity for allowed clients; IPv6 blocking for denied clients.
- A complete DHCPv6 Solicit/Advertise/Request/Reply exchange for an allowed client,
  and no offer reaching a denied client.
- Existing TCP/UDP flows with an actual conntrack OFFLOAD flag, followed by
  revocation blocking both directions while IPv4 and an allowed client remain live.
- Atomic rollback on an invalid nft transaction, repeated application and
  unchanged unrelated firewall tables.
- Invalid configuration recovery, concurrent reloads, firewall reload/restart,
  reboot recovery and uninstall.
- Native LuCI Save, Save & Apply, English/Chinese rendering, keyboard operation,
  320px layout and automated browser accessibility checks.

Production checks on that baseline compared unrelated configuration hashes,
firewall structures and existing service processes, and verified DNS and IPv4
HTTPS connectivity. Dynamic DNS set membership was allowed to change naturally.

## Limits

Automated accessibility checks do not replace a dedicated screen-reader audit.
Not every physical client or every future firmware has been tested. New firmware
must retain the required APIs and pass runtime checks. Hardware offload,
direct bridge-port flowtable offload, downstream-only communication and MAC
spoofing remain outside the supported guarantees.

Do not run disruptive lifecycle tests on production routers. Development
dependencies, SDKs, VM disks and staging files must be removed after local work;
source files, final packages and verification records may be retained.
