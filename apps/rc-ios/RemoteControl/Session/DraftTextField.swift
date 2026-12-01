import SwiftUI
import UIKit

/// Lets the key bar act on the draft field, where UIKit owns the caret.
final class DraftFieldHandle {
    /// Deletes before the caret (or the selection); false when the field cannot (not editing,
    /// composing, or empty).
    var deleteBackward: (() -> Bool)?
}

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
    /// Invoked with Esc, Tab, or Delete on an empty draft from a hardware keyboard: these go
    /// straight to the computer, as in Android's RemoteDraftEditText.onKeyDown.
    var onForwardKey: (Int) -> Void = { _ in }
    /// Invoked after the field gave up focus, so the remote screen can take the hardware
    /// keyboard back.
    var onFocusReleased: () -> Void = {}
    /// Lets the key bar delete at the caret.
    var handle: DraftFieldHandle?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> BackspaceTextField {
        let field = BackspaceTextField()
        field.delegate = context.coordinator
        field.onEmptyBackspace = { [weak coord = context.coordinator] in
            coord?.handleEmptyBackspace()
        }
        field.onForwardKey = { [weak coord = context.coordinator] scan in
            coord?.parent.onForwardKey(scan)
        }
        handle?.deleteBackward = Self.deleteAction(field: field, coordinator: context.coordinator)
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
        // The height follows the Dynamic Type font; the key bar pads it to at least 44 pt.
        field.setContentHuggingPriority(.defaultHigh, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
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
        field.onForwardKey = { _ in }
        coordinator.parent.handle?.deleteBackward = nil
        field.resignFirstResponder()
    }

    /// The key bar's ⌫ while the draft shows: deletes like the keyboard's own Delete, before
    /// the caret or the selection.
    @MainActor
    private static func deleteAction(field: BackspaceTextField, coordinator: Coordinator) -> () -> Bool {
        return { [weak field, weak coordinator] in
            guard let field, let coordinator, field.isFirstResponder, field.markedTextRange == nil else { return false }
            let before = field.text ?? ""
            guard !before.isEmpty else { return false }
            field.deleteBackward()
            // Programmatic edits may not send .editingChanged; the handler is idempotent.
            coordinator.editingChanged(field)
            return (field.text ?? "") != before
        }
    }

    final class BackspaceTextField: UITextField {
        var onEmptyBackspace: () -> Void = {}
        var onForwardKey: (Int) -> Void = { _ in }
        /// Hardware key presses that went to the computer instead of the field.
        private var forwardedPresses = Set<UIPress>()

        // No three-finger undo / copy / paste gestures while typing: three fingers on the
        // remote screen toggle the key bar.
        override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

        override func deleteBackward() {
            let empty = (text ?? "").isEmpty && markedTextRange == nil
            if empty {
                onEmptyBackspace()
                return
            }
            super.deleteBackward()
        }

        /// Esc and Tab always, forward Delete on an empty draft: they are the computer's keys,
        /// not the field's (Tab would move focus). Never while an input method is composing.
        private func forwardScan(_ press: UIPress) -> Int? {
            guard markedTextRange == nil, let key = press.key else { return nil }
            switch key.keyCode {
            case .keyboardEscape: return Scan.esc
            case .keyboardTab: return Scan.tab
            case .keyboardDeleteForward: return (text ?? "").isEmpty ? Scan.delete : nil
            default: return nil
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            var rest = Set<UIPress>()
            for p in presses {
                if let scan = forwardScan(p) {
                    forwardedPresses.insert(p)
                    onForwardKey(scan)
                } else {
                    rest.insert(p)
                }
            }
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
        }

        override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = presses.subtracting(forwardedPresses)
            if !rest.isEmpty { super.pressesChanged(rest, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = takeForwarded(presses)
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = takeForwarded(presses)
            if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        }

        /// Forgets the forwarded presses among `presses`; returns the others.
        private func takeForwarded(_ presses: Set<UIPress>) -> Set<UIPress> {
            let mine = presses.intersection(forwardedPresses)
            forwardedPresses.subtract(mine)
            return presses.subtracting(mine)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: DraftTextField
        /// True while the coordinator rewrites the field itself; those changes are not typing.
        private var rewriting = false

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
            guard !rewriting else { return }
            let next = field.text ?? ""
            // UIKit owns provisional text. The binding always contains the committed draft.
            if let marked = field.markedTextRange {
                // With a modifier held, an input method (pinyin, kana, …) starts composing the
                // first letter: it goes out as a chord instead, as Android's setComposingText.
                if parent.modifierActive(), parent.text.isEmpty,
                   let typed = field.text(in: marked), typed.count == 1,
                   typed.unicodeScalars.allSatisfy({ $0.isASCII }) {
                    rewriting = true
                    field.unmarkText()
                    field.text = parent.text
                    rewriting = false
                    if parent.isComposing { parent.isComposing = false }
                    parent.onModifierText(typed)
                    return
                }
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
            // Nothing is first responder now: hand the hardware keyboard back to the screen,
            // after UIKit has finished resigning.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.parent.isFocused else { return }
                self.parent.onFocusReleased()
            }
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
