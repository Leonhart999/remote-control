import SwiftUI

/// One key on the key bar. It sits on the glass panel, so it is a solid fill, never glass.
/// An armed modifier gets the accent fill; a locked one a stronger accent and bold text.
struct KeyCap: View {
    let key: KeyBar.Key
    let state: ModifierState
    let action: () -> Void

    /// Key cap corner radius; reads concentric inside the panel's inner radius.
    static let radius: CGFloat = 10

    var body: some View {
        Button(action: action) {
            face
                .font(capFont)
                .frame(minWidth: Theme.Size.hit, minHeight: Theme.Size.hit)
                .padding(.horizontal, Theme.Spacing.s)
                .background(KeyCap.fill(state), in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key.spoken ?? key.label)
        .accessibilityHint(key.mod ? KeyCap.modifierHint : "")
        .accessibilityValue(key.mod ? KeyCap.stateName(state) : "")
        .accessibilityAddTraits(state != .off ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    @ViewBuilder
    private var face: some View {
        if let symbol = key.symbol {
            Image(systemName: symbol)
        } else {
            Text(key.label)
        }
    }

    private var capFont: Font {
        state != .off ? Font.subheadline.bold() : Font.subheadline.weight(.medium)
    }

    static func fill(_ state: ModifierState) -> Color {
        switch state {
        case .off: return Theme.Colors.onGlassFill
        case .armed: return Theme.Colors.onGlassActive
        case .locked: return Color.accentColor.opacity(0.9)
        }
    }

    static let modifierHint = "按一下按住到下一个键，快速按两下锁定，再按一下松开"

    static func stateName(_ state: ModifierState) -> String {
        switch state {
        case .off: return "未按下"
        case .armed: return "按住到下一个键"
        case .locked: return "已锁定"
        }
    }
}
