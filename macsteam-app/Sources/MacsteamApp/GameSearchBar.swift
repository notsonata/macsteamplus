// The search field and Search button at the top of the Import Apps page.
import AppKit

// A search field that reports focus, so the page can drop the Import button's
// Return shortcut while the user is typing in it.
final class FocusAwareSearchField: NSSearchField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }
}

/// Search for a game by name or Steam app ID. Return and the Search button run
/// `onSearch` with the trimmed term; emptying the field (by hand or with its clear
/// button) runs `onClear`. Return in the field never reaches the page's Import
/// button: the page drops that shortcut while `onFocusChange(true)` is in effect.
@MainActor
final class GameSearchBar: NSObject, NSSearchFieldDelegate {
    var onSearch: ((String) -> Void)?
    var onClear: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    let field = FocusAwareSearchField()
    private(set) var button: NSButton!

    var isEnabled: Bool {
        get { button.isEnabled }
        set { button.isEnabled = newValue }
    }

    var term: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { term.isEmpty }

    override init() {
        super.init()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = "Game name or Steam app ID"
        field.setAccessibilityLabel("Search LuaTools by game name or Steam app ID")
        field.delegate = self
        field.target = self
        field.action = #selector(fieldAction)
        field.sendsWholeSearchString = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }

        button = makeButton(title: "Search", target: self, action: #selector(fieldAction))
    }

    /// Empties the field without running `onClear` (the caller already knows).
    func clear() {
        field.stringValue = ""
    }

    @objc private func fieldAction() {
        // The field's own action also fires for its clear button.
        if isEmpty {
            onClear?()
        } else {
            onSearch?(term)
        }
    }

    // MARK: NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        if isEmpty { onClear?() }
    }

    // Return runs the search itself, so it never falls through to a default button.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard control === field,
              commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        fieldAction()
        return true
    }
}
