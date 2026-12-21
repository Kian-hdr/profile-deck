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
        let options = ["Latest"] + versions
        if options != coordinator.options {
            coordinator.options = options
            let current = control.stringValue
            control.removeAllItems()
            control.addItems(withObjectValues: options)
            control.stringValue = current.isEmpty ? text : current
        }
        if control.stringValue != text { control.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSComboBoxDelegate {
        var text: Binding<String>
        var options: [String] = []
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ notification: Notification) {
            guard let combo = notification.object as? NSComboBox else { return }
            text.wrappedValue = combo.stringValue
        }
        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let combo = notification.object as? NSComboBox, let selected = combo.objectValueOfSelectedItem as? String else { return }
            text.wrappedValue = selected
        }
        func comboBox(_ comboBox: NSComboBox, completedString string: String) -> String? {
            options.first { $0.lowercased().hasPrefix(string.lowercased()) }
        }
    }
}
