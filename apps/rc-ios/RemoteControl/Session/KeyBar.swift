import SwiftUI

/// Shortcut keys, a draft box and the fold-out PC keyboard under the session toolbar, as on
/// Android (KeyBar.kt). Opening the bar does not bring up the system keyboard: 手机键盘 does,
/// or a tap in the draft box. Text is typed into the draft (so Chinese input methods can finish
/// composing) and sent on 发送 or Return; keys go out right away. Ctrl / Alt / Shift / Win are
/// sticky (see `KeyModifiers`).
///
/// The panel is one Liquid Glass surface (material before iOS 26). Everything on it uses
/// fills, never glass, so there is no glass on glass.
struct KeyBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var modifiers: KeyModifiers
    let onClose: () -> Void

    @State private var draft = ""
    @State private var pcKeyboardOpen = false
    @FocusState private var focused: Bool

    struct Key: Identifiable {
        let label: String
        let scan: Int
        var chord: Int? = nil
        var mod = false
        /// SF Symbol drawn instead of `label` where the symbol is clearer.
        var symbol: String? = nil
        /// What VoiceOver reads when `label` alone is unclear (symbols, abbreviations).
        var spoken: String? = nil

        var id: String { label }
    }

    // Key clusters, left to right. Each cluster is its own literal so the type checker
    // never sees one long chain.
    private static let escapeKeys: [Key] = [
        Key(label: "Esc", scan: Scan.esc, spoken: "Esc 键"),
        Key(label: "Tab", scan: Scan.tab, symbol: "arrow.right.to.line", spoken: "Tab 键"),
    ]
    private static let modifierKeys: [Key] = [
        Key(label: "Ctrl", scan: Scan.ctrl, mod: true),
        Key(label: "Alt", scan: Scan.alt, mod: true),
        Key(label: "Shift", scan: Scan.shift, mod: true, symbol: "shift", spoken: "Shift"),
        Key(label: "Win", scan: Scan.win, mod: true, spoken: "Win 键"),
    ]
    private static let arrowKeys: [Key] = [
        Key(label: "←", scan: Scan.left, symbol: "arrow.left", spoken: "左方向键"),
        Key(label: "↑", scan: Scan.up, symbol: "arrow.up", spoken: "上方向键"),
        Key(label: "↓", scan: Scan.down, symbol: "arrow.down", spoken: "下方向键"),
        Key(label: "→", scan: Scan.right, symbol: "arrow.right", spoken: "右方向键"),
    ]
    private static let pageKeys: [Key] = [
        Key(label: "Home", scan: Scan.home),
        Key(label: "End", scan: Scan.end),
        Key(label: "PgUp", scan: Scan.pgUp, spoken: "向上翻页"),
        Key(label: "PgDn", scan: Scan.pgDn, spoken: "向下翻页"),
    ]
    private static let editKeys: [Key] = [
        Key(label: "⌫", scan: Scan.backspace, symbol: "delete.left", spoken: "退格"),
        Key(label: "Del", scan: Scan.delete, spoken: "Delete 删除"),
        Key(label: "Enter", scan: Scan.enter, symbol: "return", spoken: "回车"),
    ]
    private static let shortcutKeys: [Key] = [
        Key(label: "复制", scan: 0x2E, chord: Scan.ctrl),
        Key(label: "粘贴", scan: 0x2F, chord: Scan.ctrl),
        Key(label: "撤销", scan: 0x2C, chord: Scan.ctrl),
        Key(label: "全选", scan: 0x1E, chord: Scan.ctrl),
    ]
    private static let functionKeys: [Key] = (1...12).map { n in
        Key(label: "F\(n)", scan: Scan.f(n))
    }
    private static let clusters: [[Key]] = [
        shortcutKeys, escapeKeys, modifierKeys, arrowKeys, pageKeys, editKeys, functionKeys,
    ]

    /// Panel padding: panel radius minus inner radius, so the field and keys read concentric.
    private static let panelPadding: CGFloat = Theme.Radius.panel - Theme.Radius.inner
    /// Label height inside the bordered 发送 button; with the style's own insets the
    /// button comes out about 44 pt tall, level with the draft field.
    private static let sendLabelMinHeight: CGFloat = 30
    /// Height of the hairline between key clusters, a little shorter than a key cap.
    private static let separatorHeight: CGFloat = 24

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                if pcKeyboardOpen {
                    keyRow
                } else {
                    draftField
                    sendButtons
                }
                toggleButtons
            }
            if pcKeyboardOpen {
                PcKeyboardView(modifiers: modifiers) { scan in tapKey(scan) }
                    .transition(.opacity)
            } else {
                keyRow
            }
        }
        .padding(Self.panelPadding)
        .frame(maxWidth: Theme.Size.panelMaxWidth)
        .floatingGlass(in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .environment(\.colorScheme, .dark)
        .animation(Theme.Motion.quick, value: pcKeyboardOpen)
        .onDisappear { focused = false }
    }

    private var draftField: some View {
        TextField("输入文字，回车发送", text: $draft)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($focused)
            .submitLabel(.send)
            .onSubmit { submitFromKeyboard() }
            .onChange(of: draft) { text in
                // With a modifier held, typed characters are keys: Ctrl + "c" is the real Ctrl+C.
                if modifiers.anyActive && !text.isEmpty {
                    draft = ""
                    sendAsKeys(text)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minHeight: Theme.Size.hit)
            .background(
                Theme.Colors.onGlassFill,
                in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                    .strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
            }
    }

    private var sendButtons: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: sendTyped) {
                Text("发送")
                    .bold()
                    .frame(minHeight: Self.sendLabelMinHeight)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: Theme.Radius.inner))
            .disabled(draft.isEmpty)

            Button(action: sendWithEnter) {
                Label("发送并回车", systemImage: "return")
                    .labelStyle(.iconOnly)
                    .font(Font.body.bold())
                    .frame(width: Theme.Size.hit, height: Theme.Size.hit)
                    .background(
                        Theme.Colors.onGlassFill,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("草稿为空时直接发送回车键")
        }
    }

    private var toggleButtons: some View {
        HStack(spacing: Theme.Spacing.s) {
            toggleButton(
                "手机键盘",
                systemImage: focused ? "keyboard.chevron.compact.down" : "keyboard",
                on: focused && !pcKeyboardOpen,
                action: togglePhoneKeyboard
            )
            toggleButton(
                "电脑键盘",
                systemImage: pcKeyboardOpen ? "chevron.up" : "chevron.down",
                on: pcKeyboardOpen,
                action: togglePcKeyboard
            )
            Button(action: close) {
                Label("收起键盘", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(Font.body.bold())
                    .frame(width: Theme.Size.hit, height: Theme.Size.hit)
                    .background(Theme.Colors.onGlassFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
    }

    private func toggleButton(_ title: String, systemImage: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(Font.body.weight(.semibold))
                .foregroundStyle(on ? Color.accentColor : Color.primary)
                .frame(width: Theme.Size.hit, height: Theme.Size.hit)
                .background(
                    on ? Color.accentColor.opacity(0.25) : Theme.Colors.onGlassFill,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var keyRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(Self.clusters.indices, id: \.self) { index in
                    if index > 0 {
                        clusterSeparator
                    }
                    HStack(spacing: Theme.Spacing.xs) {
                        ForEach(Self.clusters[index]) { key in
                            KeyCap(key: key, state: key.mod ? modifiers.state(key.scan) : .off) { tap(key) }
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    /// Hairline between key clusters.
    private var clusterSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.22))
            .frame(width: 1, height: Self.separatorHeight)
            .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func togglePhoneKeyboard() {
        if focused && !pcKeyboardOpen {
            focused = false
        } else {
            pcKeyboardOpen = false
            focused = true
        }
    }

    private func togglePcKeyboard() {
        pcKeyboardOpen.toggle()
        if pcKeyboardOpen { focused = false }
    }

    private func close() {
        focused = false
        onClose()
    }

    private func tap(_ k: Key) {
        if k.mod {
            modifiers.toggle(k.scan)
            return
        }
        if k.scan == Scan.backspace && !draft.isEmpty {
            draft.removeLast()
            return
        }
        if let c = k.chord {
            model.chord([c], k.scan)
            modifiers.releaseArmed()
        } else {
            tapKey(k.scan)
        }
    }

    /// One key with the held modifiers; armed ones come up afterwards.
    private func tapKey(_ scan: Int) {
        model.tapKey(scan)
        modifiers.releaseArmed()
    }

    private func sendAsKeys(_ text: String) {
        for ch in text {
            let s = Scan.forChar(ch)
            if s != 0 { model.tapKey(s) } else { model.sendText(String(ch)) }
        }
        modifiers.releaseArmed()
    }

    private func sendTyped() {
        sendDraft(withEnter: false)
    }

    private func sendWithEnter() {
        if draft.isEmpty {
            tapKey(Scan.enter)
        } else {
            sendDraft(withEnter: true)
        }
    }

    /// Return on the system keyboard: send the draft, or a plain Enter when it is empty. The
    /// keyboard stays up for the next line.
    private func submitFromKeyboard() {
        if draft.isEmpty {
            tapKey(Scan.enter)
        } else {
            sendDraft(withEnter: false)
        }
        focused = true
    }

    private func sendDraft(withEnter: Bool) {
        let text = draft
        draft = ""
        // Newlines and tabs go as real Enter / Tab keys, everything else as text.
        var run = ""
        for ch in text {
            let key = ch == "\n" ? Scan.enter : ch == "\t" ? Scan.tab : 0
            if key == 0 {
                run.append(ch)
            } else {
                model.sendText(run)
                run = ""
                model.tapKey(key)
            }
        }
        model.sendText(run)
        if withEnter { model.tapKey(Scan.enter) }
        modifiers.releaseArmed()
    }
}
