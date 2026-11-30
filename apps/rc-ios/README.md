# Remote Control for iOS / iPadOS

A controller app for iPhone and iPad, ported from the Android app (`apps/rc-android`). It
controls a Windows PC running `remote-control.exe`; the phone or tablet is only the controller.

The network engine is the same Rust code as on Android: `crates/rc-ios` puts a C ABI over the
engine in `crates/rc-android` (LAN discovery, `rc/meet/1` handshake, QUIC session, input). The UI
is SwiftUI + UIKit, video is decoded by VideoToolbox through `AVSampleBufferDisplayLayer`.
To the host the app looks like the Android controller, so existing PCs need no update.

## What works (0.4.0, on the v0.5.6 engine)

- Computer list: LAN computers show up by themselves; `rc1…` connection codes and `rcr1…`
  relay codes can be pasted; remember / agree / refuse / forget, retry (including `unreachable`
  and live direct-upgrade status).
- Hub after connecting: live desktop preview, cards for the PC's running windows with
  thumbnails and app icons, a dock that floats one app's windows to the top, monitor switch,
  floating remember-request banner, and double-tap back guard while connected. Tap a card to
  bring the window to the front, tap it again for fullscreen.
- Fullscreen desktop with H.264 / HEVC hardware decode, auto-dimming toolbar with zoom scale
  badge (`2.0×`), connection info, picture presets (resolution / frame rate / bitrate cap),
  monitor picker, relay-only switch, fps / latency badge, rotation lock.
- Touch input with the Android gesture state machines (`Logic/TouchGestureLogic.swift`):
  laptop-style trackpad (double click, tap-and-drag, long press = right click, two-finger
  scroll) and direct touch (tap, immediate drag, two-finger scroll). When the host reports a
  virtual display, direct mode passes up to 10 fingers through as Windows touch, as on Android
  (neither app has a control that starts one). Pinch zoom, the bottom-left pan wheel while
  zoomed, the bottom-right scroll wheel.
- Key bar with UIKit draft box (works with Chinese input methods, forwards Backspace to the PC
  when empty), shortcut keys, the full PC keyboard, sticky Ctrl / Alt / Shift / Win (double tap
  locks), and automatic viewport lift to keep the typing focus above the soft keyboard. The
  system keyboard only comes up on request.
- Settings: device name, primary self-hosted relay, collapsible read-only network check with a
  copyable report, and manual check for newer `ios-v*` releases on GitHub.
- In the background the host pauses the picture. iOS gives an app about 30 s before it is
  suspended; coming back within 3 minutes resumes the session, after that it ends.
- iPad extras: hardware keyboard keys go straight to the PC, the Magic Keyboard trackpad or a
  mouse drives the PC pointer (clicks, right click, two-finger scroll), Apple Pencil is sent as a
  pen with pressure, tilt, and double-tap eraser toggle.

The Android app does not play the PC's sound either, so iOS has no audio yet. Sideloaded iOS
builds cannot self-install IPAs, so the update check opens the GitHub Release page in Safari.

## LAN discovery on iOS

iOS drops UDP broadcasts unless the app holds the multicast entitlement, which Apple grants on
request to paid developer accounts. The app therefore also sends the discovery query to every
host of its Wi-Fi subnet (up to /23), which only needs the local network permission. On first
launch iOS asks for that permission; without it only connection codes work.

## Build

Needs macOS with Xcode 16, [rustup](https://rustup.rs) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
apps/rc-ios/scripts/build-core.sh          # Rust engine -> apps/rc-ios/build/RcCore.xcframework
cd apps/rc-ios && xcodegen generate        # -> RemoteControl.xcodeproj
open RemoteControl.xcodeproj               # pick your team under Signing, then run
```

The `iOS` GitHub Actions workflow does the same, runs the logic tests on a simulator and
uploads an unsigned `remote-control.ipa` as the `remote-control-ios-unsigned` artifact.

## Installing without a Mac

The unsigned IPA has to be signed before iOS installs it. With a free Apple ID, tools such as
Sideloadly or AltStore (Windows or macOS) sign it with that ID and install it over USB; the
signature then lasts 7 days and has to be renewed. A paid Apple Developer account removes the
7-day limit and allows TestFlight.
