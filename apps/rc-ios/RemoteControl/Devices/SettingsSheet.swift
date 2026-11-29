import SwiftUI

/// Device name, connection preferences, primary relay, network check and app info.
struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saved = false

    private var relayOnlyBinding: Binding<Bool> {
        Binding(get: { model.relayOnly }, set: { model.setRelayOnly($0) })
    }

    private var touchModeBinding: Binding<TouchMode> {
        Binding(get: { model.defaultTouchMode }, set: { model.setDefaultTouchMode($0) })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        TextField(model.modelName, text: $name)
                            .multilineTextAlignment(.trailing)
                            .onSubmit(save)
                            .submitLabel(.done)
                    } label: {
                        Label("设备名称", systemImage: "ipad.and.iphone")
                    }
                } footer: {
                    Text(saved ? "✓ 已保存" : "电脑上看到的这台设备的名称，留空则使用设备型号")
                }

                Section("连接") {
                    Toggle(isOn: relayOnlyBinding) {
                        Label("只走中转", systemImage: "arrow.triangle.branch")
                    }
                    Picker(selection: touchModeBinding) {
                        Text("触控板").tag(TouchMode.trackpad)
                        Text("直触").tag(TouchMode.direct)
                    } label: {
                        Label("默认触控模式", systemImage: "hand.point.up.left")
                    }
                }

                if !model.ownRelays.isEmpty {
                    primaryRelaySection
                }

                NetworkCheckSection(model: model)

                Section("关于") {
                    LabeledContent {
                        Text(Self.version)
                    } label: {
                        Label("版本", systemImage: "info.circle")
                    }
                    if !model.localDeviceId.isEmpty {
                        LabeledContent {
                            Text(String(model.localDeviceId.prefix(10)))
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        } label: {
                            Label("本机 ID", systemImage: "number")
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: saveAndClose)
                }
            }
            .onAppear { name = model.customName }
        }
    }

    /// One row per self-hosted relay plus 不设首选; the checked row is the current choice.
    private var primaryRelaySection: some View {
        let none = !model.ownRelays.contains { $0.primary }
        return Section {
            choiceRow("不设首选（自动）", selected: none) {
                if !none { model.setPrimaryRelay("") }
            }
            ForEach(model.ownRelays) { relay in
                choiceRow(relay.host.isEmpty ? relay.url : relay.host, selected: relay.primary) {
                    if !relay.primary { model.setPrimaryRelay(relay.url) }
                }
            }
        } header: {
            Text("首选中转")
        } footer: {
            Text(none ? "每次连接自动选最快的自建中转，变慢时中途换" : "走中转时固定走首选；它不可用时自动换到别的中转，恢复后再换回")
        }
    }

    private func choiceRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        model.setDeviceName(name)
        saved = true
    }

    private func saveAndClose() {
        save()
        dismiss()
    }

    private static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// Read-only network check (IPv6, NAT, relays), with a copyable report.
struct NetworkCheckSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section {
            HStack(spacing: Theme.Spacing.m) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("网络检测")
                        Text(statusLine)
                            .font(.footnote)
                            .foregroundStyle(statusColor)
                    }
                } icon: {
                    Image(systemName: "stethoscope")
                }
                Spacer(minLength: 0)
                actions
            }
            if case .done(let report) = model.networkCheck {
                ForEach(report.checks) { item in
                    checkRow(item)
                }
            }
        } header: {
            Text("网络")
        } footer: {
            Text("仅作只读检测，不会修改这台设备的网络设置；连不上或延迟高时可复制报告排查")
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.networkCheck {
        case .idle:
            Button("开始检测", action: model.runNetworkCheck)
                .buttonStyle(.bordered)
        case .running:
            ProgressView()
        case .done:
            HStack(spacing: Theme.Spacing.s) {
                Button("复制报告", action: model.copyNetworkReport)
                    .buttonStyle(.bordered)
                Button("重测", action: model.runNetworkCheck)
                    .buttonStyle(.bordered)
            }
        case .failed:
            Button("重试", action: model.runNetworkCheck)
                .buttonStyle(.bordered)
        }
    }

    private var statusLine: String {
        switch model.networkCheck {
        case .idle: return "检测当前网络、IPv6、NAT 与中转连通性"
        case .running: return "正在检测，约 3~5 秒…"
        case .done(let report):
            let sec = String(format: "%.1f", Double(report.elapsedMs) / 1000)
            return "\(report.summary) · \(sec)s"
        case .failed(let message): return "检测失败：\(message)"
        }
    }

    private var statusColor: Color {
        switch model.networkCheck {
        case .done(let report): return Self.color(report.level)
        case .failed: return .red
        default: return .secondary
        }
    }

    private func checkRow(_ item: NetworkCheckItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: Self.symbol(item.level))
                    .foregroundStyle(Self.color(item.level))
                    .accessibilityLabel(Self.levelName(item.level))
                Text(item.title)
                Spacer(minLength: Theme.Spacing.s)
                Text(item.value)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func color(_ level: NetworkCheckLevel) -> Color {
        switch level {
        case .ok: return .green
        case .info: return .secondary
        case .warn: return .orange
        case .error: return .red
        }
    }

    static func symbol(_ level: NetworkCheckLevel) -> String {
        switch level {
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    static func levelName(_ level: NetworkCheckLevel) -> String {
        switch level {
        case .ok: return "正常"
        case .info: return "信息"
        case .warn: return "注意"
        case .error: return "异常"
        }
    }
}
