import AppKit
import PostixCore

/// Where a new variable goes: the active environment, the request's collection, or Globals (as in Postman).
enum VariableTarget: Hashable {
    case environment(UUID), collection(UUID), globals
}

/// "Add variable" (hovering an undefined {{name}}) and "Set as Variable…" (a selected value): one small dialog.
@MainActor
enum AddVariable {
    struct Answer: Equatable { var name: String; var value: String; var target: VariableTarget }

    /// Shows the dialog; replaced in the UI check.
    static var ask: (_ title: String, _ name: String, _ value: String, _ targets: [(VariableTarget, String)]) -> Answer? = { title, name, value, targets in
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "The variable is saved where you choose, and the request uses {{name}}."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let w: CGFloat = 300
        func label(_ s: String, _ y: CGFloat) -> NSTextField {
            let l = NSTextField(labelWithString: s); l.frame = NSRect(x: 0, y: y + 3, width: 60, height: 18); l.font = .systemFont(ofSize: 12); l.textColor = .secondaryLabelColor; return l
        }
        let nameField = NSTextField(frame: NSRect(x: 64, y: 64, width: w - 64, height: 24)); nameField.stringValue = name; nameField.placeholderString = "token"
        let valueField = NSTextField(frame: NSRect(x: 64, y: 32, width: w - 64, height: 24)); valueField.stringValue = value; valueField.placeholderString = "Value"
        let scope = NSPopUpButton(frame: NSRect(x: 60, y: 0, width: w - 60, height: 26), pullsDown: false)
        scope.addItems(withTitles: targets.map(\.1))
        let box = NSView(frame: NSRect(x: 0, y: 0, width: w, height: 90))
        for v: NSView in [label("Name", 64), nameField, label("Value", 32), valueField, label("Save to", 0), scope] { box.addSubview(v) }
        nameField.nextKeyView = valueField
        alert.accessoryView = box
        alert.window.initialFirstResponder = name.isEmpty ? nameField : valueField
        while alert.runModal() == .alertFirstButtonReturn {
            guard let n = VariableHint.validName(nameField.stringValue) else {
                alert.informativeText = "Enter a name without { } — for example token or cardId."
                continue
            }
            let i = max(0, scope.indexOfSelectedItem)
            return Answer(name: n, value: valueField.stringValue, target: targets[i].0)
        }
        return nil
    }
}

/// Adds "Set as Variable…" to the right-click menu of every text field and editor while text is selected.
@MainActor
enum SetAsVariableMenu {
    static var handler: ((NSTextView) -> Void)?
    private static var installed = false

    static func install() {
        guard !installed,
              let original = class_getInstanceMethod(NSTextView.self, #selector(NSTextView.menu(for:))),
              let replacement = class_getInstanceMethod(NSTextView.self, #selector(NSTextView.postix_menu(for:))) else { return }
        method_exchangeImplementations(original, replacement)
        installed = true
    }
}

extension NSTextView {
    /// Swapped with menu(for:): calling postix_menu here runs the original.
    @objc func postix_menu(for event: NSEvent) -> NSMenu? {
        let menu = postix_menu(for: event)
        guard let menu, isEditable, selectedRange().length > 0, SetAsVariableMenu.handler != nil else { return menu }
        let item = NSMenuItem(title: "Set as Variable…", action: #selector(postix_setAsVariable(_:)), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc func postix_setAsVariable(_ sender: Any?) {
        MainActor.assumeIsolated { SetAsVariableMenu.handler?(self) }
    }
}
