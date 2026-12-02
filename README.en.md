<div align="center">
  <img src="apps/remote-control/assets/icon.svg" width="84" alt="Remote Control" />
  <h1>Remote Control</h1>
  <p><a href="README.md">简体中文</a> · <strong>English</strong></p>
  <p>
    <a href="https://github.com/Peteroooooooo/remote-control/releases/latest"><img src="https://img.shields.io/github/v/release/Peteroooooooo/remote-control?style=flat-square&color=3b82f6&label=Release" alt="Latest Release" /></a>
    <img src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Android%2010%2B-475569?style=flat-square" alt="Platform" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-64748b?style=flat-square" alt="License" /></a>
  </p>
  <p><strong>Single-exe, P2P-first Windows remote desktop, terminal &amp; AI Agent cross-device control tool</strong></p>
  <p>
    Built with Rust &amp; iroh. No accounts, no ads, native frosted-glass UI;<br />
    144 fps / 4:4:4 / virtual displays, Android Hub with offline QR pairing, and <strong>Claude Code / Codex</strong> cross-device command &amp; file control.
  </p>
  <p>
    <a href="https://github.com/Peteroooooooo/remote-control/releases/latest"><strong>Download Latest (GitHub)</strong></a> ·
    <a href="https://cnb.cool/peteroooooooo/remote-control/-/releases"><strong>CNB Mirror</strong></a>
  </p>
  <p>
    <a href="https://peteroooooooo.github.io/remote-control/?lang=en"><strong>✨ Try Online Demo (Interactive Desktop &amp; Android Preview) →</strong></a>
  </p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/lobby-devices-en-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/lobby-devices-en-light.png" />
    <img src="docs/images/lobby-devices-en.png" width="800" alt="Remote Control Lobby" />
  </picture>
</div>

> [!IMPORTANT]
> **Updating & Compatibility**: Major releases are **not guaranteed to stay backward-compatible**. When upgrading across major versions, please **update all Windows PCs, Android devices, and self-hosted `rc-relay` servers together** — mixing old and new versions may cause connection failures or mid-session disconnects.

---

## Key Highlights

- **Native AI Agent & CLI**: One-click Skill install lets Claude Code / Codex call `devices`, `shell`, `exec`, and `cp` across your Windows PCs, reusing lobby connections and permissions.
- **High-FPS Desktop + Virtual Displays**: GPU hardware codec, up to 144 fps, 4:4:4 crisp text, FEC packet-loss recovery, and lossless 24-bit PCM audio; built-in SudoVDA virtual displays, cross-display window pulling, full clipboard sync (files/folders included), and lock-screen / UAC control.
- **Android PC Hub (~7.2 MB)**: Liquid Glass hub + macOS-style Dock + display switcher; Trackpad & Direct-Touch modes, two-finger scroll, offline QR scanner (`zxing-cpp`), and 3-minute background keep-alive. See [Android Guide](docs/guides/android.en.md).
- **Native Glass UI, Zero Bloat**: Native Windows 11 Acrylic / Mica Light & Dark themes + split QR share card; ~23 MB single portable `.exe`, zero accounts, zero ads, no update nags.
- **Direct P2P First + Single-Container Multi-Relay**: Direct hole-punching by default (public nodes never relay video); self-host one Docker container (`7842/UDP` fast path with automatic `7843/TCP` fallback and fast multi-relay failover).
- **End-to-End Encrypted + Built-in Doctor**: QUIC TLS with local Ed25519 keys everywhere; built-in **Network Diagnostics** (`remote-control doctor`) inspects IPv6, NAT, firewall, and relays in one click.

---

## Comparison

| | Remote Control | RustDesk | Sunshine + Moonlight | UU Remote | ToDesk / Sunlogin |
| --- | --- | --- | --- | --- | --- |
| **AI Agent / CLI** | **Native `devices`/`shell`/`exec`/`cp` + Skill** | None | None | None | None |
| **Video & Audio** | **Free 144 fps · 4:4:4 · 24-bit lossless** | Free 60 fps | **Free 120+ fps · HDR** | **Free 4K 144 fps** | Free tier caps quality / FPS |
| **Virtual & Multi-Display** | **Built-in SudoVDA + window pulling** | No built-in virtual display | Requires external driver | Built-in virtual & multi-display | Paid tier only |
| **Mobile UX** | **PC Hub + Dock + dual modes + offline QR** | Standard full-screen | Standard full-screen | Full-screen + game overlay | Standard full-screen |
| **Gamepad Support** | No | No | **Native multi-gamepad** | **Native gamepad / virtual pad** | Paid tier only |
| **Account & Limits** | **No account · FOSS · no ads** | No account · FOSS | No account · FOSS | Phone login · closed-source | Account required · free limits |
| **Connection & Relay** | **P2P first · single-container `rc-relay` (failover)** | P2P first · public or `hbbs`+`hbbr` | LAN / port-forward / VPN | Vendor servers | Vendor servers |
| **Size & Platforms** | Win 23 MB single exe + Android 7.2 MB | **Cross-platform** | **Cross-platform** | **Cross-platform** | **Cross-platform** |

---

## Network Connectivity

| Network Environment | Connection Method |
| --- | --- |
| Same LAN / Wi-Fi | Direct LAN (1–5 ms) |
| Both IPv6 / Either public IP / Home broadband | Direct / NAT hole-punching |
| EasyTier / Tailscale / virtual LAN | Direct over virtual adapter |
| Strict symmetric NAT on both sides | **Requires private relay** |
| Firewall blocks all UDP | **Requires private relay** (auto TCP) |

- **Public Relay Assist**: Free public iroh nodes only exchange addresses for hole-punching — **never relay video or input** (can be turned off in Settings).
- **Multi-Relay Failover**: Connects to all configured relays simultaneously (`7842/UDP` fast path, `7843/TCP` fallback); direct always wins, relays auto-select by RTT/loss, and an optional **Primary relay** fails over in ~2.5 s and switches back after 30 s stable.
- **Network Diagnostics**: Run **Settings → Network Diagnostics** or `remote-control doctor` to check IPv6, firewall, TUN adapters, and relay reachability.

---

## Quick Start

### 1. Remote Desktop & Virtual Displays

Download `remote-control.exe` from [GitHub Releases](https://github.com/Peteroooooooo/remote-control/releases/latest) or [CNB](https://cnb.cool/peteroooooooo/remote-control/-/releases) and run it on both PCs:

- **LAN**: Click **Control** under **Temporary Devices** and wait for approval.
- **Across Networks**: Click **Copy Connection Code** (or the split QR button to show a QR code / copy a share card), then press `Ctrl+V` on the controller. Codes are single-use and valid for 1 hour.
- **Frequent Devices**: Click **Remember** to pair as **Trusted Devices**; promote to **My Devices** (`···` menu) for prompt-free double-click access.
- **Virtual Displays & Window Pulling**: Create virtual screens on headless PCs in **Settings → Virtual Displays** or the viewer toolbar's display menu, and pull windows from other displays with one click.

### 2. Control a PC from Your Phone / Tablet

Install `remote-control.apk` (~7.2 MB, Android 10+, arm64). LAN PCs appear automatically; across networks, tap **+** to paste a code or **scan a QR code offline / pick a QR image from your gallery** (long-press **+** for direct scan).

- Connects into the **PC Hub** (live preview + display switcher + running window cards + bottom Dock): tap once to focus, tap again for full screen. See the [Android Guide](docs/guides/android.en.md) for all gestures.

<p align="center">
  <img src="docs/images/android-hub-en.png" width="760" alt="Android PC Hub" />
</p>

### 3. Background Service

Enable in **Settings → Background Service → Install** (admin): adds boot auto-start, background presence, and lock-screen / sign-in / UAC control (lock-screen applies to **My Devices** only). Config lives in `%APPDATA%\remote-control`.

### 4. AI Agent & CLI

Install via **Settings → AI Integration → AI Skills → Install** on the controller PC so Claude Code / Codex can run commands and copy files across PCs (**My Devices** run without prompts; elevated when the background service is installed).

The exe is not added to PATH; pass its full path on the CLI (in PowerShell: `& "D:\path\remote-control.exe" devices`):

```powershell
remote-control devices                          # List online devices
remote-control shell laptop                     # Interactive remote PowerShell
remote-control exec laptop "git status"         # Run a remote command (supports --cwd)
remote-control cp .\report.pdf laptop:Desktop   # Upload file/folder (reverse args to download)
```

<details>
<summary>All CLI commands</summary>

| Command | What it does |
|---|---|
| `remote-control` | Open the lobby window |
| `devices` | List devices and online status |
| `shell <device>` | Interactive remote PowerShell |
| `exec <device> "<command>"` | Run one command remotely |
| `cp <from> <to>` | Copy files/folders (`device:path` for remote side) |
| `set <setting> <value> …` | Change settings, see [section 6](#6-command-line-setup--batch-deployment) |
| `install-service` / `uninstall-service` | Install / remove background service (admin) |
| `service-status` | Show background service status |
| `doctor` | Diagnose IPv6, firewall, TUN, and relays |
| `update` | Check for and install updates |
| `id` / `host` | Print device ID / stay online headless |

</details>

### 5. Deploy a Private Relay (Optional)

```yaml
services:
  rc-relay:
    image: ghcr.io/peteroooooooo/rc-relay:latest
    container_name: rc-relay
    restart: unless-stopped
    network_mode: host
    volumes:
      - rc-relay:/var/lib/rc-relay

volumes:
  rc-relay:
```

1. Open `7843/TCP` and `7842/UDP` in your firewall / cloud security group.
2. Copy the relay code from `docker logs rc-relay` or `docker exec -it rc-relay ui` into **Settings → Private Relays**.
3. For Raspberry Pi / home broadband setups see [Home Broadband Relay Guide](docs/guides/home-relay.en.md); for custom domains & TLS see [apps/rc-relay/README.en.md](apps/rc-relay/README.en.md).

   ![Relay TUI](docs/images/relay-tui.png)

### 6. Command-Line Setup & Batch Deployment

```powershell
remote-control set relay rcr1… public off host-only on   # Join private relay, disable public assist, host only
remote-control set relay rcr1A… relay rcr1B…             # Multiple relays with auto-selection
remote-control install-service                           # Install background service (admin)
```

<details>
<summary>All <code>set</code> options &amp; batch <code>deploy.bat</code> template</summary>

| Setting | Value | In the window |
|---|---|---|
| `relay` | relay code `rcr1…` | Private Relays |
| `public` / `lan` | `on` / `off` | Public Relay Assist / LAN Discovery |
| `name` | name (`""` for computer name) | Device Name |
| `language` | `auto` / `zh` / `en` | Language |
| `boot` / `lock` / `awake` | `on` / `off` | Auto-start / Lock-screen / Keep awake (service) |
| `host-only` | `on` / `off` | Host Only (CLI-only, hides controller UI) |

Place `deploy.bat` next to `remote-control.exe` (**Run as administrator** if installing the service):

```bat
@echo off
"%~dp0remote-control.exe" set relay rcr1… public off host-only on
"%~dp0remote-control.exe" install-service
pause
```

</details>

---

## Updating & License

- Check **Settings → Check for Updates** or run `remote-control update` whenever you want to upgrade (GitHub + CNB mirrors), with zero background popups. **On major releases, update all Windows PCs, Android devices, and self-hosted relays together.**
- Licensed under AGPL-3.0, see [LICENSE](LICENSE).
