# Remote control (console plugin `remote_control`)

A plugin for the [SLAM & AutoNav console](https://github.com/Leonhart999/slam-autonav-console) (`robot_console`)
that installs and manages [Remote Control](https://github.com/Peteroooooooo/remote-control) on the Windows PC the
console runs on. Remote Control is a single-exe P2P remote desktop for Windows 10/11 (Apache-2.0); once it is
installed and online, a phone app or another Windows PC can view and control this computer.

The console runs inside WSL on that PC and reaches Windows through WSL interop. On a plain Linux machine (a robot,
the Docker release) the page only says that the plugin cannot be used there.

## What the page does

Until `remote-control.exe` is there, the page installs it: it downloads the exe named by the upstream release
manifest (`latest.json`), checks the manifest's Ed25519 signature and the exe's SHA-256, and puts it into
`%LOCALAPPDATA%\Programs\remote-control` (or the folder set in the plugin settings). An existing copy is found
automatically (the `exe_path` setting, the install folder, `PATH`, or the running program).

After that the page is the Remote Control window itself, rebuilt in the console's look: the same layout, texts
and functions as the program's lobby window (`apps/remote-control/src/lobby/ui.rs`), with no feature of its own.

- **Left pane**: this PC (name, online state; click to rename), the Devices and Settings pages, the private
  relays and their state.
- **Devices**: copy this PC's connection code (one-time, one hour), paste the other side's code, unused codes
  with 撤销, banners (starting up, someone controlling this PC with 断开, a pending request, the service
  suggestion), then 我的电脑 / 信任设备 / 临时设备. Each device: 控制 (opens the program's own session window),
  记住, 同意 / 拒绝, 查看原因 with 重试 / 检测网络, and the ··· menu (终端, 重命名, 我的电脑 / 信任设备, 删除).
- **Settings**: device name and language; public relay assist, LAN discovery and the network check with its
  cards and fix buttons (elevated fixes ask for UAC on the desktop); private relays (latency, 设为首选, remove
  with 撤回, add with a relay code); background service with start-up, lock-screen control and stay-awake; the
  AI skill files for Claude Code and Codex; the version and the update.

How it works: the lobby window only draws the node's snapshot and sends it requests over a named pipe;
`remote-control ctl` sends the same requests, so the page polls `ctl snapshot <window>` as a second lobby window
(connection codes and temporary devices live while it is open, as with the program's window) and sends the
window's requests. What the lobby process does itself is done by the plugin backend the same way: a control
session is `dial`, a fresh session key with its `proof`, then `view --proof-stdin`; the network check is
`remote-control doctor`, whose text report is parsed back into cards and fix actions (`backend/doctor.py`);
fixes run `remote-control fix-net` elevated. With no service and no lobby running, the page starts the lobby
hidden in the tray (`lobby --hidden`, what Windows starts at logon). Installing the service first closes a running
lobby like `taskkill` without `/f` does and starts it again in the tray afterwards.

The plugin does not change or rebuild the exe: it uses the signed upstream release, so its own updater keeps
working. When upstream changes the control requests or the report wording, the parsers here need an update.

Phones: the [upstream Android APK](https://github.com/Peteroooooooo/remote-control/releases/download/android-v0.3.9/remote-control.apk)
(Android 10+, ARM64) finds the PC on the same LAN; across networks, copy the connection code on this page and
paste it into the app (**+**, paste, **Add**), then approve the connection on the PC.

## Safety

The console has no login. Everything that changes something (install, update, service, settings, codes, opening
the window) is accepted only from a browser on the same PC (loopback client) and only without a foreign `Origin`
header, so other computers and other websites cannot use it. The setting *Allow other computers* lifts the first
check; leave it off while the console is reachable from the network.

## Settings

| Key | Use |
|---|---|
| `exe_path` | Windows or WSL path of `remote-control.exe`; empty = find it automatically |
| `install_dir` | Windows folder for a new install; empty = `%LOCALAPPDATA%\Programs\remote-control` |
| `proxy` | HTTP proxy for the download and the update check; empty = the environment |
| `allow_non_local` | accept changes from other computers (off) |

## Routes (`/api/ext/remote_control/`)

Install and jobs: `GET status?refresh=1`, `POST check_update`, `POST install` (job), `POST update` (job),
`POST service {action: install|uninstall}` (job), plus the console's job routes.

Lobby page (`backend/lobby.py`): `GET lobby?window=&since=` (snapshot, service state, sessions, messages),
`POST lobby/window`, `POST lobby/closed {window}`, `POST node {args}` (one whitelisted node request; `proof`,
`dial` and `log` are not reachable), `POST control/{id} {name}`, `POST control/{id}/cancel`,
`POST terminal/{id}`, `POST open {target}` (ncpa.cpl, ms-settings:network-status or an http(s) URL),
`GET|POST doctor`, `POST doctor/fix {fix, label}`, `GET relays/probe`, `GET|POST skill`.

Older routes kept for compatibility: `POST launch`, `POST code`, `POST code/revoke {token}`, `PUT config`,
`POST|PUT|DELETE devices/{id}...`.

## Develop

```bash
cd web && npm install && npm run build        # type-checks and writes ../ui/plugin.js + plugin.css
cd ../.. && python3 -m pytest -p no:anyio remote_control/tests -q     # in the console venv (FastAPI)
python3 package.py remote_control              # dist/remote_control-<version>.zip + market entry
```

`web/src/shared/` is a copy of the console's shared plugin kit (`plugins/_shared/web`). The tests run without
Windows and without network: `tests/fake_bin` holds stand-ins for `remote-control.exe` and `powershell.exe`.
