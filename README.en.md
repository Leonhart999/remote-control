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
    Built with Rust &amp; iroh. No accounts, direct hole-punching by default;<br />
    Features native frosted-glass UI, QR code pairing, virtual displays, and <strong>Claude Code / Codex</strong> cross-device control, with optional Docker relay for restricted networks.
  </p>
  <p>
    <a href="https://github.com/Peteroooooooo/remote-control/releases/latest"><strong>Download Latest (GitHub)</strong></a> ·
    <a href="https://cnb.cool/peteroooooooo/remote-control/-/releases"><strong>CNB Mirror</strong></a> ·
    <a href="https://peteroooooooo.github.io/remote-control/?lang=en"><strong>Try Online Demo →</strong></a>
  </p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/lobby-devices-en-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/lobby-devices-en-light.png" />
    <img src="docs/images/lobby-devices-en.png" width="800" alt="Remote Control Lobby" />
  </picture>
</div>

> [!IMPORTANT]
> **Updating & Version Compatibility**: Remote Control does **not** guarantee backward compatibility across major releases. When upgrading across major versions or protocol changes (such as `v1.0.0`), please **update all Windows PCs, Android devices, and any self-hosted `rc-relay` servers together**; mixing old and new versions may cause connection failures, unexpected behavior, or mid-session disconnects.

---

## Key Features

- **Cross-Device Control for AI Agents**: One-click Skill install (`~/.claude/skills`, `~/.agents/skills`) lets Claude Code and Codex call `devices`, `exec`, and `cp` on your other Windows PCs, reusing the lobby's connections and device permissions.
- **Remote Desktop & Virtual Displays**: GPU hardware encoding/decoding and DXGI rendering (up to 144 fps, 4:4:4 crisp text mode, FEC packet-loss recovery); supports multi-monitor switching, **virtual displays (SudoVDA — create & manage headless virtual screens with custom resolution, refresh rate, and rotation)**, **pulling individual windows across displays**, clipboard sync (text, images, files, folders), `Ctrl+Alt+Del`, and lock-screen control.
- **Native Frosted Glass & Light/Dark Themes**: Native Windows 11 Acrylic / Mica lobby and floating control bars (Dark / Light / System, gracefully falling back to solid surfaces if Windows Transparency effects are disabled); Android features a Liquid Glass PC Hub with a macOS-style app Dock, full English/Chinese UI, and Light/Dark themes.
- **Instant QR Code Pairing**: Split **Copy Connection Code | QR** button on Windows displays a scannable QR code or copies a shareable card image; Android includes an offline `zxing-cpp` scanner (no Google Play Services required) and also reads QR codes from gallery / chat share images.
- **Android Controller (~7.2 MB)**: Control your PCs from a phone or tablet via the live **PC Hub** (desktop preview, display switcher, running window cards, and bottom app Dock); full screen offers laptop-style trackpad and direct-touch modes, two-finger parallel scrolling (even when zoomed), a bottom-left pan joystick, a bottom-right scroll wheel, and a foreground-service 3-minute background keep-alive (instant resume within 3 min, auto-disconnect after 3 min). See the [Android guide](docs/guides/android.en.md).
- **Remote Audio**: Supports Opus and lossless 24-bit PCM modes with independent volume control and one-click remote speaker mute.
- **Remote Terminal & File Transfer**: Drop straight into remote PowerShell, run commands, or transfer files/folders via CLI without starting a desktop stream.
- **Network Doctor & Multi-Relay Failover (Optional)**: Built-in **Network Diagnostics** (`Settings → Network Diagnostics` or `remote-control doctor`) checks IPv6, NAT, firewall, and relay health with one-click fixes; self-host one or more Docker relays using a low-latency UDP fast path (`7842/UDP`, automatic `7843/TCP` fallback when UDP is blocked), with automatic RTT/loss path selection or an optional primary relay with fast failover.
- **Ultra-Lightweight & Quiet Updates**: ~23 MB single portable `.exe` on Windows; manual in-app update checks in **Settings** (GitHub & CNB mirrors) with zero background popups.

---

## Comparison

|                         | Remote Control                                                                   | RustDesk                                                                     | ToDesk / Sunlogin                                   |
| ----------------------- | -------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- | --------------------------------------------------- |
| **AI Agent / CLI**      | Native `devices` / `shell` / `exec` / `cp` and Skill                             | No built-in remote shell / AI Skill                                          | No built-in remote shell / AI Skill                 |
| **Account**             | None; local keys + connection codes / QR                                         | None; ID + password                                                          | Account required for controller / unattended access |
| **Distribution**        | Single portable `.exe` (optional background service)                             | Installer / portable (optional background service)                           | Installer / portable                                |
| **Connection & Relay**  | Direct P2P first; public nodes never relay video; self-host relay if P2P fails   | Direct P2P first; falls back to free public relays or self-hosted `hbbs+hbbr` | Vendor-routed relays; free tier has limits          |
| **Platform**            | Windows 10/11 (host and controller); Android 10+ (controller)                    | Cross-platform (desktop + mobile)                                            | Cross-platform (desktop + mobile)                   |

---

## Network Connectivity

| Network Environment                                  | Connection Method                   |
| ---------------------------------------------------- | ----------------------------------- |
| Same LAN / Wi-Fi                                     | Direct LAN (1–5 ms)                 |
| Both ends have IPv6                                  | Direct IPv6                         |
| Either end has a public IP                           | Direct                              |
| Home broadband ↔ Home broadband                      | Direct NAT hole-punching            |
| EasyTier / Tailscale / virtual LAN                   | Direct over virtual adapter         |
| Both ends on strict corporate / campus symmetric NAT | **Requires private relay**          |
| Firewall blocks all UDP                              | **Requires private relay** (via TCP) |

- **Public Relay Assist**: Uses free public iroh nodes solely to exchange addresses for hole-punching — **never forwards screen video or input** (can be disabled in **Settings → Network & Discovery → Public Relay Assist**).
- **Private Relays & Multi-Relay Selection**:
  - PCs stay connected to all configured self-hosted relays and advertise all of them in connection codes; relays remain idle when no session is active.
  - Self-hosted relays forward QUIC over a low-latency **UDP fast path (`7842/UDP`)** with automatic **`7843/TCP`** fallback when UDP is blocked.
  - By default, path selection picks the best route by RTT + packet loss (direct is always preferred over relay). You can also pick an optional **Primary relay** in Settings: it fails over within ~2.5–3 s if the primary breaks or loses ≥ 20% packets and switches back after 30 s stable; combining a primary relay with **Relay only** pins traffic to that relay for testing.
  - Active sessions probe all paths every 500 ms and drop dead paths within ~2 s without reconnecting.
- **Network Diagnostics**: Before deploying a relay, run **Settings → Network Diagnostics** (or `remote-control doctor`) to check IPv6, firewall rules, TUN adapters, and relay reachability, with one-click fixes and sanitized report export.

---

## Quick Start

### 1. Remote Desktop & Virtual Displays

Download `remote-control.exe` from [GitHub Releases](https://github.com/Peteroooooooo/remote-control/releases/latest) (or [CNB](https://cnb.cool/peteroooooooo/remote-control/-/releases)) and run it on both PCs:

- **LAN**: Click **Control** under **Temporary Devices** and wait for the other side to accept.
- **Across Networks**: Have the other side click **Copy Connection Code** (or click the split QR button to display a QR code / copy a share card) and paste it into the top input bar (or press `Ctrl+V`). Codes are single-use and valid for 1 hour.
- **Frequent Devices**: Click **Remember** on a temporary device to add each other as **Trusted Devices**; set a device as **My Devices** in the `···` menu for prompt-free connections on double-click.
- **Virtual Displays & Window Pulling**: On headless PCs, install and create virtual displays from **Settings → Virtual Displays** or the viewer toolbar's display menu; in multi-monitor setups, pull any window from another display onto the active screen with one click.

### 2. Control a PC from Your Phone / Tablet

Install the latest `remote-control.apk` (~7.2 MB, Android 10+, arm64) from [GitHub Releases](https://github.com/Peteroooooooo/remote-control/releases/latest) (or [CNB](https://cnb.cool/peteroooooooo/remote-control/-/releases)). PCs on the same LAN appear automatically; tap one to connect. Across networks, tap **+** to paste a connection code, or **scan a QR code / import a QR image from your gallery**.

- After connecting, you land on the **PC Hub**: switch monitors at the top, view the live desktop preview on the left, browse running window cards on the right, and launch or focus apps from the macOS-style Dock at the bottom — tap once to focus, tap again to open full screen.
- Full screen offers laptop-style **Trackpad / Direct-Touch** modes, two-finger parallel scrolling (even when zoomed), a bottom-left pan **joystick**, a bottom-right **scroll wheel**, a **full PC keyboard**, and a foreground-service 3-minute background keep-alive (instant resume within 3 min, auto-disconnect after 3 min). See the [Android guide](docs/guides/android.en.md) for gestures.

<p align="center">
  <img src="docs/images/android-hub-en.png" width="760" alt="Android PC Hub" />
</p>

### 3. Background Service

Enable via **Settings → Background Service → Install** (requires administrator privileges):

- Enables auto-start at boot, background presence after closing the window, and control across the lock screen, sign-in screen, and UAC prompts (lock-screen control applies only to **My Devices**).
- Runs the current `.exe` directly and stores keys/config in `%APPDATA%\remote-control`. Right-click the tray icon → **Exit** to stop the service and go offline.

### 4. AI Agent & CLI

Install via **Settings → AI Integration → AI Skills → Install** on the controller PC so Claude Code / Codex can run commands and transfer files across devices (**My Devices** run without prompts, **Trusted Devices** prompt once, and commands run elevated when the target has the background service installed).

Below, `remote-control` means the program itself. It is not added to PATH, so on the command line give the exe's full path (in PowerShell, a path with spaces is written `& "D:\path\remote-control.exe" devices`), or go to its folder and use `.\remote-control.exe`.

```powershell
remote-control devices                          # List online devices
remote-control shell laptop                     # Interactive remote PowerShell
remote-control exec laptop "git status"         # Run a remote command
remote-control exec laptop --cwd D:\proj "git status"
remote-control cp .\report.pdf laptop:Desktop   # Upload file/folder (reverse args to download)
```

All commands (`remote-control <command> --help` shows each one's options):

| Command | What it does |
|---|---|
| `remote-control` | Open the lobby window (no command) |
| `devices` | List devices and whether they are online |
| `shell <device>` | Interactive remote PowerShell |
| `exec <device> "<command>"` | Run one command remotely and return its output |
| `cp <from> <to>` | Copy files or folders; write the remote side as `device:path` |
| `set <setting> <value> …` | Change settings, see [section 6](#6-command-line-setup--batch-deployment) |
| `install-service` / `uninstall-service` | Install / remove the background service (admin) |
| `service-status` | Show whether the background service is running |
| `doctor` | Diagnose network connectivity, IPv6, firewall, and relay status |
| `update` | Check for and install a new version |
| `id` | Show this device's ID |
| `host` | Stay online without the window, waiting to be connected to |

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

1. Open `7843/TCP` and `7842/UDP` in your server firewall and cloud security group.
2. Copy the relay code from `docker logs rc-relay` or `docker exec -it rc-relay ui` and paste it into **Settings → Private Relays** on each PC.
3. Run `docker exec -it rc-relay ui` to open the terminal UI for managing groups and online devices:

   ![Relay TUI](docs/images/relay-tui.png)

If you don't want to rent a cloud VPS, you can run `rc-relay` on a home Raspberry Pi, Linux SBC, or mini server (note: most corporate LANs lack IPv6 and still need a public IPv4 relay; see [Home Broadband Relay Guide](docs/guides/home-relay.en.md) for trade-offs and setup). See [apps/rc-relay/README.en.md](apps/rc-relay/README.en.md) for custom domains, TLS certificates, and advanced options.

### 6. Command-Line Setup & Batch Deployment

`remote-control set` changes the Settings page's options, for `.bat` files and deployment tools:

```powershell
remote-control set relay rcr1… public off host-only on   # Join a private relay, turn off public assist, host only
remote-control set relay rcr1A… relay rcr1B…             # Multiple relays: auto-picks the fastest relay, or set an optional primary in Settings
remote-control install-service                           # Install the background service (admin)
```

| Setting | Value | In the window |
|---|---|---|
| `relay` | relay code `rcr1…` | Private Relays |
| `public` | `on` / `off` | Public Relay Assist |
| `lan` | `on` / `off` | LAN Discovery |
| `name` | a name; `""` for the computer name | Device Name |
| `language` | `auto` / `zh` / `en` | Language |
| `boot` | `on` / `off` | Start with Windows (background service) |
| `lock` | `on` / `off` | Allow Lock Screen Control (background service) |
| `awake` | `on` / `off` | Keep Awake on AC Power (background service) |
| `host-only` | `on` / `off` | Host Only (not in the window; command line only) |

- Every PC can use the same relay code; the relay lists each one separately. Add `name Finance-01` when computer names are hard to tell apart.
- Only the settings given change; a running lobby or service applies them at once. If any value is wrong, nothing changes and the exit code is non-zero.
- Settings belong to the Windows user who runs the command, so run it as the user who uses the PC.
- See `remote-control set --help` for every setting. **Host Only** hides pasting codes, Control, Terminal and AI Integration. It is set from the command line only, not in Settings; turn it off with `remote-control set host-only off`.

To deploy to many PCs, put this `deploy.bat` next to `remote-control.exe` (a zip is easiest to send), fill in your relay code, and have each PC double-click `deploy.bat`:

```bat
@echo off
"%~dp0remote-control.exe" set relay rcr1… public off host-only on
"%~dp0remote-control.exe" install-service
pause
```

- `%~dp0` is the folder the `.bat` is in, so it finds the exe wherever the zip is extracted.
- The second line installs the background service (reachable on the lock and login screens and UAC prompts). It needs **Run as administrator**, from the account that normally uses the PC. Without the service, delete that line and just double-click.

---

## Updating

- **Manual, quiet updates**: Neither Windows nor Android nags you in the background. Check **Settings → Check for Updates** (or run `remote-control update`) whenever you want to upgrade (tries both GitHub and CNB mirrors).
- **Upgrade all ends together on major releases**: Major version updates are **not guaranteed to stay compatible with older versions**. Always update all Windows PCs, Android devices, and self-hosted `rc-relay` containers together to avoid handshake failures or mid-session disconnects.

---

Licensed under AGPL-3.0, see [LICENSE](LICENSE).
