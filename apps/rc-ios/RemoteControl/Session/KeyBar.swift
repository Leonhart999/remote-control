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
    /// The draft as it was before the last edit, to tell what was just typed.
    @State private var draftBefore = ""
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
        Key(label: "Ctrl", scan: Scan.ctrl, mod: true, spoken: "Ctrl 键"),
        Key(label: "Alt", scan: Scan.alt, mod: true, spoken: "Alt 键"),
        Key(label: "Shift", scan: Scan.shift, mod: true, symbol: "shift", spoken: "Shift 键"),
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
        TextField("输入文字发送到电脑", text: $draft)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($focused)
            .accessibilityLabel("文字输入框")
            .accessibilityHint("输入后点发送；按住修饰键时输入的字符直接作为组合键发出")
            .submitLabel(.send)
            .onSubmit { submitFromKeyboard() }
            .onChange(of: draft) { text in
                // With a modifier held, the characters just typed are keys: Ctrl + "c" is the
                // real Ctrl+C. Text already in the draft is never sent that way.
                if modifiers.anyActive, let typed = ModifierLatch.appended(old: draftBefore, new: text) {
                    draft = draftBefore
                    sendAsKeys(typed)
                    return
                }
                draftBefore = text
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
            .accessibilityHint("只发文字，不按回车")

            Button(action: sendWithEnter) {
                Label(draft.isEmpty ? "发送回车" : "发送并回车", systemImage: "return")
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
            .accessibilityHint(draft.isEmpty ? "直接向电脑发送回车键" : "发送输入框里的文字，再按回车")
        }
    }

    private var toggleButtons: some View {
        HStack(spacing: Theme.Spacing.s) {
            toggleButton(
                "系统键盘",
                systemImage: focused ? "keyboard.chevron.compact.down" : "keyboard",
                on: focused && !pcKeyboardOpen,
                hint: focused ? "收起系统键盘" : "弹出系统键盘打字",
                action: togglePhoneKeyboard
            )
            pcKeyboardButton
            Button(action: close) {
                Label("关闭键盘栏", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(Font.body.bold())
                    .frame(width: Theme.Size.hit, height: Theme.Size.hit)
                    .background(Theme.Colors.onGlassFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("收起整个键盘栏，松开按住的修饰键")
        }
    }

    /// Named, not just an arrow, so the full keyboard is easy to find; the name drops in narrow windows.
    private var pcKeyboardButton: some View {
        Button(action: togglePcKeyboard) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Text("电脑键盘")
                    Image(systemName: pcKeyboardOpen ? "chevron.up" : "chevron.down")
                }
                .padding(.horizontal, Theme.Spacing.m)
                Text("PC")
                    .padding(.horizontal, Theme.Spacing.s)
            }
            .font(Font.subheadline.weight(.semibold))
            .foregroundStyle(pcKeyboardOpen ? Color.accentColor : Color.primary)
            .frame(minWidth: Theme.Size.hit, minHeight: Theme.Size.hit)
            .background(
                pcKeyboardOpen ? Color.accentColor.opacity(0.25) : Theme.Colors.onGlassFill,
                in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("电脑键盘")
        .accessibilityValue(pcKeyboardOpen ? "已展开" : "已收起")
        .accessibilityHint(pcKeyboardOpen ? "收起电脑键盘，回到输入框" : "展开完整电脑键盘，含字母、F 键和修饰键")
        .accessibilityAddTraits(pcKeyboardOpen ? .isSelected : [])
    }

    private func toggleButton(
        _ title: String,
        systemImage: String,
        on: Bool,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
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
        .accessibilityValue(on ? "已弹出" : "已收起")
        .accessibilityHint(hint)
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
            draftBefore = draft
            return
        }
        if let c = k.chord {
            if modifiers.latch.shortcutNeedsModifier(c) {
                model.chord([c], k.scan)
            } else {
                // Ctrl is already down on the computer: a chord would lift it under the latch.
                model.tapKey(k.scan)
            }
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
        draftBefore = ""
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
