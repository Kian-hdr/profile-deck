import AppKit
import SwiftUI

/// Use the system pop-up button so the folder selector follows the same
/// layout width as the editable native version combo box.
struct ProfileFolderPicker: NSViewRepresentable {
    @Binding var adopting: Bool

    func makeCoordinator() -> Coordinator { Coordinator(adopting: $adopting) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let control = NSPopUpButton(frame: .zero, pullsDown: false)
        control.addItems(withTitles: ["Automatic", "Choose existing folders…"])
        control.controlSize = .regular
        control.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        control.setAccessibilityLabel("Profile folders")
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        return control
    }

    func updateNSView(_ control: NSPopUpButton, context: Context) {
        context.coordinator.adopting = $adopting
        let index = adopting ? 1 : 0
        if control.indexOfSelectedItem != index { control.selectItem(at: index) }
    }

    @MainActor final class Coordinator: NSObject {
        var adopting: Binding<Bool>
        init(adopting: Binding<Bool>) { self.adopting = adopting }
        @objc func changed(_ control: NSPopUpButton) { adopting.wrappedValue = control.indexOfSelectedItem == 1 }
    }
}
