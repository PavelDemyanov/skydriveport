import CallCore
import SwiftUI
import UIKit

/// A UIKit first responder allows Apple's language switcher, keyboard sizes,
/// emoji and multistage input. Never mirror the Mac field into an iPhone field.
/// Only the in-progress composition may stay in this temporary text view.
struct NativeKeys: UIViewRepresentable {
    let entry: KeyboardEntry
    let commit: (String) -> Void
    let erase: () -> Void
    let lostFocus: () -> Void
    func makeUIView(context: Context) -> Sink {
        let v = Sink(frame: .zero, textContainer: nil)
        v.isScrollEnabled = false
        v.autocorrectionType = .no
        v.spellCheckingType = .no
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.smartInsertDeleteType = .no
        v.autocapitalizationType = .none
        v.inlinePredictionType = .no
        v.writingToolsBehavior = .none
        v.textContentType = nil
        v.keyboardAppearance = .dark
        v.backgroundColor = .clear
        v.textColor = .clear
        v.tintColor = .clear
        v.isAccessibilityElement = false
        v.inputAssistantItem.leadingBarButtonGroups = []
        v.inputAssistantItem.trailingBarButtonGroups = []
        v.delegate = v
        v.accessibilityIdentifier = "keys.responder"
        return v
    }

    func updateUIView(_ v: Sink, context: Context) {
        v.configure(entry)
        v.commit = commit
        v.erase = erase
        v.lostFocus = lostFocus
        v.requestFocus()
    }

    static func dismantleUIView(_ v: Sink, coordinator: ()) { v.invalidate() }

    final class Sink: UITextView, UITextViewDelegate {
        var commit: ((String) -> Void)?
        var erase: (() -> Void)?
        var lostFocus: (() -> Void)?
        private var entry: KeyboardEntry = .ordinary
        private var restricted: Bool { entry != .ordinary }
        func configure(_ next: KeyboardEntry) {
            guard valid, next != entry else { return }
            // Never flush an unfinished composition into another field. Keep
            // this same responder across changes of the Mac's focus.
            insideEdit = true
            commit = nil
            erase = nil
            entry = next
            if markedTextRange != nil { super.unmarkText() }
            if textStorage.length != 0 { text = "" }
            if isSecureTextEntry != restricted { isSecureTextEntry = restricted }
            insideEdit = false
        }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            !restricted && super.canPerformAction(action, withSender: sender)
        }
        override func paste(_ sender: Any?) { if !restricted { super.paste(sender) } }
        override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
            if !restricted { super.insertDictationResult(dictationResult) }
        }
        private var valid = true
        private var requested = false
        private var insideEdit = false
        private var shouldSend: Bool {
            valid && !insideEdit && isFirstResponder && window?.windowScene?.activationState == .foregroundActive
        }
        // Never put remote keystrokes into the iPhone's undo history.
        override var undoManager: UndoManager? { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            requestFocus()
        }
        func requestFocus() {
            guard valid, window != nil, !requested, !isFirstResponder else { return }
            requested = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.valid, self.window != nil else { return }
                if !self.becomeFirstResponder() { self.lostFocus?() }
            }
        }
        func invalidate() {
            valid = false
            lostFocus = nil
            commit = nil
            erase = nil
            delegate = nil
            text = ""
            resignFirstResponder()
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            guard valid, !insideEdit else { return }
            valid = false
            text = ""
            lostFocus?()
        }
        override var hasText: Bool { true } // The remote insertion point may have preceding text.
        override func insertText(_ value: String) {
            guard shouldSend, !value.isEmpty else { return }
            if restricted || (markedTextRange == nil && textStorage.length == 0) {
                commit?(value)
            } else {
                insideEdit = true
                super.insertText(value)
                insideEdit = false
                flush()
            }
        }
        override func deleteBackward() {
            guard shouldSend else { return }
            if markedTextRange != nil || textStorage.length > 0 {
                insideEdit = true
                super.deleteBackward()
                insideEdit = false
            } else { erase?() }
        }
        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            guard shouldSend, !restricted else { return }
            insideEdit = true
            super.setMarkedText(markedText, selectedRange: selectedRange)
            insideEdit = false
            if markedText == nil { flush() }
        }
        override func unmarkText() {
            guard !restricted, !insideEdit else { return }
            insideEdit = true
            super.unmarkText()
            insideEdit = false
            flush()
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !insideEdit else { return }
            flush()
        }
        private func flush() {
            guard shouldSend, !insideEdit, markedTextRange == nil, textStorage.length != 0 else { return }
            if restricted { insideEdit = true; text = ""; insideEdit = false; return }
            let value = textStorage.string
            insideEdit = true
            text = ""
            insideEdit = false
            if !value.isEmpty { commit?(value) }
        }
    }
}
