# iOS 控制端交接说明

写给接手 `apps/rc-ios` 的开发者。开发过程和每个决定的原因见 [DEVLOG.md](DEVLOG.md)。

## 一句话现状

0.3.0 在上游 v0.5.5 的引擎上，把 Android 端的功能都移植过来了：导播台（桌面预览、窗口卡片、Dock）、窗口聚焦、虚拟显示器状态（和 Android 一样只跟随电脑端，两端都没有开启它的按钮）、画质档位、完整电脑键盘、首选中转、网络检测，以及 v0.5.5 新的手势状态机。CI 能编译、跑 Rust 和 Swift 单元测试并产出未签名 IPA。**0.2.0 和 0.3.0 都还没在 iPad 上测过**（0.1.0 测过）。Android 本身不播放电脑的声音，所以 iOS 也没有声音。

| 项目 | 位置 |
|---|---|
| 分支 | `ios-v0.5.5`（`feat/ios` 合并上游 `ddb5538` 后继续开发），只推到了 `Leonhart999/remote-control` |
| 上游 PR | PR #2（`feat/ios` → upstream main）仍开着；`ios-v0.5.5` 快进进 `feat/ios` 后 PR 会一起更新 |
| 本地工作目录 | `D:\AI\github\remote-control-ios`（`D:\AI\github\remote-control` 的 git worktree） |
| IPA | 每次 CI 都会上传名为 `remote-control-ios-unsigned` 的 artifact |

> `D:\AI\github\remote-control` 主目录里有和 iOS 无关的 Android 二维码改动，还没提交，不要动。

## 代码地图

```
crates/rc-ios/src/lib.rs          C 接口，包着 rc-android 的 Engine，一个进程一个引擎
apps/rc-ios/RcCore/include/       rc_core.h + module.modulemap（Swift 里 import RcCore）
apps/rc-ios/project.yml           XcodeGen 工程描述（工程文件不进 git）
apps/rc-ios/scripts/build-core.sh Rust 编出 build/RcCore.xcframework（真机和模拟器两个目标）
apps/rc-ios/RemoteControl/
  App/        入口；三层界面（设备列表 / 导播台 / 全屏）；只在 .background 暂停画面
  Core/       RcBridge（C 回调先转主线程，视频帧不经主线程）、LanTargets、NetworkMonitor（网络切换、检测用的本机信息）
  State/      AppModel：会话、导播台、画质、前后台、方向锁
  Video/      VideoPipeline：Annex B → AVSampleBufferDisplayLayer（导播台预览和全屏共用一个层，谁显示谁接过去）
  Hub/        导播台：HubView、窗口卡片和 Dock、预览
  Session/    RemoteScreenView（全部输入）、SessionView、工具栏、KeyBar、电脑键盘、粘滞修饰键、两个轮盘
  Devices/    设备列表、添加连接码、设置（首选中转、网络检测）
  Logic/      纯逻辑，单元测试也编译这一层：手势状态机、导播台布局、修饰键、键盘布局、画质、JSON 模型
apps/rc-ios/RemoteControlTests/   单元测试，不需要宿主 App，也不需要 Rust 库
vendor/netdev/                    补丁版 netdev（见 PATCHES.md）
.github/workflows/ios.yml         iOS 的 CI（先跑 cargo test -p rc-ios）
```

**改接口时要同步改三处**：`crates/rc-ios/src/lib.rs`、`rc_core.h`、`RcBridge.swift`。Rust 和 C 之间的结构体是按字段顺序对上的（`#[repr(C)]`），编译器不会检查两边是否一致，三处的字段顺序必须完全相同。

## 怎么构建

**有 Mac 的话：**

```sh
apps/rc-ios/scripts/build-core.sh              # 正式构建要几分钟；PROFILE=dev 会快一些
cd apps/rc-ios && xcodegen generate
open RemoteControl.xcodeproj                   # 在 Signing 里选你的 Team，然后运行
```

**没有 Mac 的话**：推到 GitHub 后从 Actions 下载 IPA，用 Sideloadly 或 AltStore 拿自己的 Apple ID 签名后装到设备上。免费账号签出的包 7 天后失效。设备上还要打开开发者模式，并信任对应的开发者证书。

## 下一步该做什么

1. **iPad 真机验证 0.3.0**：导播台（预览、窗口卡片、Dock、点两次进全屏）、新手势（双击、点按后拖动、长按右键、双指滚动）、电脑键盘和修饰键锁定、画质档位、首选中转、网络检测、切到后台 30 秒内和 3 分钟后回来、横竖屏锁定、虚拟显示器下的多指触控。
2. 根据真机结果修 bug。
3. 把 `ios-v0.5.5` 快进进 `feat/ios`，更新上游 PR #2；PR 描述里说明 libc 锁定、`vendor/netdev`、`rc-android` 里 `engine`/`session`/`doctor` 三个模块改成 `pub`。
4. 声音：Android 端也没有（`session.rs` 发 `AudioCfg::default()` 并丢掉音频包）。要做的话得先在共享引擎里加音频回调，再用 AudioToolbox 解 Opus。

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
