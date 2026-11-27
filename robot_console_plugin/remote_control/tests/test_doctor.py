"""Offline tests of backend/doctor.py (parser for `remote-control doctor` output).

Samples are built from the format strings of DoctorReport::to_plain_text and build_report in
apps/remote-control/src/doctor.rs, plus one real zh report (IP addresses and relay hosts scrubbed).
doctor.py is loaded by file path so FastAPI is not needed.

Run:  python -m pytest robot_console_plugin/remote_control/tests/test_doctor.py -q -p no:anyio
"""
import importlib.util
import os

import pytest

PLUGIN_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_spec = importlib.util.spec_from_file_location('rc_doctor', os.path.join(PLUGIN_DIR, 'backend', 'doctor.py'))
doctor = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(doctor)
parse_report = doctor.parse_report

TAGS = {'ok': '[OK]  ', 'warn': '[WARN]', 'err': '[ERR] ', 'info': '[INFO]'}
ICONS = {'ok': '[OK]', 'warn': '[WARN]', 'err': '[ERR]', 'info': '[INFO]'}


def render(lang, level, headline, summary, items, raw_lines, ms=1234, version='0.3.8'):
    """Python copy of DoctorReport::to_plain_text (doctor.rs:128-170). items: (level, title, detail, guidance)."""
    zh = lang == 'zh'
    out = 'Remote Control %s — %s (%d ms)\n' % (version, '网络诊断报告' if zh else 'Network Diagnostics', ms)
    out += '%s %s\n' % (ICONS[level], headline)
    if summary:
        out += '  %s\n' % summary
    out += '\n'
    for lvl, title, detail, guidance in items:
        out += '%s %s\n' % (TAGS[lvl], title)
        if detail:
            out += '       %s\n' % detail
        if guidance:
            out += '       %s %s\n' % ('建议:' if zh else 'Fix:', guidance)
    if raw_lines:
        out += '\n--- %s ---\n' % ('技术详情' if zh else 'Details')
        for line in raw_lines:
            out += line + '\n'
    return out


def cli(lang, report):
    """run_cli output: progress line, blank line from println!("\\n{}"), report, trailing newline."""
    first = '正在检测网络环境，请稍候（约 3~5 秒）…' if lang == 'zh' else 'Checking network environment (3–5 s)…'
    return first + '\n\n' + report + '\n'


def by_id(rep, item_id):
    return [it for it in rep['items'] if it['id'] == item_id]


def kinds(item):
    return [a['kind'] for a in item['actions']]


RAW_EN = [
    'egress_v4=192.168.1.10 adapter=Ethernet',
    'physical=Ethernet gw=Some(192.168.1.1) fe80=true global_v6=1',
    'iroh udp_v4=true udp_v6=false symmetric_v4=Some(true) global_v4=Some(203.0.113.5:51234) '
    'global_v6=None portal=None',
    'firewall=MissingAllow profile=Private ipv6_reg_disabled=false ipv6_detour=None',
]

# Real `remote-control.exe doctor` output (0.3.8, zh), with ANSI-coloured tracing lines as printed on the console.
# IPs and relay hosts scrubbed.
REAL_ZH = (
    '正在检测网络环境，请稍候（约 3~5 秒）…\n'
    '\x1b[2m2026-11-27T20:04:14.567426Z\x1b[0m \x1b[33m WARN\x1b[0m \x1b[2miroh::net_report::report\x1b[0m'
    '\x1b[2m:\x1b[0m IPv4 address detected by QAD varies by destination\n'
    '\x1b[2m2026-11-27T20:04:15.571930Z\x1b[0m \x1b[31mERROR\x1b[0m \x1b[2miroh::socket\x1b[0m\x1b[2m:\x1b[0m '
    'Endpoint dropped without calling `Endpoint::close`. Aborting ungracefully.\n'
    '\n'
    'Remote Control 0.3.8 — 网络诊断报告 (1510 ms)\n'
    '[ERR] 发现 2 项阻断性问题，跨网连接可能失败\n'
    '  对称 NAT · IPv6 可直连\n'
    '\n'
    '[ERR]  自建中转连接失败：relay-a.example.com:7843\n'
    '       builder error\n'
    '       建议: 请核对服务器防火墙 7843/TCP 与 7842/UDP、容器运行状态，或重新复制最新中转码粘贴到「设置 → 自建中转」。\n'
    '[ERR]  自建中转连接失败：relay-b.example.com:7843\n'
    '       builder error\n'
    '       建议: 请核对服务器防火墙 7843/TCP 与 7842/UDP、容器运行状态，或重新复制最新中转码粘贴到「设置 → 自建中转」。\n'
    '[WARN] 对称型 NAT（IPv4 打洞受限）\n'
    '       访问不同服务器时外网端口会变化（示例：203.0.113.5:11948）\n'
    '       建议: IPv4 为对称 NAT，遇到同样严格的网络时无法靠 IPv4 打洞。好消息是本机 IPv6 可直连：只要对方也有 IPv6 即可绕过此限制；'
    '若对方无 IPv6，需借助自建中转。\n'
    '[WARN] Windows 当前网络类型为「公用网络」\n'
    '       公用网络模式下 Windows 会限制局域网发现和部分入站连接\n'
    '       建议: 如果是自家或信任的办公网络，建议点下方一键切为「专用网络」；如果在咖啡厅/酒店等公共 Wi-Fi，请保持公用不要切换。\n'
    '[OK]   代理环境正常（已自动忽略系统代理）\n'
    '       检测到 Windows 系统代理已开启，本软件默认直连不走系统代理，无需关闭\n'
    '[OK]   IPv6 可直连\n'
    '       公网 IPv6：[2001:db8::1]:57953\n'
    '[OK]   Windows 防火墙未开启（无拦截）\n'
    '[OK]   公网辅助节点 UDP 可达\n'
    '       UDP 160 ms\n'
    '\n'
    '--- 技术详情 ---\n'
    'egress_v4=192.168.1.10 adapter=WLAN\n'
    'physical=WLAN gw=Some(192.168.1.1) fe80=true global_v6=1\n'
    'system_proxy=127.0.0.1:10808 (ignored)\n'
    'iroh udp_v4=true udp_v6=true symmetric_v4=Some(true) global_v4=Some(203.0.113.5:11948) '
    'global_v6=Some([2001:db8::1]:57953) portal=None\n'
    'firewall=Disabled profile=Public ipv6_reg_disabled=false ipv6_detour=None\n'
    '\n'
)


# ---------------------------------------------------------------- real sample, noise

def test_real_zh_report_with_crlf_and_ansi_noise():
    rep = parse_report(REAL_ZH.replace('\n', '\r\n'))
    assert rep['level'] == 'err'
    assert rep['headline'] == '发现 2 项阻断性问题，跨网连接可能失败'
    assert rep['summary'] == '对称 NAT · IPv6 可直连'
    assert rep['elapsed_ms'] == 1510
    assert [it['id'] for it in rep['items']] == [
        'relay-own', 'relay-own', 'nat', 'lan', 'proxy', 'ipv6', 'firewall', 'relay-pub']
    assert [it['level'] for it in rep['items']] == ['err', 'err', 'warn', 'warn', 'ok', 'ok', 'ok', 'ok']
    relay = rep['items'][0]
    assert relay['title'] == '自建中转连接失败：relay-a.example.com:7843'
    assert relay['detail'] == 'builder error'
    assert relay['guidance'].startswith('请核对服务器防火墙')
    assert kinds(relay) == ['jump_relays']
    nat = rep['items'][2]
    assert nat['actions'][0] == {'kind': 'open_url', 'label_zh': '打开路由器后台', 'label_en': 'Open Router Admin',
                                 'admin': False, 'url': 'http://192.168.1.1'}
    assert kinds(nat) == ['open_url', 'jump_relays']
    lan = rep['items'][3]
    assert lan['actions'][0] == {'kind': 'set_private', 'label_zh': '一键切为专用网络',
                                 'label_en': 'Switch to Private Network', 'admin': True,
                                 'fix': ['set-private-network']}
    assert kinds(lan) == ['set_private', 'open_network_settings']
    assert all(it['actions'] == [] for it in rep['items'][4:])
    assert len(rep['raw_lines']) == 5 and rep['raw_lines'][0].startswith('egress_v4=')
    assert rep['text'].startswith('Remote Control 0.3.8 — 网络诊断报告 (1510 ms)\n')
    assert rep['text'].endswith('ipv6_detour=None\n')
    assert '\r' not in rep['text'] and '\x1b' not in rep['text'] and 'WARN iroh' not in rep['text']


def test_trace_lines_inside_report_are_dropped():
    text = render('en', 'ok', 'Network looks great — ready for direct P2P', 'Cone NAT',
                  [('ok', 'LAN environment OK', 'LAN discovery enabled; network profile is Private/Domain', '')],
                  RAW_EN)
    lines = text.split('\n')
    lines.insert(3, '2026-11-28T03:39:34.123Z  WARN iroh::socket: something')
    lines.insert(6, '2026-11-28T03:39:35Z ERROR iroh: other')
    rep = parse_report('\n'.join(lines))
    assert [it['id'] for it in rep['items']] == ['lan']
    assert rep['items'][0]['detail'] == 'LAN discovery enabled; network profile is Private/Domain'
    assert 'iroh::' not in rep['text'] and 'iroh: other' not in rep['text']
    assert rep['text'] == text.rstrip('\n') + '\n'


@pytest.mark.parametrize('text', ['', 'Checking network environment (3–5 s)…\n', 'error: no such command\n',
                                  '2026-11-28T03:39:34.123Z ERROR iroh: Remote Control 0.3.8 — Network '
                                  'Diagnostics (5 ms)'])
def test_no_header_returns_none(text):
    assert parse_report(text) is None


def test_header_only_and_empty_summary():
    rep = parse_report('Remote Control 0.3.8 — Network Diagnostics (7 ms)\n[OK] Network looks great — ready for '
                       'direct P2P\n\n[OK]   Windows Firewall is off\n')
    assert rep['level'] == 'ok' and rep['summary'] == '' and rep['raw_lines'] == []
    assert rep['items'][0]['id'] == 'firewall' and rep['items'][0]['detail'] == ''


# ---------------------------------------------------------------- zh items with actions

def test_zh_items_with_actions():
    raw = ['physical=以太网 2 gw=Some(10.0.0.1) fe80=false global_v6=0',
           'firewall=Blocked profile=Private ipv6_reg_disabled=true ipv6_detour=None']
    items = [
        ('err', '网络被上网认证页拦截（校园网 / 酒店 Wi-Fi）', '外网 HTTP 探测被重定向到了登录页',
         '请先在浏览器完成网络登录认证，再点击重新检测。'),
        ('err', '无法跨网连接（未启用公网辅助且无自建中转）', '当前设置下仅能连接同一局域网内的设备',
         '跨网使用请开启「公网辅助连接」（仅交换地址不传画面），或配置自建中转。'),
        ('err', 'Windows 防火墙正在阻止本程序入站', '存在针对当前 exe 的入站阻止规则（常见于首次弹窗误点取消）',
         '点击下方一键修复，自动清理阻止规则并添加放行规则。'),
        ('err', '公共辅助节点均不可达', '4 个海外公共辅助节点（n0）全部超时或连接失败',
         '当前网络访问海外辅助节点受阻。建议部署国内/近地自建中转（不依赖公共节点）。'),
        ('warn', '检测到代理 TUN 模式接管流量', '默认路由正经过虚拟网卡：Meta (Wintun Userspace Tunnel)；'
         '中转域名 relay.example.com 被解析为 Fake-IP 198.18.0.12', '本软件默认不走系统代理……'),
        ('warn', '本机网卡未开启 IPv6 协议', '系统注册表禁用了 IPv6，且网卡「以太网 2」未勾选 Internet 协议版本 6 (TCP/IPv6)',
         '很多家宽、校园网和手机热点本身都提供公网 IPv6……'),
        ('info', '局域网发现已关闭', '同局域网设备不会自动出现在临时设备列表中', '如需同局域网免连接码直连，点击下方一键开启。'),
    ]
    rep = parse_report(cli('zh', render('zh', 'err', '发现 4 项阻断性问题（其中 2 项可一键修复）', '', items, raw)))
    assert [it['id'] for it in rep['items']] == ['portal', 'nat', 'firewall', 'relay-pub', 'proxy', 'ipv6', 'lan']
    portal, nat, fw, pub, proxy, ipv6, lan = rep['items']
    assert portal['actions'] == [{'kind': 'open_url', 'label_zh': '打开认证页面', 'label_en': 'Open Login Page',
                                  'admin': False, 'url': 'http://captive.apple.com/hotspot-detect.html'}]
    assert nat['actions'] == [
        {'kind': 'enable_public', 'label_zh': '开启公网辅助连接', 'label_en': 'Enable Public Assist', 'admin': False},
        {'kind': 'jump_relays', 'label_zh': '去配置自建中转', 'label_en': 'Configure Private Relay', 'admin': False}]
    assert fw['actions'] == [{'kind': 'allow_firewall', 'label_zh': '一键放行防火墙', 'label_en': 'Allow in Firewall',
                              'admin': True, 'fix': ['allow-firewall']}]
    assert kinds(pub) == ['jump_relays']
    assert proxy['actions'] == [{'kind': 'copy', 'label_zh': '复制 Clash 直连规则', 'label_en': 'Copy Clash Direct Rule',
                                 'admin': False, 'text': 'PROCESS-NAME,remote-control.exe,DIRECT'}]
    assert ipv6['actions'] == [
        {'kind': 'enable_ipv6', 'label_zh': '一键开启 IPv6', 'label_en': 'Enable IPv6', 'admin': True,
         'fix': ['enable-ipv6', '--adapter', '以太网 2', '--fix-registry']},
        {'kind': 'open_adapters', 'label_zh': '打开网络连接', 'label_en': 'Open Network Adapters', 'admin': False}]
    assert lan['actions'] == [{'kind': 'enable_lan', 'label_zh': '开启局域网发现', 'label_en': 'Enable LAN Discovery',
                               'admin': False}]
    assert lan['guidance'] == '如需同局域网免连接码直连，点击下方一键开启。'


@pytest.mark.parametrize('detail,fix', [
    ('Windows 注册表 Tcpip6\\Parameters\\DisabledComponents 禁用了 IPv6', ['enable-ipv6', '--fix-registry']),
    ('网卡「WLAN」未启用 Internet 协议版本 6 (TCP/IPv6)（未分配 fe80:: 本地地址）', ['enable-ipv6', '--adapter', 'WLAN']),
    ('Windows registry Tcpip6\\Parameters\\DisabledComponents disables IPv6', ['enable-ipv6', '--fix-registry']),
    ('Windows registry disables IPv6 and adapter "Wi-Fi 2" has TCP/IPv6 unchecked',
     ['enable-ipv6', '--adapter', 'Wi-Fi 2', '--fix-registry']),
    ('Adapter "Ethernet" has no fe80:: link-local IPv6 — "Internet Protocol Version 6 (TCP/IPv6)" is unchecked',
     ['enable-ipv6', '--adapter', 'Ethernet']),
])
def test_ipv6_disabled_detail_variants(detail, fix):
    # Raw lines deliberately contradict the detail: the detail is authoritative.
    raw = ['physical=Other gw=None fe80=true global_v6=0',
           'firewall=Allowed profile=Private ipv6_reg_disabled=false ipv6_detour=None']
    lang = 'en' if detail.isascii() else 'zh'
    title = 'IPv6 protocol is disabled on this PC' if lang == 'en' else '本机网卡未开启 IPv6 协议'
    rep = parse_report(render(lang, 'warn', 'x', '', [('warn', title, detail, 'g')], raw))
    assert rep['items'][0]['actions'][0]['fix'] == fix
    assert kinds(rep['items'][0]) == ['enable_ipv6', 'open_adapters']


def test_ipv6_disabled_falls_back_to_raw_lines():
    raw = ['physical=Ethernet gw=Some(192.168.1.1) fe80=false global_v6=0',
           'firewall=Allowed profile=Private ipv6_reg_disabled=true ipv6_detour=None']
    rep = parse_report(render('en', 'warn', 'x', '', [('warn', 'IPv6 protocol is disabled on this PC',
                                                       'some future wording', 'g')], raw))
    assert rep['items'][0]['actions'][0]['fix'] == ['enable-ipv6', '--adapter', 'Ethernet', '--fix-registry']
    # Nothing recoverable: the no-op EnableIpv6 is omitted, OpenNetworkAdapters stays.
    rep = parse_report(render('en', 'warn', 'x', '', [('warn', 'IPv6 protocol is disabled on this PC', '', 'g')], []))
    assert kinds(rep['items'][0]) == ['open_adapters']


# ---------------------------------------------------------------- en items with actions

def test_en_items_with_actions_and_router_url():
    items = [
        ('err', 'Outbound UDP is blocked — P2P hole-punching unavailable', 'HTTPS reachable, but all UDP probes '
         'timed out', 'Your network firewall blocks all UDP, so P2P cannot work here. Deploy a private relay '
         '(automatically uses TCP 7843).'),
        ('err', 'Cannot reach any remote probe server', 'Both TCP and UDP probes failed for all configured relays',
         'Check internet access, proxy rules, or whether your private relay is online.'),
        ('warn', 'Symmetric NAT (IPv4 P2P limited)', 'External port changes per destination (sample: '
         '203.0.113.5:51234)', 'Controlled by your router/ISP NAT — local tweaks cannot change it.'),
        ('warn', 'Public IPv6 present, but IPv6 UDP failed', 'Local global IPv6: 2001:db8::5 — no UDP reply '
         'received over IPv6', 'Common causes: ...'),
        ('warn', 'No Windows Firewall allow rule for this executable', 'Without an allow rule, Windows Firewall may '
         'silently drop inbound P2P and LAN discovery', 'Click below to add a Windows Firewall inbound allow rule '
         'for this executable.'),
        ('warn', 'Windows network profile is set to Public', 'Public profile restricts LAN discovery and some '
         'inbound connections', 'Switch to Private on trusted home/office networks; keep Public on cafe/hotel '
         'Wi-Fi.'),
        ('info', 'IPv4 UDP works (NAT type skipped)', 'Mapped external address: 203.0.113.5:51234',
         'Detecting Cone vs Symmetric NAT requires comparing at least 2 distinct servers.'),
        ('info', 'No public IPv6 assigned by router/ISP', 'IPv6 is enabled on this PC, but the router/ISP did not '
         'assign a public IPv6 address', 'Your PC is fine.'),
    ]
    rep = parse_report(cli('en', render('en', 'err', 'Found 2 blocking issue(s) — cross-network connection may fail',
                                        'Symmetric NAT · Public assist 80 ms', items, RAW_EN)))
    assert rep['summary'] == 'Symmetric NAT · Public assist 80 ms'
    got = [(it['id'], kinds(it)) for it in rep['items']]
    assert got == [
        ('nat', ['jump_relays']),
        ('nat', ['jump_relays']),
        ('nat', ['open_url', 'jump_relays']),
        ('ipv6', ['allow_firewall', 'open_adapters', 'open_url']),
        ('firewall', ['allow_firewall']),
        ('lan', ['set_private', 'open_network_settings']),
        ('nat', ['enable_public']),
        ('ipv6', ['open_url']),
    ]
    assert rep['items'][3]['actions'][2]['url'] == 'http://192.168.1.1'
    assert rep['items'][6]['guidance'].startswith('Detecting Cone')
    assert len(rep['raw_lines']) == 4


def test_working_own_relay_changes_actions():
    items = [
        ('warn', 'Outbound UDP is blocked — P2P hole-punching unavailable', 'd', 'g'),
        ('warn', 'Symmetric NAT (IPv4 P2P limited)', '', 'g'),
        ('warn', 'Private relay TCP OK, but 7842/UDP failed: relay.example.com:7843',
         'HTTPS 40 ms, UDP(7842) timed out', 'g'),
        ('ok', 'Private relay reachable (LAN): home.example.com:7843', 'TCP(HTTPS) 3 ms', ''),
        ('info', 'Public assist relays unreachable', 'All 4 public n0 assist relays timed out or failed',
         'Your private relay works fine — you can safely turn off Public Relay Assist.'),
    ]
    raw = ['physical=Ethernet gw=Some(8.8.4.1) fe80=true global_v6=0',          # public gateway: no router URL
           'firewall=Allowed profile=Private ipv6_reg_disabled=false ipv6_detour=None']
    rep = parse_report(render('en', 'warn', 'x', '', items, raw))
    assert [it['id'] for it in rep['items']] == ['nat', 'nat', 'relay-own', 'relay-own', 'relay-pub']
    assert all(it['actions'] == [] for it in rep['items'])


def test_router_url_needs_gateway_and_firewall_from_item():
    items = [
        ('err', 'Windows Firewall is blocking this app', 'An inbound Block rule exists for this executable', 'g'),
        ('warn', 'Public IPv6 present, but IPv6 UDP failed', 'd', 'g'),
        ('info', 'No public IPv6 assigned by router/ISP', 'd', 'g'),
    ]
    rep = parse_report(render('en', 'err', 'x', '', items, ['physical=Ethernet gw=None fe80=true global_v6=0']))
    assert kinds(rep['items'][1]) == ['allow_firewall', 'open_adapters']
    assert rep['items'][2]['actions'] == []
    # CGNAT gateway counts as private (is_private_v4).
    rep = parse_report(render('en', 'err', 'x', '', items[2:], ['physical=E gw=Some(100.64.0.1) fe80=true global_v6=0']))
    assert rep['items'][0]['actions'][0]['url'] == 'http://100.64.0.1'


def test_all_known_titles_without_actions():
    items = [
        ('ok', 'No TUN proxy interference (virtual LAN: Tailscale / EasyTier)', 'Devices on the same virtual LAN can '
         'connect directly; system proxy is automatically ignored', ''),
        ('ok', 'No proxy or TUN interference', '', ''),
        ('ok', 'Public IPv4 detected (best P2P condition)', 'Public address: 203.0.113.5:1', ''),
        ('ok', 'Cone NAT (eligible for P2P hole-punching)', 'Mapped external address: 203.0.113.5:1', ''),
        ('warn', 'Only 1 server replied over UDP — NAT type undetermined', '', 'g'),
        ('warn', 'IPv6 routed through a side router — IPv6 direct disabled', 'Outbound IPv6 leaves from non-public '
         'address fd00::2', 'g'),
        ('ok', 'IPv6 direct connectivity ready', 'Public IPv6: [2001:db8::1]:1', ''),
        ('info', 'Public IPv6 assigned (not probed externally)', '2001:db8::1', ''),
        ('ok', 'Windows Firewall allows this app', '', ''),
        ('ok', 'Private relay reachable: relay.example.com:7843', 'TCP(HTTPS) 20 ms · UDP(7842) 21 ms', ''),
        ('ok', 'Private relay reachable (IPv6 TCP): v6.example.com', 'HTTPS 30 ms · IPv6 UDP skipped due to '
         'side-router IPv6 detour', ''),
        ('ok', 'Public assist relay reachable', 'Fastest: aps1-1.relay.n0.iroh.link (65 ms · UDP 70 ms)', ''),
        ('ok', 'Public assist relay reachable over UDP', 'UDP 70 ms', ''),
        ('ok', 'LAN environment OK', 'LAN discovery enabled; network profile is Private/Domain', ''),
    ]
    rep = parse_report(render('en', 'warn', 'x', '', items, RAW_EN))
    assert [it['id'] for it in rep['items']] == [
        'proxy', 'proxy', 'nat', 'nat', 'nat', 'ipv6', 'ipv6', 'ipv6', 'firewall', 'relay-own', 'relay-own',
        'relay-pub', 'relay-pub', 'lan']
    assert all(it['actions'] == [] for it in rep['items'])


# ---------------------------------------------------------------- unknown items, multi-line values

def test_unknown_title_is_kept():
    items = [('warn', 'Some new upstream check', 'with detail', 'and advice'),
             ('ok', 'LAN environment OK', '', '')]
    rep = parse_report(render('en', 'warn', 'x', '', items, RAW_EN))
    assert rep['items'][0] == {'id': 'unknown', 'level': 'warn', 'title': 'Some new upstream check',
                               'detail': 'with detail', 'guidance': 'and advice', 'actions': []}
    assert rep['items'][1]['id'] == 'lan'


def test_multiline_detail_and_guidance():
    items = [('err', '自建中转连接失败：relay.example.com', 'error sending request\ncaused by: tls\n\nmore', '第一行\n第二行'),
             ('ok', '局域网环境正常', '', '')]
    rep = parse_report(render('zh', 'err', 'x', '', items, ['firewall=Allowed profile=Private '
                                                            'ipv6_reg_disabled=false ipv6_detour=None']))
    relay = rep['items'][0]
    assert relay['detail'] == 'error sending request\ncaused by: tls\n\nmore'
    assert relay['guidance'] == '第一行\n第二行'
    assert kinds(relay) == ['jump_relays']
    assert rep['items'][1]['id'] == 'lan' and rep['items'][1]['detail'] == ''
    assert rep['raw_lines'] == ['firewall=Allowed profile=Private ipv6_reg_disabled=false ipv6_detour=None']
