import SwiftUI
import AppKit

@MainActor
func showProfileDeckManager() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "manager" }) {
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }
}

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    let isTestHost = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
        || CommandLine.arguments.contains { $0.contains(".xctest") }
    private var panels: PanelController?
    private var observers: [NSObjectProtocol] = []
    private var managerAction: OpenWindowAction?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isTestHost else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .deckShowManager, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.openManager() }
        })
        observers.append(center.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.model.refreshAfterClockChange() }
        })
        observers.append(center.addObserver(forName: .deckNotificationAction, object: nil, queue: .main) { [weak self] note in
            guard let rawID = note.userInfo?["profileID"] as? String,
                  let id = UUID(uuidString: rawID) else { return }
            let opensProfile = note.userInfo?["action"] as? String == "openProfile"
            MainActor.assumeIsolated {
                guard let self, let profile = self.model.deck.profiles.first(where: { $0.id == id }) else { return }
                self.model.selectedProfileID = id
                if opensProfile { self.model.open(profile) } else { self.openManager() }
            }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard window.identifier?.rawValue == "manager" else { return }
                NSApp.setActivationPolicy(PanelController.tabsMinimizedToDock ? .regular : .accessory)
            }
        })
        Task {
            await model.bootstrap()
            let controller = PanelController(model: model)
            panels = controller
            controller.applySettings()
            SoftwareUpdateStore.shared.configure(model: model)
        }
    }

    func registerManagerAction(_ action: OpenWindowAction) {
        managerAction = action
        NSApp.setActivationPolicy(.regular)
    }

    private func openManager() {
        managerAction?(id: "manager")
        showProfileDeckManager()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        _ = panels?.restoreTabsIfMiniaturized()
        openManager()
        return managerAction == nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopMonitoring()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.hasActiveUpdateWork, !SoftwareUpdateStore.hasOpenEditor() else {
            model.errorMessage = "Finish editing or wait for Profile Deck to finish saving before quitting."
            openManager()
            return .terminateCancel
        }
        Task {
            do {
                try await model.flushForExit()
                sender.reply(toApplicationShouldTerminate: !model.hasActiveUpdateWork && !SoftwareUpdateStore.hasOpenEditor())
            } catch {
                model.report(error)
                openManager()
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}

@main struct ProfileDeckApp: App {
    @NSApplicationDelegateAdaptor(DeckAppDelegate.self) private var delegate

    var body: some Scene {
        Window("Profile Deck", id: "manager") {
            ManagerScene(delegate: delegate)
                .frame(minWidth: 320, idealWidth: 370, maxWidth: 430,
                       minHeight: 175, idealHeight: 230, maxHeight: 410)
        }
        .defaultSize(width: 370, height: 230)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified)
        .defaultLaunchBehavior(delegate.isTestHost ? .suppressed : .presented)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Quick Switch…") {
                    NotificationCenter.default.post(name: .deckShowSwitcher, object: nil)
                }.keyboardShortcut("k")
            }
            CommandMenu("Profiles") {
                Button("Refresh Status") { Task { await delegate.model.refresh() } }
                    .keyboardShortcut("r")
                Button("Show or Hide Floating Tabs") {
                    NotificationCenter.default.post(name: .deckToggleTabs, object: nil)
                }
            }
        }
        Settings { DeckSettingsView(model: delegate.model) }
        MenuBarExtra("Profile Deck", systemImage: "person.crop.rectangle.stack") {
            MenuContentView(model: delegate.model)
        }.menuBarExtraStyle(.window)
    }
}

private struct ManagerScene: View {
    let delegate: DeckAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RootView(model: delegate.model)
            .background(ManagerWindowMarker())
            .onAppear { delegate.registerManagerAction(openWindow) }
    }
}


private struct ManagerWindowMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ view: MarkerView, context: Context) {}

    final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = NSUserInterfaceItemIdentifier("manager")
        }
    }
}
