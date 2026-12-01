# iOS 控制端交接说明

写给接手 `apps/rc-ios` 的开发者。开发过程和每个决定的原因见 [DEVLOG.md](DEVLOG.md)。

## 一句话现状

0.4.4 在 v0.5.6 共享引擎基础上完成了全量代码审查的集中修复与加固：修了只走中转回前台触发 Tokio panic 闪退、多项输入卡键（paused 修饰键、ScrollWheel 取消、Cmd→Win、草稿失焦、拼音修饰键组合、Pencil 手掌防误触、硬件键连发与中侧键映射）、0.4.3 浅色外观残留、窗口卡片跳位与进入全屏自动缩放、视频恢复背压与重试、本地网络权限检测与引导、设备列表 toast 与设置保存；后端按兼容 v0.5.6 主机的原则移植了上游帧队列恢复、传输层修复、Monitors 双格式兼容、WatchWindows、原子写入 `store.json` 以及可选的电脑声音播放（48 kHz Opus→PCM16，通过 `AVAudioEngine` 播放）。CI 固定了 Rust / XcodeGen 版本、分离逻辑测试 scheme 并产出未签名 IPA。

| 项目 | 位置 |
|---|---|
| 分支 | `ios-v0.4.4`（基于 0.4.3 `c840ee8`），推到 `Leonhart999/remote-control-ios` |
| 上游状态 | PR #2 已合入上游 `ios` 分支；`upstream/main` 已进入未发布的后续版本（新增虚拟屏驱动管理与主机音量滑杆等），iOS 保持与已发布 v0.5.6 主机线协议兼容，同时兼容新版 Monitors 格式 |
| 本地工作目录 | `D:\AI\github\remote-control-ios`（`D:\AI\github\remote-control` 的 git worktree） |
| IPA | 每次 CI 上传名为 `remote-control-ios-unsigned` 的 artifact，本地下载归档在 `D:\AI\scratch\rc-ios-ipa` |

> `D:\AI\github\remote-control` 主目录里有和 iOS 无关的 Android 二维码改动，还没提交，不要动。

## 代码地图

```
crates/rc-ios/src/lib.rs          C 接口，包着 rc-android 的 Engine，一个进程一个引擎
apps/rc-ios/RcCore/include/       rc_core.h + module.modulemap（Swift 里 import RcCore）
apps/rc-ios/project.yml           XcodeGen 工程描述（工程文件不进 git）
apps/rc-ios/scripts/build-core.sh Rust 编出 build/RcCore.xcframework（真机和模拟器两个目标）
apps/rc-ios/RemoteControl/
  App/        入口；三层界面（设备列表 / 导播台 / 全屏）；只在 .background 暂停画面
  Core/       RcBridge（C 回调转主线程，视频帧和音频 PCM 走独立线程）、AudioPlayer、LanTargets、LocalNetworkProbe、NetworkMonitor、UpdateChecker
  State/      AppModel：会话、导播台、画质、音频开关、前后台、方向锁
  Video/      VideoPipeline：Annex B → AVSampleBufferDisplayLayer（导播台预览和全屏共用一个层，谁显示谁接过去）
  Hub/        导播台：HubView、窗口卡片和 Dock、预览
  Session/    RemoteScreenView（全部输入）、SessionView、工具栏、KeyBar、电脑键盘、粘滞修饰键、两个轮盘
  Devices/    设备列表、本地网络权限提示、添加连接码、设置（外观、首选中转、网络检测、更新检查）
  Logic/      纯逻辑，单元测试也编译这一层：手势状态机、导播台布局、修饰键、键盘布局、画质、JSON 模型、更新版本比较
apps/rc-ios/RemoteControlTests/   单元测试（RemoteControlLogicTests scheme，不需要宿主 App 和 Rust 库）
vendor/netdev/                    补丁版 netdev（见 PATCHES.md）
.github/workflows/ios.yml         iOS 的 CI（默认 macos-26-intel，可手动选 runner；固定 Rust 1.100.1 / XcodeGen 2.42.0）
```

**改接口时要同步改三处**：`crates/rc-ios/src/lib.rs`、`rc_core.h`、`RcBridge.swift`。`RcCallbacks` 在 Rust 和 C 两侧已有编译期大小断言，Rust 侧还有字段偏移单元测试，但新增或调整字段顺序时三处仍需保持一致。

## 怎么构建

**有 Mac 的话（需 Xcode 26 SDK，部署目标仍为 iOS 16）：**

```sh
apps/rc-ios/scripts/build-core.sh              # 正式构建要几分钟；自动按本机架构选模拟器切片，PROFILE=dev 会快一些
cd apps/rc-ios && xcodegen generate
open RemoteControl.xcodeproj                   # 在 Signing 里选你的 Team，然后运行
```

**没有 Mac 的话**：推到 GitHub 后从 Actions 下载 IPA，用 Sideloadly 或 AltStore 拿自己的 Apple ID 签名后装到设备上。免费账号签出的包 7 天后失效。设备上还要打开开发者模式，并信任对应的开发者证书。

## 下一步该做什么

1. **iPad 真机验证 0.4.4**：重点测只走中转回前台、浅色/深色外观切换（含从深色切回跟随系统）、外接键盘 Cmd+Tab/Space、草稿框拼音+修饰键、Pencil 手掌防误触、声音播放开关、窗口卡片双击进全屏自动缩放、以及 0.4.3 审查报告中标注需真机确认的 5 条运行时行为。
2. 根据真机结果继续打磨；如需与 `upstream/main` 新一轮协议（虚拟屏驱动、主机音量滑杆、CursorPos）对齐，待主机端正式发版后再同步引擎。

## 需要知道的坑

- **libc 版本锁**：libc 0.2.190 起只在 macOS 上提供 `RTM_*` 等路由常量，netwatch 在 iOS 上编不过。等 netwatch 或 libc 修好后，删掉 `crates/rc-ios/Cargo.toml` 里的锁定，执行 `cargo update -p libc`。
- **netdev 补丁**：升级 iroh 或 netwatch 时，要按 `vendor/netdev/PATCHES.md` 的说明重新打补丁。
- **局域网发现**：没有 multicast 权限，iOS 会丢掉广播包，所以现在是逐个单播扫网段，最多扫 /23。如果以后用付费账号申请到了这个权限，可以只发广播地址。
- **Network.framework** 必须链接（netwatch 用它监控网络路径）。不加的话链接时会报 `_nw_*` 符号缺失。
- **Windows 上的换行符**：这台机器上写出的文件可能是 CRLF，而仓库要求 LF。提交前用 `git show :文件 | grep -c $'\r'` 检查一下。
- **Swift 类型检查超时**：一长串数组 `+` 拼接会让编译器超时，要拆成多行。
- iOS 不允许 App 内自更新，所以 Android 的 `AppUpdater` 没有移植。
- **后台**：iOS 没有前台服务，进后台约 30 秒后会被挂起。引擎的 3 分钟计时在挂起期间可能不走，所以 `AppModel.didBecomeActive` 自己按实际时间判断，超过 3 分钟就断开。
- **共享引擎的文案写的是“手机”**：iPad 上由 `AppModel.forThisDevice` 换成“设备”；检测报告标题由 `rc_diagnose_network` 改成 iOS / iPadOS。
- 提交和 PR 都只署用户本人，不要加 Claude 共同作者行。
