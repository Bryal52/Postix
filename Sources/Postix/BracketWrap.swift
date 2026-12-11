import AppKit

/// Postman's trick: with text selected, typing { [ ( " or ' wraps the selection instead of replacing it
/// and keeps it selected, so pressing { twice turns `token` into `{{token}}`.
/// Works in every text field and editor of the app (one key monitor, no per-field code).
@MainActor
enum BracketWrap {
    static let pairs: [String: String] = ["{": "}", "[": "]", "(": ")", "\"": "\"", "'": "'"]
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let c = e.characters,
                  let tv = e.window?.firstResponder as? NSTextView,
                  wrap(tv, c) else { return e }
            return nil
        }
    }

    /// Wraps the selection in `open`…pair; false (and nothing changes) when nothing is selected.
    @discardableResult
    static func wrap(_ tv: NSTextView, _ open: String) -> Bool {
        guard let close = pairs[open], tv.isEditable, tv.selectedRanges.count == 1 else { return false }
        let r = tv.selectedRange()
        guard r.length > 0, NSMaxRange(r) <= (tv.string as NSString).length else { return false }
        let text = open + (tv.string as NSString).substring(with: r) + close
        guard tv.shouldChangeText(in: r, replacementString: text) else { return false }   // also records Undo
        tv.replaceCharacters(in: r, with: text)
        tv.didChangeText()
        tv.setSelectedRange(NSRange(location: r.location + (open as NSString).length, length: r.length))
        return true
    }
}
