<div align="center">
  <img src="apps/remote-control/assets/icon.svg" width="84" alt="Remote Control" />
  <h1>Remote Control</h1>
  <p><strong>简体中文</strong> · <a href="README.en.md">English</a></p>
  <p>
    <a href="https://github.com/Peteroooooooo/remote-control/releases/latest"><img src="https://img.shields.io/github/v/release/Peteroooooooo/remote-control?style=flat-square&color=3b82f6&label=Release" alt="Latest Release" /></a>
    <img src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Android%2010%2B-475569?style=flat-square" alt="Platform" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-64748b?style=flat-square" alt="License" /></a>
  </p>
  <p><strong>单 exe、P2P 直连优先的 Windows 远程桌面、终端与 AI Agent 跨设备控制工具</strong></p>
  <p>
    基于 Rust &amp; iroh，免账号、零广告、原生毛玻璃界面；<br />
    支持 144 fps / 4:4:4 / 虚拟屏、Android 导播台离线扫码，以及 <strong>Claude Code / Codex</strong> 跨设备执行命令与传文件。
  </p>
  <p>
    <a href="https://github.com/Peteroooooooo/remote-control/releases/latest"><strong>下载最新版（GitHub）</strong></a> ·
    <a href="https://cnb.cool/peteroooooooo/remote-control/-/releases"><strong>国内镜像（CNB）</strong></a>
  </p>
  <p>
    <a href="https://peteroooooooo.github.io/remote-control/?lang=zh"><strong>✨ 在线试一试（电脑 &amp; 手机网页交互预览）→</strong></a>
  </p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/lobby-devices-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/lobby-devices-light.png" />
    <img src="docs/images/lobby-devices.png" width="800" alt="Remote Control 大厅界面" />
  </picture>
</div>

> [!IMPORTANT]
> **更新须知**：大版本迭代**不保证向后兼容**。升级时请将**所有电脑端、Android 端及自建中转（`rc-relay`）同时更新到最新版本**，新旧混用可能导致连不上或中途断连。

---

## 核心卖点

- **原生 AI Agent 与 CLI**：一键装 Skill，Claude Code / Codex 直接用 `devices` / `shell` / `exec` / `cp` 控其它 Windows，复用大厅连接与权限。
- **高刷清晰桌面 + 虚拟屏**：GPU 硬编解码、最高 144 fps、4:4:4 文字清晰、FEC 抗丢包、24-bit 无损音频；内置 SudoVDA 虚拟屏、多屏单窗口拉取、完整剪贴板同步（含文件/文件夹）与锁屏 / UAC 控制。
- **Android 导播台（约 7.2 MB）**：Liquid Glass 导播台 + macOS 风格 Dock + 多屏切换；触控板 / 直触双模式、双指滚屏、离线扫码（`zxing-cpp`）与 3 分钟后台保活，见 [Android 指南](docs/guides/android.md)。
- **原生毛玻璃，轻巧免安装**：Windows 11 原生 Acrylic / Mica 深浅主题 + 拆分二维码分享卡；单 `.exe` 约 23 MB，无账号、无广告、不弹更新打扰。
- **直连优先 + 单容器多中转容灾**：优先打洞直连，公共节点绝不转画面；受限网络一个 Docker 容器自建中转（`7842/UDP` 优先，`7843/TCP` 自动回退，多中转按延迟/丢包秒切）。
- **端到端加密 + 一键排障**：全程 QUIC TLS + 本地 Ed25519 密钥；内置 `网络诊断` / `doctor` 一键排查 IPv6、NAT 与防火墙。

---

## 与同类工具对比

| 维度 | Remote Control | RustDesk | Sunshine + Moonlight | UU 远程 | ToDesk / 向日葵 |
| --- | --- | --- | --- | --- | --- |
| **AI Agent / CLI** | **原生 `devices`/`shell`/`exec`/`cp` + Skill** | 无 | 无 | 无 | 无 |
| **画质与音频** | **免费 144 fps · 4:4:4 · 24-bit 无损** | 免费 60 fps | **免费 120+ fps · HDR** | **免费 4K 144 fps** | 免费版限画质 / 帧率 |
| **虚拟屏与多屏** | **内置 SudoVDA 虚拟屏 + 单窗拉取** | 无内置虚拟屏 | 需另装驱动 | 内置虚拟屏与多屏 | 仅付费版 |
| **手机操控** | **导播台 + Dock + 双模式 + 离线扫码** | 传统全屏 | 传统全屏 | 传统全屏 + 游戏键位 | 传统全屏 |
| **手柄支持** | 不支持 | 不支持 | **原生多手柄直通** | **原生手柄 / 虚拟按键** | 仅付费版 |
| **账号与限制** | **零账号 · 开源免费 · 无广告** | 零账号 · 开源 | 零账号 · 开源 | 需手机号登录 · 闭源 | 需注册 · 免费版限速 / 限时 |
| **连接与中转** | **直连优先 · 单容器 `rc-relay`（多中转秒切）** | 直连优先 · 公共或 `hbbs`+`hbbr` | 需局域网 / 端口转发 / VPN | 厂商服务器调度中转 | 厂商服务器中转 |
| **形态与平台** | Win 23 MB 单 exe + Android 7.2 MB | **全平台** | **全平台** | **全平台** | **全平台** |

---

## 网络连通能力

| 网络环境 | 连接方式 |
| --- | --- |
| 同一局域网 / Wi-Fi | 局域网直连（1~5 ms） |
| 两端均有 IPv6 / 任一端有公网 IP / 普通家用宽带 | 直连 / NAT 打洞直连 |
| EasyTier / Tailscale 等虚拟局域网 | 经虚拟网卡直连 |
| 双端严格公司 / 校园网（对称 NAT） | **需自建中转** |
| 防火墙屏蔽所有 UDP | **需自建中转**（自动回退 TCP） |

- **公网辅助连接**：默认用 iroh 官方免费节点交换地址协助打洞，**不转发画面与键鼠**（可在设置关闭）。
- **多中转容灾**：同时连多台自建中转，优先 `7842/UDP` 快速通道，被屏蔽自动回退 `7843/TCP`；直连始终优先，中转按延迟/丢包择优，支持指定**首选中转**并在故障时 ~2.5 秒切备用、恢复稳定 30 秒后切回。
- **网络诊断**：部署中转前可在 **「设置 → 网络诊断」** 或运行 `remote-control doctor` 一键检查 IPv6、防火墙、代理网卡与中转连通性。

---

## 快速上手

### 1. 远程桌面与虚拟屏

从 [GitHub Releases](https://github.com/Peteroooooooo/remote-control/releases/latest) 或 [CNB 国内镜像](https://cnb.cool/peteroooooooo/remote-control/-/releases) 下载 `remote-control.exe`，两台电脑直接运行：

- **局域网**：在「临时设备」点 **「控制」**，对方允许即连。
- **跨网络**：对方点 **「复制本机连接码」**（或点右侧二维码按钮亮码 / 复制分享图），主控端直接 `Ctrl+V` 粘贴。连接码 1 小时内单次有效。
- **常用设备**：点 **「记住」** 互加为「信任设备」；在 `···` 菜单设为 **「我的设备」** 后双击免确认直连。
- **虚拟屏与拉窗**：无屏主机在「设置 → 虚拟显示器」或工具栏显示器菜单新建虚拟屏；多屏下可在显示器菜单把其它屏幕的窗口一键拉到当前屏。

### 2. 手机 / 平板控制电脑

下载最新 `remote-control.apk`（约 7.2 MB，Android 10+，arm64）。同局域网电脑自动出现；跨网络点右上角 **+** 粘贴连接码，或**离线扫码 / 相册选图识码**（长按 **+** 直接扫码）。

- 连上先进入**电脑导播台**（实时预览 + 多屏切换 + 运行窗口卡片 + 底部应用 Dock）：单击切前台，再点进全屏；详细手势见 [Android 使用指南](docs/guides/android.md)。

<p align="center">
  <img src="docs/images/android-hub.png" width="760" alt="Android 电脑导播台" />
</p>

### 3. 后台服务

在 **「设置 → 后台服务 → 安装」** 启用（需管理员）：支持开机自启、关窗后台常驻、锁屏 / 登录界面 / UAC 控制（锁屏控制仅对「我的设备」生效），配置保存在 `%APPDATA%\remote-control`。

### 4. AI Agent 与 CLI

主控端打开 **「设置 → AI 集成 → 配置 AI Skills → 安装」**，Claude Code / Codex 即可自动调用 CLI 跨设备干活（「我的设备」免确认，已装后台服务时以管理员权限运行）。

程序默认不加入 PATH，命令行需写 exe 完整路径（PowerShell 带空格写成 `& "D:\路径\remote-control.exe" devices`）：

```powershell
remote-control devices                          # 查看在线设备
remote-control shell laptop                     # 远程交互式 PowerShell
remote-control exec laptop "git status"         # 执行远程命令（支持 --cwd）
remote-control cp .\report.pdf laptop:Desktop   # 上传文件/文件夹（参数对调即下载）
```

<details>
<summary>查看全部 CLI 命令</summary>

| 命令 | 作用 |
|---|---|
| `remote-control` | 打开大厅窗口 |
| `devices` | 列出设备及在线状态 |
| `shell <设备>` | 进入远程交互式 PowerShell |
| `exec <设备> "<命令>"` | 执行远程命令并返回结果 |
| `cp <源> <目标>` | 传文件或文件夹，远程侧写 `设备:路径` |
| `set <设置> <值> …` | 修改设置，见[第 6 节](#6-命令行配置与批量部署) |
| `install-service` / `uninstall-service` | 安装 / 卸载后台服务（需管理员） |
| `service-status` | 查看后台服务状态 |
| `doctor` | 网络诊断（IPv6 / 防火墙 / 中转） |
| `update` | 检查并安装更新 |
| `id` / `host` | 显示本机 ID / 无窗口后台在线 |

</details>

### 5. 部署私有中转（可选）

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

1. 防火墙与安全组放行 `7843/TCP` 和 `7842/UDP`。
2. 从 `docker logs rc-relay` 或 `docker exec -it rc-relay ui` 复制中转码，粘贴到各端 **「设置 → 自建中转」**。
3. 家宽 / 树莓派部署见 [家宽自建中转说明](docs/guides/home-relay.md)，自定义域名与证书见 [apps/rc-relay/README.md](apps/rc-relay/README.md)。

   ![中转管理界面](docs/images/relay-tui.png)

### 6. 命令行配置与批量部署

```powershell
remote-control set relay rcr1… public off host-only on   # 加入自建中转、关公网辅助、只被控
remote-control set relay rcr1A… relay rcr1B…             # 多中转自动择优
remote-control install-service                           # 安装后台服务（需管理员）
```

<details>
<summary>查看全部 <code>set</code> 参数与批量部署 <code>.bat</code> 模板</summary>

| 设置 | 值 | 对应界面 |
|---|---|---|
| `relay` | 中转码 `rcr1…` | 自建中转 |
| `public` / `lan` | `on` / `off` | 公网辅助连接 / 局域网发现 |
| `name` | 名称（`""` 用计算机名） | 设备名称 |
| `language` | `auto` / `zh` / `en` | 语言 |
| `boot` / `lock` / `awake` | `on` / `off` | 开机自启 / 锁屏控制 / 接通电源不睡眠（需后台服务） |
| `host-only` | `on` / `off` | 只被控（仅命令行可开关，隐藏主控入口） |

把 `部署.bat` 和 `remote-control.exe` 放同一文件夹（需要后台服务时右键「以管理员身份运行」）：

```bat
@echo off
"%~dp0remote-control.exe" set relay rcr1… public off host-only on
"%~dp0remote-control.exe" install-service
pause
```

</details>

---

## 更新与许可

- 在 **「设置 → 检查更新」** 或运行 `remote-control update` 手动升级（GitHub + CNB 源），平时零打扰。**大版本更新请确保电脑端、Android 端与自建中转同时升级**。
- AGPL-3.0 许可证，见 [LICENSE](LICENSE)。社区交流：[LINUX DO](https://linux.do)。
