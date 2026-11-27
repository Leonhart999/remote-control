"""Parser for `remote-control doctor` output (network diagnostics).

The exe only prints `DoctorReport::to_plain_text` (apps/remote-control/src/doctor.rs). This module turns that text
back into the structured report the egui lobby shows (`net_check_panel` in apps/remote-control/src/lobby/ui.rs),
including each item's fix actions, which the text does not print. The actions are rebuilt by matching each printed
title against the strings in `build_report` and replaying its conditions from the printed title/detail/guidance and
the "technical details" raw lines.

Mirrors doctor.rs of remote-control 0.3.8. When upstream changes a title or a condition, update the matching rule
below (each rule names the build_report section and line range it mirrors).

Standard library only; no imports from the rest of the package.
"""
import re

# ---------------------------------------------------------------- constants copied from doctor.rs

CLASH_DIRECT_RULE = 'PROCESS-NAME,remote-control.exe,DIRECT'               # doctor.rs:33
CAPTIVE_PORTAL_URL = 'http://captive.apple.com/hotspot-detect.html'        # doctor.rs:34
# Shell targets the lobby opens for the two parameterless "open" actions (lobby/ui.rs handle_doctor_action).
OPEN_ADAPTERS_TARGET = 'ncpa.cpl'
OPEN_NETWORK_SETTINGS_TARGET = 'ms-settings:network-status'

# FixAction::label() and needs_admin() (doctor.rs:80-102). CopyText/OpenUrl carry their own labels.
_FIXED_LABELS = {
    'enable_public': ('开启公网辅助连接', 'Enable Public Assist'),
    'enable_lan': ('开启局域网发现', 'Enable LAN Discovery'),
    'enable_ipv6': ('一键开启 IPv6', 'Enable IPv6'),
    'allow_firewall': ('一键放行防火墙', 'Allow in Firewall'),
    'set_private': ('一键切为专用网络', 'Switch to Private Network'),
    'open_adapters': ('打开网络连接', 'Open Network Adapters'),
    'open_network_settings': ('打开网络设置', 'Open Network Settings'),
    'jump_relays': ('去配置自建中转', 'Configure Private Relay'),
}
_ADMIN_KINDS = {'enable_ipv6', 'allow_firewall', 'set_private'}
# fix-net subcommands built in run_fix_elevated (doctor.rs:262-277).
_FIX_SUBCOMMANDS = {'allow_firewall': ['allow-firewall'], 'set_private': ['set-private-network']}

LEVELS = {'OK': 'ok', 'WARN': 'warn', 'ERR': 'err', 'INFO': 'info'}

# ---------------------------------------------------------------- line-level regexes

_ANSI_RE = re.compile(r'\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]')
# tracing-subscriber fmt lines, e.g. "2026-11-28T03:39:34.123Z  WARN iroh::socket: ...".
_TRACE_RE = re.compile(
    r'^\s*\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\s+'
    r'(?:TRACE|DEBUG|INFO|WARN|ERROR)\b')
# to_plain_text header (doctor.rs:136-141): "Remote Control {ver} — {网络诊断报告|Network Diagnostics} ({ms} ms)".
_HEADER_RE = re.compile(r'^Remote Control\s+(?P<ver>\S+)\s+\S+\s+(?P<name>网络诊断报告|Network Diagnostics)'
                        r'\s+\((?P<ms>\d+)\s*ms\)\s*$')
_TAG_RE = re.compile(r'^\[(OK|WARN|ERR|INFO)\]\s*(.*)$')
_SEPARATOR_RE = re.compile(r'^--- (?:技术详情|Details) ---\s*$')
_INDENT = ' ' * 7
_GUIDANCE_PREFIXES = ('建议: ', 'Fix: ')

# Raw lines (build_report doctor.rs:2236-2274).
_RAW_PHYSICAL_RE = re.compile(r'^physical=(?P<name>.*?) gw=(?:Some\((?P<gw>[^)]*)\)|None) '
                              r'fe80=(?P<fe80>true|false) global_v6=\d+$')
_RAW_FIREWALL_RE = re.compile(r'^firewall=(?P<fw>\w+) profile=(?P<profile>\w+) '
                              r'ipv6_reg_disabled=(?P<reg>true|false) ipv6_detour=')


def _pat(template):
    """Regex from a Rust format string: literal parts escaped, `{name}` becomes a named group."""
    out, pos = [], 0
    for m in re.finditer(r'\{(\w+)\}', template):
        out.append(re.escape(template[pos:m.start()]))
        out.append('(?P<%s>.+)' % m.group(1))
        pos = m.end()
    out.append(re.escape(template[pos:]))
    return re.compile(''.join(out) + r'\Z')


# ---------------------------------------------------------------- title rules
# (id, variant, zh title, en title). Titles are full-matched; the first matching rule wins, so more specific
# titles that share a prefix must come first. Each block names the build_report section it mirrors.

_TITLE_RULES = [
    # 1. Captive portal (doctor.rs:1392-1419)
    ('portal', 'portal', '网络被上网认证页拦截（校园网 / 酒店 Wi-Fi）', 'Captive portal detected (campus / hotel Wi-Fi)'),
    # 2. Proxy / TUN / virtual LAN (doctor.rs:1421-1507)
    ('proxy', 'tun', '检测到代理 TUN 模式接管流量', 'Proxy TUN mode is intercepting traffic'),
    ('proxy', 'vlan', '无代理干扰（检测到虚拟局域网：{names}）', 'No TUN proxy interference (virtual LAN: {names})'),
    ('proxy', 'system_proxy', '代理环境正常（已自动忽略系统代理）', 'Proxy OK (system proxy is ignored)'),
    ('proxy', 'none', '无代理或 TUN 干扰', 'No proxy or TUN interference'),
    # 3. UDP & NAT (doctor.rs:1509-1707)
    ('nat', 'no_remote', '无法跨网连接（未启用公网辅助且无自建中转）',
     'Cross-network unavailable (public assist off & no private relay)'),
    ('nat', 'public_v4', '拥有公网 IPv4（最佳直连条件）', 'Public IPv4 detected (best P2P condition)'),
    ('nat', 'udp_blocked', 'UDP 出网被拦截，无法 P2P 打洞直连', 'Outbound UDP is blocked — P2P hole-punching unavailable'),
    ('nat', 'unreachable', '无法连通任何外网探测节点', 'Cannot reach any remote probe server'),
    ('nat', 'cone', '圆锥型 NAT（具备 P2P 打洞资格）', 'Cone NAT (eligible for P2P hole-punching)'),
    ('nat', 'symmetric', '对称型 NAT（IPv4 打洞受限）', 'Symmetric NAT (IPv4 P2P limited)'),
    ('nat', 'skipped', 'IPv4 UDP 正常，但跳过 NAT 类型判断', 'IPv4 UDP works (NAT type skipped)'),
    ('nat', 'one_server', '仅 1 个节点收到 UDP 回包，未能判断 NAT 类型',
     'Only 1 server replied over UDP — NAT type undetermined'),
    # 4. IPv6 (doctor.rs:1709-1869)
    ('ipv6', 'disabled', '本机网卡未开启 IPv6 协议', 'IPv6 protocol is disabled on this PC'),
    ('ipv6', 'detour', 'IPv6 经旁路由绕行，已自动停用 IPv6 直连', 'IPv6 routed through a side router — IPv6 direct disabled'),
    ('ipv6', 'direct', 'IPv6 可直连', 'IPv6 direct connectivity ready'),
    ('ipv6', 'udp_failed', '本机有公网 IPv6，但 IPv6 UDP 不通', 'Public IPv6 present, but IPv6 UDP failed'),
    ('ipv6', 'not_probed', '本机已获取公网 IPv6（未做外网探测）', 'Public IPv6 assigned (not probed externally)'),
    ('ipv6', 'none', '上游网络未分配公网 IPv6', 'No public IPv6 assigned by router/ISP'),
    # 5. Windows Firewall (doctor.rs:1871-1938)
    ('firewall', 'blocked', 'Windows 防火墙正在阻止本程序入站', 'Windows Firewall is blocking this app'),
    ('firewall', 'missing_allow', 'Windows 防火墙尚未放行当前程序', 'No Windows Firewall allow rule for this executable'),
    ('firewall', 'allowed', 'Windows 防火墙已放行', 'Windows Firewall allows this app'),
    ('firewall', 'disabled', 'Windows 防火墙未开启（无拦截）', 'Windows Firewall is off'),
    # 6a. Private relays, one item per configured relay (doctor.rs:1941-2038)
    ('relay-own', 'ok', '自建中转正常：{host}', 'Private relay reachable: {host}'),
    ('relay-own', 'lan', '自建中转正常（局域网）：{host}', 'Private relay reachable (LAN): {host}'),
    ('relay-own', 'v6_tcp', '自建中转 TCP 可通（纯 IPv6）：{host}', 'Private relay reachable (IPv6 TCP): {host}'),
    ('relay-own', 'udp_failed', '自建中转 TCP 可通，但 7842/UDP 不通：{host}',
     'Private relay TCP OK, but 7842/UDP failed: {host}'),
    ('relay-own', 'unreachable', '自建中转连接失败：{host}', 'Private relay unreachable: {host}'),
    # 6b. Public assist (doctor.rs:2040-2097)
    ('relay-pub', 'https', '公网辅助节点已连通', 'Public assist relay reachable'),
    ('relay-pub', 'udp', '公网辅助节点 UDP 可达', 'Public assist relay reachable over UDP'),
    ('relay-pub', 'unreachable', '公共辅助节点均不可达', 'Public assist relays unreachable'),
    # 7. LAN discovery & network profile (doctor.rs:2099-2147)
    ('lan', 'off', '局域网发现已关闭', 'LAN Discovery is turned off'),
    ('lan', 'public_profile', 'Windows 当前网络类型为「公用网络」', 'Windows network profile is set to Public'),
    ('lan', 'ok', '局域网环境正常', 'LAN environment OK'),
]
_COMPILED_RULES = [(rid, variant, _pat(zh), _pat(en)) for rid, variant, zh, en in _TITLE_RULES]

# Details of the "IPv6 disabled" item (doctor.rs:1720-1741): (fix_registry, regex with optional {n} = adapter name).
# The detail fully determines the EnableIpv6 parameters, so it is preferred over the raw lines.
_IPV6_DISABLED_DETAILS = [
    (True, _pat('系统注册表禁用了 IPv6，且网卡「{n}」未勾选 Internet 协议版本 6 (TCP/IPv6)')),
    (True, _pat('Windows registry disables IPv6 and adapter "{n}" has TCP/IPv6 unchecked')),
    (True, _pat('Windows 注册表 Tcpip6\\Parameters\\DisabledComponents 禁用了 IPv6')),
    (True, _pat('Windows registry Tcpip6\\Parameters\\DisabledComponents disables IPv6')),
    (False, _pat('网卡「{n}」未启用 Internet 协议版本 6 (TCP/IPv6)（未分配 fe80:: 本地地址）')),
    (False, _pat('Adapter "{n}" has no fe80:: link-local IPv6 — "Internet Protocol Version 6 (TCP/IPv6)" is unchecked')),
]


# ---------------------------------------------------------------- action builders

def _action(kind, label_zh=None, label_en=None, **extra):
    if label_zh is None:
        label_zh, label_en = _FIXED_LABELS[kind]
    act = {'kind': kind, 'label_zh': label_zh, 'label_en': label_en, 'admin': kind in _ADMIN_KINDS}
    if kind in _FIX_SUBCOMMANDS:
        act['fix'] = list(_FIX_SUBCOMMANDS[kind])
    act.update(extra)
    return act


def _enable_ipv6(adapter, fix_registry):
    # run_fix_elevated builds `enable-ipv6 [--adapter "<name>"] [--fix-registry]` as one command-line string with
    # `"` escaped; here the same arguments are returned as an argv list, so the name is passed unquoted.
    fix = ['enable-ipv6']
    if adapter:
        fix += ['--adapter', adapter]
    if fix_registry:
        fix.append('--fix-registry')
    return _action('enable_ipv6', fix=fix)


def _router_action(ctx):
    # router_url (doctor.rs:1376-1381): the primary physical adapter's IPv4 gateway, only if it is private.
    # It is printed only in the raw line "physical=... gw=Some(ip) ..."; without it the action is omitted.
    if not ctx['router_url']:
        return []
    return [_action('open_url', '打开路由器后台', 'Open Router Admin', url=ctx['router_url'])]


def _ipv6_disabled_actions(item, ctx):
    # doctor.rs:1719-1763: EnableIpv6 { adapter_name: phys_name if the adapter lacks fe80::, fix_registry }.
    adapter, fix_registry, matched = None, False, False
    for reg, rx in _IPV6_DISABLED_DETAILS:
        m = rx.match(item['detail'])
        if m:
            adapter, fix_registry, matched = m.groupdict().get('n'), reg, True
            break
    if not matched:
        # Fallback to the raw lines if the detail wording changed upstream.
        phys = ctx['physical']
        if phys and not phys['fe80']:
            adapter = phys['name']
        fix_registry = bool(ctx['ipv6_reg_disabled'])
    actions = []
    # Rust allows adapter_name None (registry-only fix). With neither an adapter nor the registry flag the fix-net
    # call would change nothing, which build_report never produces, so the action is omitted in that case.
    if adapter or fix_registry:
        actions.append(_enable_ipv6(adapter, fix_registry))
    actions.append(_action('open_adapters'))
    return actions


def _ipv6_udp_failed_actions(item, ctx):
    # doctor.rs:1797-1829: AllowFirewall if firewall is MissingAllow|Blocked, OpenNetworkAdapters, router URL.
    actions = []
    if ctx['firewall'] in ('MissingAllow', 'Blocked'):
        actions.append(_action('allow_firewall'))
    actions.append(_action('open_adapters'))
    return actions + _router_action(ctx)


def _symmetric_nat_actions(item, ctx):
    # doctor.rs:1621-1664: router URL, then JumpRelays unless a private relay answered HTTPS.
    actions = _router_action(ctx)
    if not ctx['has_working_own_relay']:
        actions.append(_action('jump_relays'))
    return actions


def _err_only_jump_relays(item, ctx):
    # nat/udp_blocked (doctor.rs:1548-1580) and relay-pub/unreachable (doctor.rs:2067-2095): the item is Err and
    # carries JumpRelays exactly when no private relay works (otherwise Warn / Info with no actions).
    return [_action('jump_relays')] if item['level'] == 'err' else []


_ACTIONS = {
    ('portal', 'portal'): lambda i, c: [
        _action('open_url', '打开认证页面', 'Open Login Page', url=CAPTIVE_PORTAL_URL)],
    ('proxy', 'tun'): lambda i, c: [
        _action('copy', '复制 Clash 直连规则', 'Copy Clash Direct Rule', text=CLASH_DIRECT_RULE)],
    ('nat', 'no_remote'): lambda i, c: [_action('enable_public'), _action('jump_relays')],
    ('nat', 'udp_blocked'): _err_only_jump_relays,
    ('nat', 'unreachable'): lambda i, c: [_action('jump_relays')],
    ('nat', 'symmetric'): _symmetric_nat_actions,
    ('nat', 'skipped'): lambda i, c: [_action('enable_public')],
    ('ipv6', 'disabled'): _ipv6_disabled_actions,
    ('ipv6', 'udp_failed'): _ipv6_udp_failed_actions,
    ('ipv6', 'none'): lambda i, c: _router_action(c),
    ('firewall', 'blocked'): lambda i, c: [_action('allow_firewall')],
    ('firewall', 'missing_allow'): lambda i, c: [_action('allow_firewall')],
    ('relay-own', 'unreachable'): lambda i, c: [_action('jump_relays')],
    ('relay-pub', 'unreachable'): _err_only_jump_relays,
    ('lan', 'off'): lambda i, c: [_action('enable_lan')],
    ('lan', 'public_profile'): lambda i, c: [_action('set_private'), _action('open_network_settings')],
}

# Firewall state from the firewall item, used when the raw "firewall=" line is missing.
_FIREWALL_FROM_ITEM = {'blocked': 'Blocked', 'missing_allow': 'MissingAllow', 'allowed': 'Allowed',
                       'disabled': 'Disabled'}


# ---------------------------------------------------------------- parsing

def _clean_lines(text):
    lines = []
    for line in text.replace('\r\n', '\n').replace('\r', '\n').split('\n'):
        line = _ANSI_RE.sub('', line).rstrip()
        if _TRACE_RE.match(line):
            continue
        lines.append(line)
    return lines


def _identify(title):
    for rid, variant, zh, en in _COMPILED_RULES:
        if zh.match(title) or en.match(title):
            return rid, variant
    return 'unknown', None


def _is_private_v4(ip):
    # is_private_v4 (doctor.rs:844-846): RFC 1918 plus CGNAT 100.64.0.0/10.
    try:
        o = [int(p) for p in ip.split('.')]
    except ValueError:
        return False
    if len(o) != 4 or any(not 0 <= p <= 255 for p in o):
        return False
    return (o[0] == 10 or (o[0] == 172 and 16 <= o[1] <= 31) or (o[0] == 192 and o[1] == 168)
            or (o[0] == 100 and (o[1] & 0xc0) == 64))


def _context(items, variants, raw_lines):
    ctx = {'physical': None, 'router_url': None, 'firewall': None, 'ipv6_reg_disabled': None,
           'has_working_own_relay': False}
    for line in raw_lines:
        m = _RAW_PHYSICAL_RE.match(line)
        if m:
            ctx['physical'] = {'name': m.group('name'), 'gw': m.group('gw'), 'fe80': m.group('fe80') == 'true'}
            gw = m.group('gw')
            if gw and _is_private_v4(gw):
                ctx['router_url'] = 'http://%s' % gw
            continue
        m = _RAW_FIREWALL_RE.match(line)
        if m:
            ctx['firewall'] = m.group('fw')
            ctx['ipv6_reg_disabled'] = m.group('reg') == 'true'
    for item, variant in zip(items, variants):
        if item['id'] == 'firewall' and ctx['firewall'] is None:
            ctx['firewall'] = _FIREWALL_FROM_ITEM.get(variant)
        # Every own relay is printed; all variants except "unreachable" mean https_ms is Some (doctor.rs:1946-2037).
        if item['id'] == 'relay-own' and variant != 'unreachable':
            ctx['has_working_own_relay'] = True
    return ctx


def parse_report(text: str) -> dict | None:
    """Parse `remote-control doctor` output into the lobby's report structure; None if no report header is found."""
    lines = _clean_lines(text or '')
    start = next((i for i, line in enumerate(lines) if _HEADER_RE.match(line)), None)
    if start is None:
        return None
    lines = lines[start:]
    while lines and not lines[-1]:
        lines.pop()
    header = _HEADER_RE.match(lines[0])
    report = {'level': 'info', 'headline': '', 'summary': '', 'elapsed_ms': int(header.group('ms')),
              'items': [], 'raw_lines': [], 'text': '\n'.join(lines) + '\n'}

    i = 1
    m = _TAG_RE.match(lines[i]) if i < len(lines) else None
    if m:
        report['level'], report['headline'] = LEVELS[m.group(1)], m.group(2).strip()
        i += 1
    if i < len(lines) and lines[i].startswith('  ') and lines[i].strip() and not lines[i].startswith(_INDENT):
        report['summary'] = lines[i].strip()
        i += 1

    # Items: "{tag} {title}", then optional "       {detail}" and "       建议:|Fix: {guidance}" (doctor.rs:147-161).
    # Details and guidance are single-line in current doctor.rs, but one detail is a reqwest error Display string
    # (relay-own unreachable), so continuation lines are still folded into the previous field: the text after the
    # first newline of a value is printed without the 7-space indent.
    items, cur, field, blanks = [], None, None, 0
    for i in range(i, len(lines)):
        line = lines[i]
        if _SEPARATOR_RE.match(line):
            report['raw_lines'] = [ln for ln in lines[i + 1:] if ln.strip()]
            break
        if not line.strip():
            blanks += 1
            continue
        m = _TAG_RE.match(line)
        if m:
            cur = {'id': 'unknown', 'level': LEVELS[m.group(1)], 'title': m.group(2).strip(), 'detail': '',
                   'guidance': '', 'actions': []}
            items.append(cur)
            field, blanks = 'title', 0
            continue
        if cur is None:
            blanks = 0
            continue
        content = line[len(_INDENT):] if line.startswith(_INDENT) else None
        prefix = next((p for p in _GUIDANCE_PREFIXES if content is not None and content.startswith(p)), None)
        if prefix and not cur['guidance']:
            cur['guidance'], field = content[len(prefix):], 'guidance'
        elif content is not None and field == 'title':
            cur['detail'], field = content, 'detail'
        else:
            cur[field] += '\n' * (blanks + 1) + (content if content is not None else line)
        blanks = 0

    variants = []
    for item in items:
        item['id'], variant = _identify(item['title'])
        variants.append(variant)
    ctx = _context(items, variants, report['raw_lines'])
    for item, variant in zip(items, variants):
        build = _ACTIONS.get((item['id'], variant))
        item['actions'] = build(item, ctx) if build else []
    report['items'] = items
    return report
