import CoreGraphics
import XCTest

/// Logic ported from the Android app in v0.3.0: hub layout, sticky modifiers, quality presets,
/// window and relay JSON, the network check payload and the PC keyboard rows.
final class ParityLogicTests: XCTestCase {
    // MARK: HubLayout

    func testHubLayoutPicksSideBySideOnWideTablet() {
        // iPad landscape content area, 16:9 desktop.
        let r = HubLayout.compute(w: 1180, h: 760, pcRatio: 16.0 / 9.0)
        XCTAssertTrue(r.sideBySide)
        XCTAssertEqual(r.tv.minX, 0)
        XCTAssertLessThanOrEqual(r.tv.maxX + HubLayout.gap, r.list.minX + 0.001)
        XCTAssertGreaterThanOrEqual(r.list.width, HubLayout.cardMinW)
        XCTAssertGreaterThanOrEqual(r.columns, 1)
    }

    func testHubLayoutStacksOnPortraitPhone() {
        let r = HubLayout.compute(w: 362, h: 700, pcRatio: 16.0 / 9.0)
        XCTAssertFalse(r.sideBySide)
        XCTAssertEqual(r.tv.width, 362)
        XCTAssertEqual(r.list.minY, r.tv.height + HubLayout.gap, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(r.columns, 2)
    }

    func testHubLayoutForceSideKeepsDecision() {
        let r = HubLayout.compute(w: 362, h: 700, pcRatio: 16.0 / 9.0, forceSide: true)
        XCTAssertTrue(r.sideBySide)
    }

    func testHubColumnsStayWithinCardWidths() {
        XCTAssertEqual(HubLayout.columns(for: 150), 1)
        XCTAssertEqual(HubLayout.columns(for: 314), 2)
        XCTAssertLessThanOrEqual(HubLayout.columns(for: 5000), 5)
    }

    func testHubLayoutSurvivesBadRatio() {
        let r = HubLayout.compute(w: 800, h: 600, pcRatio: .nan)
        XCTAssertTrue(r.tv.width.isFinite)
        XCTAssertTrue(r.tv.height.isFinite)
    }

    // MARK: ModifierLatch

    func testModifierTapArmsAndNextKeyReleases() {
        var latch = ModifierLatch()
        XCTAssertEqual(latch.toggle(Scan.ctrl, nowMs: 1000), [ModifierLatch.KeyEvent(scan: Scan.ctrl, down: true)])
        XCTAssertEqual(latch.state(Scan.ctrl), .armed)
        XCTAssertEqual(latch.releaseArmed(), [ModifierLatch.KeyEvent(scan: Scan.ctrl, down: false)])
        XCTAssertEqual(latch.state(Scan.ctrl), .off)
        XCTAssertTrue(latch.releaseArmed().isEmpty)
    }

    func testModifierDoubleTapLocksUntilTappedAgain() {
        var latch = ModifierLatch()
        _ = latch.toggle(Scan.shift, nowMs: 1000)
        XCTAssertTrue(latch.toggle(Scan.shift, nowMs: 1200).isEmpty)
        XCTAssertEqual(latch.state(Scan.shift), .locked)
        XCTAssertTrue(latch.releaseArmed().isEmpty, "a locked modifier survives a key")
        XCTAssertTrue(latch.shiftActive)
        XCTAssertEqual(latch.toggle(Scan.shift, nowMs: 5000), [ModifierLatch.KeyEvent(scan: Scan.shift, down: false)])
        XCTAssertEqual(latch.state(Scan.shift), .off)
    }

    func testModifierSlowSecondTapReleases() {
        var latch = ModifierLatch()
        _ = latch.toggle(Scan.alt, nowMs: 1000)
        XCTAssertEqual(latch.toggle(Scan.alt, nowMs: 1500), [ModifierLatch.KeyEvent(scan: Scan.alt, down: false)])
        XCTAssertEqual(latch.state(Scan.alt), .off)
    }

    func testModifierReleaseAllLiftsLockedToo() {
        var latch = ModifierLatch()
        _ = latch.toggle(Scan.ctrl, nowMs: 0)
        _ = latch.toggle(Scan.ctrl, nowMs: 100)
        _ = latch.toggle(Scan.alt, nowMs: 200)
        let up = latch.releaseAll()
        XCTAssertEqual(up.count, 2)
        XCTAssertTrue(up.allSatisfy { !$0.down })
        XCTAssertFalse(latch.anyActive)
    }

    func testShortcutKeepsHeldModifier() {
        var latch = ModifierLatch()
        XCTAssertTrue(latch.shortcutNeedsModifier(Scan.ctrl))
        _ = latch.toggle(Scan.ctrl, nowMs: 0)
        _ = latch.toggle(Scan.ctrl, nowMs: 100)
        XCTAssertEqual(latch.state(Scan.ctrl), .locked)
        XCTAssertFalse(latch.shortcutNeedsModifier(Scan.ctrl), "a locked Ctrl must not be pressed and lifted again")
        XCTAssertTrue(latch.releaseArmed().isEmpty)
        XCTAssertEqual(latch.state(Scan.ctrl), .locked)
    }

    func testOnlyNewlyTypedCharactersBecomeKeys() {
        // "a" sat in the draft, Ctrl was armed, then "x" was typed: only Ctrl+X goes out.
        XCTAssertEqual(ModifierLatch.appended(old: "a", new: "ax"), "x")
        XCTAssertEqual(ModifierLatch.appended(old: "", new: "c"), "c")
        XCTAssertNil(ModifierLatch.appended(old: "ab", new: "a"), "a deletion sends nothing")
        XCTAssertNil(ModifierLatch.appended(old: "ab", new: "xab"), "an edit before the end sends nothing")
        XCTAssertNil(ModifierLatch.appended(old: "ab", new: "ab"))
    }

    // MARK: QualityPrefs

    func testQualityAutoAsksNativeUpTo4K() {
        let r = QualityPrefs().hostRequest
        XCTAssertEqual(r, QualityPrefs.HostRequest(fitW: 3840, fitH: 2160, shortSide: 0, fps: 60, kbps: 0, autoFps: true))
    }

    func testQualityPresetsMapLikeAndroid() {
        var q = QualityPrefs()
        q.resPreset = 1080
        q.fpsPreset = 120
        q.mbpsPreset = 20
        XCTAssertEqual(q.hostRequest, QualityPrefs.HostRequest(fitW: 0, fitH: 0, shortSide: 1080, fps: 120, kbps: 20000, autoFps: false))
        q.resPreset = 1
        XCTAssertEqual(q.hostRequest.fitW, 0)
        XCTAssertEqual(q.hostRequest.shortSide, 0)
    }

    func testQualitySanitizeDropsUnknownValues() {
        let q = QualityPrefs(resPreset: 999, fpsPreset: 75, mbpsPreset: 15).sanitized()
        XCTAssertEqual(q, QualityPrefs())
    }

    func testHubPreviewPreset() {
        XCTAssertEqual(QualityPrefs.hubPreview.shortSide, 720)
        XCTAssertEqual(QualityPrefs.hubPreview.fps, 15)
        XCTAssertEqual(QualityPrefs.hubPreview.kbps, 1500)
    }

    // MARK: JSON

    func testDecodesWindowsAndClampsBounds() throws {
        let json = #"[{"hwnd":131234,"app_key":"code","app_name":"Code","title":"main.rs - Visual Studio Code","monitor":1,"minimized":true,"rx":-0.2,"ry":0.1,"rw":1.5,"rh":0.5}]"#
        let list = try JSONDecoder().decode([RunningWindowItem].self, from: Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        let w = list[0]
        XCTAssertEqual(w.hwnd, 131234)
        XCTAssertEqual(w.monitor, 1)
        XCTAssertTrue(w.minimized)
        XCTAssertEqual(w.rx, 0)
        XCTAssertEqual(w.rw, 1)
        XCTAssertTrue(w.hasBounds)
    }

    func testCleanSubtitleDropsAppSuffix() {
        XCTAssertEqual(RunningWindowItem.cleanSubtitle(title: "main.rs - Visual Studio Code", appName: "Code"), "main.rs")
        XCTAssertEqual(RunningWindowItem.cleanSubtitle(title: "Report.docx - Word", appName: "Word"), "Report.docx")
        XCTAssertEqual(RunningWindowItem.cleanSubtitle(title: "Word", appName: "word"), "")
        XCTAssertEqual(RunningWindowItem.cleanSubtitle(title: "", appName: "Word"), "")
    }

    func testDevicesPayloadReadsOwnRelays() throws {
        let json = #"{"device_id":"ab","own_relay_count":2,"own_relays":[{"url":"https://a.example:7843","host":"a.example","primary":true},{"url":"https://b.example:7843","host":"b.example","primary":false}],"devices":[]}"#
        let p = try JSONDecoder().decode(DevicesPayload.self, from: Data(json.utf8))
        XCTAssertEqual(p.ownRelays.count, 2)
        XCTAssertTrue(p.ownRelays[0].primary)
        XCTAssertEqual(p.ownRelays[1].host, "b.example")
    }

    func testDevicesPayloadWithoutOwnRelays() throws {
        let p = try JSONDecoder().decode(DevicesPayload.self, from: Data(#"{"device_id":"ab","devices":[]}"#.utf8))
        XCTAssertTrue(p.ownRelays.isEmpty)
    }

    func testNetEnvUsesEngineFieldNames() throws {
        let env = NetEnvInfo(
            transport: "wifi",
            hasVpn: false,
            hasInternet: true,
            localV4: ["192.168.1.5"],
            localV6: [],
            deviceModel: "iPad13,4",
            osVersion: "26.1",
            appVersion: "0.3.0"
        )
        let data = try JSONEncoder().encode(env)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["transport"] as? String, "wifi")
        XCTAssertEqual(obj["has_internet"] as? Bool, true)
        XCTAssertEqual(obj["local_v4"] as? [String], ["192.168.1.5"])
        XCTAssertEqual(obj["android_version"] as? String, "26.1")
        XCTAssertEqual(obj["device_model"] as? String, "iPad13,4")
    }

    func testDecodesNetworkReport() throws {
        let json = #"{"ok":true,"level":"warn","summary":"可用，但有注意项","elapsed_ms":3120,"checks":[{"id":"ipv6","level":"warn","title":"IPv6","value":"无","detail":""}],"plain_text":"report"}"#
        let r = try JSONDecoder().decode(NetworkCheckReport.self, from: Data(json.utf8))
        XCTAssertEqual(r.level, .warn)
        XCTAssertEqual(r.elapsedMs, 3120)
        XCTAssertEqual(r.checks.first?.id, "ipv6")
        XCTAssertEqual(r.plainText, "report")
    }

    // MARK: PC keyboard

    func testPcKeyboardRowsMatchAndroid() {
        let rows = PcKeyboardLayout.rows
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows[0].count, 14) // Esc, F1…F12, Del
        XCTAssertEqual(rows[1].first?.label(shifted: true), "~")
        XCTAssertEqual(rows[1][1].label(shifted: true), "!")
        XCTAssertEqual(rows[1][10].label(shifted: true), ")")
        XCTAssertEqual(rows[1][10].scan, 0x0B) // "0"
        let modifiers = rows.joined().filter(\.modifier).map(\.scan)
        XCTAssertEqual(Set(modifiers), Set([Scan.shift, Scan.ctrl, Scan.win, Scan.alt]))
        XCTAssertTrue(rows[5].contains { $0.scan == Scan.space })
    }
}
