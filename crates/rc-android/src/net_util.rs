//! iroh endpoint configuration and path selection matching the Windows host.

use std::{
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use anyhow::{Result, anyhow};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayConfig, RelayMap, RelayMode, RelayUrl, SecretKey,
    TransportAddr,
    endpoint::{
        Connection, IdleTimeout, QuicTransportConfig, presets,
    },
};
use rc_proto::proto::{ALPN, MEET_ALPN};

pub const PUBLIC_RELAYS: [&str; 4] = [
    "https://use1-1.relay.n0.iroh.link./",
    "https://usw1-1.relay.n0.iroh.link./",
    "https://euc1-1.relay.n0.iroh.link./",
    "https://aps1-1.relay.n0.iroh.link./",
];

pub const SEND_BUFFER: usize = 4 * 1024 * 1024;
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(10);
const KEEP_ALIVE: Duration = Duration::from_secs(1);
/// The lobby endpoint pings far less: a lobby link pinging every second kept
/// the radio awake all day. iroh still pings every path each 5 s on its own,
/// which keeps NAT bindings and relay paths alive. A computer that vanishes
/// drops off the list after `MEET_IDLE_TIMEOUT`. Sessions use their own
/// endpoint with `transport_config()`.
pub const MEET_IDLE_TIMEOUT: Duration = Duration::from_secs(30);
const MEET_KEEP_ALIVE: Duration = Duration::from_secs(12);

pub fn public_relays() -> Vec<RelayUrl> {
    PUBLIC_RELAYS
        .iter()
        .map(|u| u.parse().expect("valid public relay URL"))
        .collect()
}

pub fn public_index(url: &RelayUrl) -> Option<u8> {
    let host = url.host_str()?.trim_end_matches('.');
    PUBLIC_RELAYS
        .iter()
        .position(|p| p.contains(&format!("//{host}.")))
        .map(|i| i as u8)
}

pub fn public_relay(n: u8) -> Option<RelayUrl> {
    PUBLIC_RELAYS
        .get(n as usize)
        .map(|u| u.parse().expect("valid public relay URL"))
}

/// Desktop sessions (and only they: an idle lobby link would keep the radio
/// awake) also get fast direct-path failover, so a dead direct path hands over
/// to the relay in about 2 s (see `vendor/iroh/PATCHES.md`).
pub fn transport_config() -> QuicTransportConfig {
    transport(IDLE_TIMEOUT, KEEP_ALIVE)
}

/// For the lobby endpoint, see [`MEET_IDLE_TIMEOUT`].
pub fn meet_transport_config() -> QuicTransportConfig {
    transport(MEET_IDLE_TIMEOUT, MEET_KEEP_ALIVE)
}

fn transport(idle: Duration, keep_alive: Duration) -> QuicTransportConfig {
    iroh::endpoint::set_fast_failover_alpns([ALPN.to_vec()]);
    QuicTransportConfig::builder()
        .initial_rtt(Duration::from_millis(150))
        .congestion_controller_factory(rc_proto::cc::factory())
        .datagram_send_buffer_size(SEND_BUFFER)
        .max_idle_timeout(Some(
            IdleTimeout::try_from(idle).expect("idle timeout fits"),
        ))
        .keep_alive_interval(keep_alive)
        .build()
}

/// Wait briefly for a relay connection when dialing without any direct IP addresses,
/// so QUIC's initial RTT timer does not absorb the relay TLS/auth setup latency.
pub async fn wait_relay_if_needed(ep: &Endpoint, has_direct: bool, has_relay: bool) {
    if !has_direct && has_relay {
        let _ = tokio::time::timeout(Duration::from_millis(1200), ep.online()).await;
    }
}

/// Fast-drop, single-spike-resistant RTT filter (ms) for UI and session stats.
#[derive(Clone, Debug, Default)]
pub struct FastRtt {
    value: Option<f64>,
    prev_high: Option<f64>,
}

impl FastRtt {
    pub fn push(&mut self, sample_ms: f64) -> f64 {
        if !sample_ms.is_finite() || sample_ms <= 0.0 {
            return self.value.unwrap_or(0.0);
        }
        let next = match self.value {
            None => {
                self.prev_high = None;
                sample_ms
            }
            Some(cur) if sample_ms <= cur => {
                self.prev_high = None;
                // Snap/drop quickly toward lower real latency: 2 samples cover >90% of a spike.
                let w = if sample_ms < cur * 0.5 { 0.8 } else { 0.65 };
                w * sample_ms + (1.0 - w) * cur
            }
            Some(cur) => {
                // Ignore isolated single-packet spikes; only climb if elevated across consecutive samples.
                match self.prev_high {
                    None => {
                        self.prev_high = Some(sample_ms);
                        cur
                    }
                    Some(prev) => {
                        let sustained = sample_ms.min(prev);
                        self.prev_high = Some(sample_ms);
                        0.25 * sustained + 0.75 * cur
                    }
                }
            }
        };
        self.value = Some(next);
        next
    }

    pub fn get_i32(&self) -> Option<i32> {
        self.value.map(|v| v.round() as i32)
    }

    pub fn reset(&mut self) {
        self.value = None;
        self.prev_high = None;
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PathKind {
    None,
    Direct,
    Relay,
    Public,
}

impl PathKind {
    pub fn as_str(self) -> &'static str {
        match self {
            PathKind::None => "none",
            PathKind::Direct => "direct",
            PathKind::Relay => "relay",
            PathKind::Public => "public",
        }
    }
}

/// The path selector shared with the Windows host (`rc_proto::select`).
fn selector() -> Arc<rc_proto::select::Prefer> {
    Arc::new(rc_proto::select::Prefer::new(|u| public_index(u).is_some()))
}

pub fn has_self_hosted_relay(own: &[RelayUrl], extra: &[RelayUrl]) -> bool {
    !own.is_empty() || extra.iter().any(|u| public_index(u).is_none())
}

/// The self-hosted relays to use with "只走中转": only the primary relay when
/// one is set and listed (testing that relay, no rollover), else all of them.
pub fn self_hosted_relays(own: &[RelayUrl], extra: &[RelayUrl]) -> Vec<RelayUrl> {
    let mut out = Vec::new();
    for u in own.iter().chain(extra.iter()) {
        if public_index(u).is_none() && !out.contains(u) {
            out.push(u.clone());
        }
    }
    let primary = rc_proto::select::primary();
    let only: Vec<RelayUrl> = out.iter().filter(|u| primary.iter().any(|p| same_relay(p, u))).cloned().collect();
    if only.is_empty() { out } else { only }
}

pub fn build_relay_map(own: &[RelayUrl], extra: &[RelayUrl], keep_own: bool) -> RelayMap {
    rc_relay::tls::learn_all(own.iter().chain(extra));
    let mut configs: Vec<RelayConfig> = Vec::new();
    if !own.is_empty() {
        configs.extend(own.iter().cloned().map(|u| {
            let c = RelayConfig::from(u);
            if keep_own { c.keep_connected() } else { c }
        }));
    } else {
        configs.extend(public_relays().into_iter().map(RelayConfig::from));
    }
    for u in extra {
        if public_index(u).is_none() && !own.iter().any(|o| same_relay(o, u)) {
            configs.push(RelayConfig::from(u.clone()));
        }
    }
    if configs.is_empty() {
        RelayMap::empty()
    } else {
        RelayMap::from_iter(configs)
    }
}

/// Whether `round` (0-based) should also include the public relays as fallback,
/// matching Windows `node::public_round`.
pub fn public_round(home: &[RelayUrl], own: &[RelayUrl], round: u32) -> bool {
    if home.is_empty() && own.is_empty() {
        return true;
    }
    let has_self_hosted = !own.is_empty() || home.iter().any(|u| public_index(u).is_none());
    if has_self_hosted {
        round % 4 == 3
    } else {
        round % 2 == 1
    }
}

pub fn build_session_relay_map(
    own: &[RelayUrl],
    extra: &[RelayUrl],
    relay_only: bool,
    token: &str,
) -> RelayMap {
    rc_relay::tls::learn_all(own.iter().chain(extra));
    let cfg = |u: &RelayUrl| RelayConfig::from(u.clone()).with_auth_token(token.to_string());
    let mut configs: Vec<RelayConfig> = Vec::new();
    if relay_only {
        for u in self_hosted_relays(own, extra) {
            configs.push(cfg(&u));
        }
    }
    if configs.is_empty() {
        if !own.is_empty() {
            configs.extend(own.iter().map(cfg));
        } else {
            configs.extend(public_relays().into_iter().map(RelayConfig::from));
        }
        for u in extra {
            if public_index(u).is_none() && !own.contains(u) {
                configs.push(cfg(u));
            }
        }
    }
    if configs.is_empty() {
        RelayMap::empty()
    } else {
        RelayMap::from_iter(configs)
    }
}

/// Whether `ip` is a global unicast IPv6 address (2000::/3). ULA (`fc00::/7`),
/// link-local and the like are not.
pub fn is_public_v6(ip: &Ipv6Addr) -> bool {
    (ip.segments()[0] & 0xe000) == 0x2000
}

/// The address IPv6 traffic to the internet would leave from, when that is not
/// a public one (VPN/TUN apps, a side router or proxy handing out ULA). A
/// computer dialing such an address never completes the handshake, so this
/// phone then takes no part in IPv6 for direct paths. Two destinations (Google
/// and AliDNS), so a split-tunnel proxy that only routes one of them through
/// its TUN does not turn off native IPv6. Same check as the Windows app
/// (`net::ipv6_detour`); re-checked on every network change.
pub fn ipv6_detour() -> Option<Ipv6Addr> {
    let mut detour = None;
    for target in ["[2001:4860:4860::8888]:53", "[2400:3200::1]:53"] {
        let s = std::net::UdpSocket::bind("[::]:0").ok()?;
        if s.connect(target).is_err() {
            continue;
        }
        match s.local_addr() {
            Ok(SocketAddr::V6(a)) if is_public_v6(a.ip()) => return None,
            Ok(SocketAddr::V6(a)) => {
                detour.get_or_insert(*a.ip());
            }
            _ => {}
        }
    }
    detour
}

/// The address this phone's traffic toward `probe` leaves from (no packet is sent).
fn source_toward(probe: &str, bind: &str) -> Option<IpAddr> {
    let s = std::net::UdpSocket::bind(bind).ok()?;
    s.connect(probe).ok()?;
    Some(s.local_addr().ok()?.ip())
}

fn is_private_v4(ip: &Ipv4Addr) -> bool {
    let o = ip.octets();
    ip.is_private() || ip.is_link_local() || (o[0] == 100 && (o[1] & 0xc0) == 64)
}

/// The current network's IPv4 subnets (address, prefix length 16..=30) as
/// Android reports them, set on every network change.
static LOCAL_V4_SUBNETS: std::sync::Mutex<Vec<(Ipv4Addr, u8)>> = std::sync::Mutex::new(Vec::new());

pub fn set_local_v4_subnets(subnets: Vec<(Ipv4Addr, u8)>) {
    *LOCAL_V4_SUBNETS.lock().unwrap() = subnets;
}

/// Whether a private address can be on this phone's current network: inside
/// one of its IPv4 `subnets` (a /22 office or /16 campus network too), else in
/// the same IPv4 /24 or IPv6 ULA /48 as the phone's own source address. On
/// mobile data (carrier-grade NAT 10.x, public IPv6) a computer's home LAN
/// address never answers, and dialing it only burns radio time and battery.
fn same_net(
    a: &IpAddr,
    here_v4: Option<IpAddr>,
    here_v6: Option<IpAddr>,
    subnets: &[(Ipv4Addr, u8)],
) -> bool {
    match (a, here_v4, here_v6) {
        (IpAddr::V4(a), _, _) if !subnets.is_empty() => subnets.iter().any(|&(sub, prefix)| {
            let mask = u32::MAX << (32 - prefix);
            (u32::from(*a) & mask) == (u32::from(sub) & mask)
        }),
        (IpAddr::V4(a), Some(IpAddr::V4(h)), _) => {
            is_private_v4(&h) && a.octets()[..3] == h.octets()[..3]
        }
        (IpAddr::V6(a), _, Some(IpAddr::V6(h))) => {
            (h.segments()[0] & 0xfe00) == 0xfc00 && a.segments()[..3] == h.segments()[..3]
        }
        _ => false,
    }
}

/// Drops private and link-local candidates that can't be on the network this
/// phone is on right now. Public addresses are kept.
pub fn usable_here(addrs: Vec<SocketAddr>) -> Vec<SocketAddr> {
    let private = |a: &SocketAddr| match a.ip() {
        IpAddr::V4(ip) => is_private_v4(&ip),
        IpAddr::V6(ip) => !is_public_v6(&ip),
    };
    if !addrs.iter().any(private) {
        return addrs;
    }
    let v4 = source_toward("1.1.1.1:53", "0.0.0.0:0");
    let v6 = source_toward("[2001:4860:4860::8888]:53", "[::]:0");
    let subnets = LOCAL_V4_SUBNETS.lock().unwrap().clone();
    addrs
        .into_iter()
        .filter(|a| !private(a) || same_net(&a.ip(), v4, v6, &subnets))
        .collect()
}

/// IPv4 only for direct paths when IPv6 takes a detour.
fn without_v6(b: iroh::endpoint::Builder) -> iroh::endpoint::Builder {
    b.clear_ip_transports()
        .bind_addr("0.0.0.0:0")
        .expect("valid bind address")
}

const REDIAL_FIRST: Duration = Duration::from_secs(4);
const REDIAL_CAP: Duration = Duration::from_secs(120);

/// Wait before redialing a peer after `fails` failed attempts in a row:
/// 4, 8, 16, 32, 64, then 120 s.
pub fn redial_backoff(fails: u32) -> Duration {
    let n = fails.saturating_sub(1).min(16);
    REDIAL_FIRST.saturating_mul(1 << n).min(REDIAL_CAP)
}

/// Lobby endpoint. `detoured` from [`ipv6_detour`]: no IPv6 for direct paths.
/// Own relays stay connected (`keep_connected`), and peers' relays are never
/// placed in the lobby `RelayMap` (matching Windows `node::relays_of`).
pub async fn create_endpoint(
    secret: SecretKey,
    own_relays: &[RelayUrl],
    detoured: bool,
) -> Result<Endpoint> {
    let map = build_relay_map(own_relays, &[], true);
    let mut builder = Endpoint::builder(presets::Minimal)
        .secret_key(secret)
        .alpns(vec![ALPN.to_vec(), MEET_ALPN.to_vec()])
        .transport_config(meet_transport_config())
        .ca_tls_config(rc_relay::tls::ca())
        .path_selector(selector())
        .relay_mode(RelayMode::Custom(map));
    if detoured {
        builder = without_v6(builder);
    }
    builder
        .bind()
        .await
        .map_err(|e| anyhow!("endpoint bind: {e:#}"))
}

pub async fn create_session_endpoint(
    secret: SecretKey,
    own_relays: &[RelayUrl],
    extra_relays: &[RelayUrl],
    relay_only: bool,
    token: &str,
) -> Result<Endpoint> {
    let map = build_session_relay_map(own_relays, extra_relays, relay_only, token);
    let mut builder = Endpoint::builder(presets::Minimal)
        .secret_key(secret)
        .alpns(vec![ALPN.to_vec()])
        .transport_config(transport_config())
        .ca_tls_config(rc_relay::tls::ca())
        .path_selector(selector())
        .relay_mode(RelayMode::Custom(map));
    if relay_only {
        builder = builder.clear_ip_transports();
    } else if ipv6_detour().is_some() {
        builder = without_v6(builder);
    }
    builder
        .bind()
        .await
        .map_err(|e| anyhow!("session endpoint bind: {e:#}"))
}

pub fn endpoint_addr(
    id: EndpointId,
    addrs: &[SocketAddr],
    relays: &[RelayUrl],
) -> EndpointAddr {
    rc_relay::tls::learn_all(relays);
    let mut ea = EndpointAddr::new(id);
    for &a in addrs {
        ea = ea.with_ip_addr(a);
    }
    for r in relays {
        ea = ea.with_relay_url(r.clone());
    }
    ea
}

pub fn selected_path(conn: &Connection) -> (PathKind, f64) {
    for p in conn.paths().iter() {
        if p.is_selected() {
            let rtt = p.rtt().as_secs_f64() * 1000.0;
            let kind = match p.remote_addr() {
                TransportAddr::Relay(u) if public_index(u).is_some() => PathKind::Public,
                TransportAddr::Relay(_) => PathKind::Relay,
                TransportAddr::Ip(_) => PathKind::Direct,
                _ => PathKind::Direct,
            };
            return (kind, rtt);
        }
    }
    (PathKind::None, 0.0)
}

/// Whether the connection has any direct (IP) path open at all (matching Windows `net::has_direct_path`).
pub fn has_direct_path(conn: &Connection) -> bool {
    conn.paths()
        .iter()
        .any(|p| matches!(p.remote_addr(), TransportAddr::Ip(_)))
}

/// The selected direct IP address, if the connection currently runs direct (matching Windows `net::direct_addr`).
pub fn direct_addr(conn: &Connection) -> Option<SocketAddr> {
    for p in conn.paths().iter() {
        if p.is_selected()
            && let TransportAddr::Ip(sa) = p.remote_addr()
        {
            return Some(*sa);
        }
    }
    None
}

/// Same relay server, whatever the URL spelling (trailing dot, default port).
pub fn same_relay(a: &RelayUrl, b: &RelayUrl) -> bool {
    let host = |u: &RelayUrl| u.host_str().map(|h| h.trim_end_matches('.').to_ascii_lowercase());
    host(a) == host(b) && a.port_or_known_default() == b.port_or_known_default()
}

/// Whether the connection has a path open through one of `relay`'s addresses.
pub fn through_relay(conn: &Connection, relay: &[RelayUrl]) -> bool {
    conn.paths().iter().any(|p| {
        matches!(p.remote_addr(), TransportAddr::Relay(u) if relay.iter().any(|r| same_relay(r, u)))
    })
}

pub fn url_list(urls: &[RelayUrl]) -> String {
    urls.iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join(",")
}

pub fn parse_relay_urls(s: &str) -> Vec<RelayUrl> {
    s.split([',', ' '])
        .map(str::trim)
        .filter(|x| !x.is_empty())
        .filter_map(|x| x.parse::<RelayUrl>().ok())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{FastRtt, is_public_v6, redial_backoff, same_net, same_relay};
    use std::{net::Ipv6Addr, time::Duration};

    #[test]
    fn lan_addresses_only_on_the_same_network() {
        let ip = |s: &str| s.parse::<std::net::IpAddr>().unwrap();
        // Home Wi-Fi: the computer's address on the same /24 is kept.
        let wifi = Some(ip("192.168.1.74"));
        assert!(same_net(&ip("192.168.1.87"), wifi, None, &[]));
        assert!(!same_net(&ip("192.168.100.4"), wifi, None, &[]));
        // Mobile data behind carrier NAT: home LAN addresses go.
        let cell = Some(ip("10.79.151.205"));
        assert!(!same_net(&ip("192.168.1.87"), cell, None, &[]));
        assert!(!same_net(&ip("192.168.1.87"), None, None, &[]));
        // ULA only next to a ULA source on the same /48; link-local never.
        let ula = Some(ip("fd3c:1:2:3::5"));
        assert!(same_net(&ip("fd3c:1:2:9::7"), None, ula, &[]));
        assert!(!same_net(&ip("fd3c:1:2:9::7"), None, Some(ip("2409:895a::1")), &[]));
        assert!(!same_net(&ip("fe80::1"), None, ula, &[]));
        // The network's own prefix when Android reports it: a /22 office.
        let office: [(std::net::Ipv4Addr, u8); 1] = [("10.10.1.9".parse().unwrap(), 22)];
        assert!(same_net(&ip("10.10.2.5"), wifi, None, &office));
        assert!(!same_net(&ip("10.10.5.9"), wifi, None, &office));
    }

    #[test]
    fn same_relay_ignores_spelling() {
        let u = |s: &str| s.parse::<iroh::RelayUrl>().unwrap();
        assert!(same_relay(&u("https://relay.example.com/"), &u("https://relay.example.com./")));
        assert!(same_relay(&u("https://relay.example.com:443/"), &u("https://relay.example.com/")));
        assert!(!same_relay(&u("https://relay.example.com:8443/"), &u("https://relay.example.com/")));
        assert!(!same_relay(&u("https://a.example.com/"), &u("https://b.example.com/")));
    }

    #[test]
    fn redial_backoff_doubles_up_to_cap() {
        let secs: Vec<u64> = (0..=9).map(|n| redial_backoff(n).as_secs()).collect();
        assert_eq!(secs, [4, 4, 8, 16, 32, 64, 120, 120, 120, 120]);
        assert_eq!(redial_backoff(u32::MAX), Duration::from_secs(120));
    }

    #[test]
    fn public_v6_is_global_unicast_only() {
        let v6 = |s: &str| s.parse::<Ipv6Addr>().unwrap();
        assert!(is_public_v6(&v6("2001:4860:4860::8888")));
        assert!(is_public_v6(&v6("240e:3b4:1234::1")));
        assert!(is_public_v6(&v6("3fff::1")));
        assert!(!is_public_v6(&v6("fd00::1")), "ULA from a VPN/TUN or side router");
        assert!(!is_public_v6(&v6("fc00::1")));
        assert!(!is_public_v6(&v6("fe80::1")));
        assert!(!is_public_v6(&v6("::1")));
        assert!(!is_public_v6(&v6("::")));
        assert!(!is_public_v6(&v6("64:ff9b::1")));
    }

    #[test]
    fn fast_rtt_drops_quickly_and_rejects_single_spike() {
        let mut r = FastRtt::default();
        // Handshake spike at 2000 ms, then real 160 ms samples:
        assert!((r.push(2000.0) - 2000.0).abs() < 1e-6);
        let after_one = r.push(160.0);
        assert!(after_one < 550.0, "expected fast drop after 1st sample, got {after_one}");
        let after_two = r.push(160.0);
        assert!(after_two < 250.0, "expected <250ms after 2nd sample, got {after_two}");

        // Settle near 160 ms
        let steady = r.push(160.0);
        assert!(steady < 190.0);

        // Single cellular glitch to 1800 ms must NOT jump the displayed RTT.
        let on_glitch = r.push(1800.0);
        assert!((on_glitch - steady).abs() < 1e-6, "single spike altered rtt: {on_glitch}");

        // Next sample back at 160 ms keeps it smooth.
        let recovered = r.push(160.0);
        assert!(recovered <= steady);
    }
}
