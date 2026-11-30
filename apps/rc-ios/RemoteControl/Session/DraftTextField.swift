import SwiftUI
import UIKit

/// Single-line UIKit text field for the remote key bar. Unlike SwiftUI `TextField`, overriding
/// `deleteBackward()` lets an empty draft forward Backspace directly to the remote PC while
/// keeping Chinese IME marked text composition intact.
struct DraftTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var isComposing: Bool
    /// True while a sticky modifier (Ctrl / Alt / Shift / Win) is held.
    let modifierActive: () -> Bool
    /// Invoked with newly typed ASCII text while a modifier is active.
    let onModifierText: (String) -> Void
    /// Invoked when Backspace is pressed on an empty draft (no marked text).
    let onEmptyBackspace: () -> Void
    /// Invoked when the system keyboard's Return/Send key is pressed.
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> BackspaceTextField {
        let field = BackspaceTextField()
        field.delegate = context.coordinator
        field.onEmptyBackspace = { [weak coord = context.coordinator] in
            coord?.handleEmptyBackspace()
        }
        field.placeholder = placeholder
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor.secondaryLabel]
        )
        field.textColor = .label
        field.tintColor = .tintColor
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .send
        field.enablesReturnKeyAutomatically = false
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: BackspaceTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.syncText(to: field)
        if isFocused != field.isFirstResponder {
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let coordinator, field.window != nil, field.delegate === coordinator else { return }
                let wantsFocus = coordinator.parent.isFocused
                guard wantsFocus != field.isFirstResponder else { return }
                if wantsFocus {
                    field.becomeFirstResponder()
                } else {
                    field.resignFirstResponder()
                }
            }
        }
    }

    static func dismantleUIView(_ field: BackspaceTextField, coordinator: Coordinator) {
        field.delegate = nil
        field.removeTarget(coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        field.onEmptyBackspace = {}
        field.resignFirstResponder()
    }

    final class BackspaceTextField: UITextField {
        var onEmptyBackspace: () -> Void = {}

        override func deleteBackward() {
            let empty = (text ?? "").isEmpty && markedTextRange == nil
            if empty {
                onEmptyBackspace()
                return
            }
            super.deleteBackward()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: DraftTextField

        init(_ parent: DraftTextField) {
            self.parent = parent
        }

        func syncText(to field: UITextField) {
            guard !parent.isComposing, field.markedTextRange == nil, field.text != parent.text else { return }
            field.text = parent.text
        }

        func handleEmptyBackspace() {
            guard !parent.isComposing, parent.text.isEmpty else { return }
            parent.onEmptyBackspace()
        }

        @objc func editingChanged(_ field: UITextField) {
            let next = field.text ?? ""
            // UIKit owns provisional text. The binding always contains the committed draft.
            if field.markedTextRange != nil {
                if !parent.isComposing { parent.isComposing = true }
                return
            }
            if parent.isComposing {
                parent.isComposing = false
            } else if parent.modifierActive(),
                      let typed = ModifierLatch.appended(old: parent.text, new: next),
                      typed.utf8.allSatisfy({ $0 < 128 }) {
                field.text = parent.text
                parent.onModifierText(typed)
                return
            }
            if parent.text != next { parent.text = next }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textFieldDidChangeSelection(_ textField: UITextField) {
            // A candidate can finish composition without changing the visible text.
            if parent.isComposing && textField.markedTextRange == nil {
                editingChanged(textField)
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isComposing {
                textField.unmarkText()
                editingChanged(textField)
            }
            if parent.isFocused { parent.isFocused = false }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil else { return false }
            if parent.isComposing { editingChanged(textField) }
            parent.onSubmit()
            syncText(to: textField)
            // Keep focus so the system keyboard stays up for the next line.
            return false
        }
    }
}
