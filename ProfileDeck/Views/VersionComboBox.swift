import AppKit
import SwiftUI

/// The standard macOS editable combo box supplies a single text field,
/// disclosure button, keyboard selection and type-ahead completion.
struct VersionComboBox: NSViewRepresentable {
    @Binding var text: String
    var versions: [String]

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSComboBox {
        let control = NSComboBox(frame: .zero)
        control.stringValue = text
        control.delegate = context.coordinator
        control.isEditable = true
        control.isSelectable = true
        control.completes = true
        control.numberOfVisibleItems = 7
        control.placeholderString = "Latest"
        control.controlSize = .regular
        control.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        control.setAccessibilityLabel("Version")
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSComboBox, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.updating = true
        defer { coordinator.updating = false }
        let options = ["Latest"] + versions
        if options != coordinator.options {
            coordinator.options = options
            control.removeAllItems()
            control.addItems(withObjectValues: options)
            control.stringValue = text
        }
        if control.stringValue != text { control.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSComboBoxDelegate {
        var text: Binding<String>
        var options: [String] = []
        var updating = false
        init(text: Binding<String>) { self.text = text }
        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let combo = notification.object as? NSComboBox else { return }
            placeCaretAfterSelection(in: combo)
        }

        func comboBoxWillDismiss(_ notification: Notification) {
            guard let combo = notification.object as? NSComboBox else { return }
            placeCaretAfterSelection(in: combo)
        }

        // AppKit selects the entire value on focus and menu dismissal. Keep
        // ordinary focus and menu selections readable without disturbing the
        // partial selection that AppKit uses for typed autocomplete.
        private func placeCaretAfterSelection(in combo: NSComboBox) {
            DispatchQueue.main.async { [weak combo] in
                guard let combo, let editor = combo.currentEditor() else { return }
                let length = editor.string.utf16.count
                guard length > 0, editor.selectedRange == NSRange(location: 0, length: length) else { return }
                editor.selectedRange = NSRange(location: length, length: 0)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !updating, let combo = notification.object as? NSComboBox else { return }
            text.wrappedValue = combo.stringValue
        }
        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard !updating, let combo = notification.object as? NSComboBox, let selected = combo.objectValueOfSelectedItem as? String else { return }
            text.wrappedValue = selected
            placeCaretAfterSelection(in: combo)
        }
        func comboBox(_ comboBox: NSComboBox, completedString string: String) -> String? {
            options.first { $0.lowercased().hasPrefix(string.lowercased()) }
        }
    }
}
