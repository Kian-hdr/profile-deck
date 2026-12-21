import SwiftUI
import AppKit

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    let isTestHost = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
        || CommandLine.arguments.contains { $0.contains(".xctest") }
    private var panels: PanelController?
    private var observers: [NSObjectProtocol] = []
    private var managerAction: OpenWindowAction?
    private weak var managerWindow: NSWindow?
    private var managerWindowDelegate: ManagerWindowDelegate?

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
        Task {
            await model.bootstrap()
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(versionRequestsAvailable), name: ClientVersionRequests.notification, object: nil)
            await model.processVersionRequests()
            let controller = PanelController(model: model)
            panels = controller
            controller.applySettings()
            SoftwareUpdateStore.shared.configure(model: model)
        }
    }

    @objc private func versionRequestsAvailable() {
        Task { await model.processVersionRequests() }
    }

    func registerManagerAction(_ action: OpenWindowAction) {
        managerAction = action
        NSApp.setActivationPolicy(.regular)
    }

    func registerManagerWindow(_ window: NSWindow) {
        guard managerWindow !== window else { return }
        let controller = ManagerWindowDelegate(previous: window.delegate)
        managerWindow = window
        managerWindowDelegate = controller
        window.delegate = controller
        window.identifier = NSUserInterfaceItemIdentifier("manager")
    }

    func showSettings() {
        model.section = .settings
        openManager()
    }

    private func openManager() {
        model.scheduleRuntimeRecheck()
        NSApp.setActivationPolicy(.regular)
        if let managerWindow {
            managerWindow.deminiaturize(nil)
            managerWindow.makeKeyAndOrderFront(nil)
        } else {
            managerAction?(id: "manager")
        }
        NSApp.activate()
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
        DistributedNotificationCenter.default().removeObserver(self, name: ClientVersionRequests.notification, object: nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.isPreparingToQuit { return .terminateLater }
        guard !SoftwareUpdateStore.hasOpenEditor() else {
            openManager()
            return .terminateCancel
        }
        Task {
            do {
                try await model.prepareForQuit()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                model.resumeAfterCancelledQuit()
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
        }
        .defaultSize(width: 650, height: 470)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified)
        .defaultLaunchBehavior(delegate.isTestHost ? .suppressed : .presented)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { delegate.showSettings() }.keyboardShortcut(",")
            }
            CommandGroup(after: .newItem) {
                Button("Quick Switch…") {
                    NotificationCenter.default.post(name: .deckShowSwitcher, object: nil)
                }.keyboardShortcut("k")
            }
            CommandMenu("Profiles") {
                Button("Refresh Status") {
                    delegate.model.scheduleRuntimeRecheck()
                    Task { await delegate.model.refresh() }
                }
                    .keyboardShortcut("r")
                Button("Show or Hide Floating Tabs") {
                    NotificationCenter.default.post(name: .deckToggleTabs, object: nil)
                }
            }
        }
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
            .disabled(delegate.model.isPreparingToQuit)
            .frame(minWidth: 620, idealWidth: 650, maxWidth: 760,
                   minHeight: 410, idealHeight: 470, maxHeight: 620)
            .background(ManagerWindowMarker(delegate: delegate))
            .onAppear { delegate.registerManagerAction(openWindow) }
    }
}


@MainActor private final class ManagerWindowDelegate: NSObject, NSWindowDelegate {
    // Objective-C introspection may query this weak forwarding reference
    // without entering Swift's main actor. Window callbacks stay on AppKit's main thread.
    nonisolated(unsafe) private weak var previous: (any NSWindowDelegate)?

    init(previous: (any NSWindowDelegate)?) { self.previous = previous }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        // Keep the SwiftUI scene alive so a Dock, Finder, or menu-bar reopen
        // can order the same window forward while the accessory app keeps running.
        sender.orderOut(nil)
        NSApp.setActivationPolicy(PanelController.tabsMinimizedToDock ? .regular : .accessory)
        return false
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || previous?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        previous?.responds(to: selector) == true ? previous : super.forwardingTarget(for: selector)
    }
}

private struct ManagerWindowMarker: NSViewRepresentable {
    let delegate: DeckAppDelegate

    func makeNSView(context: Context) -> MarkerView { MarkerView(delegate: delegate) }
    func updateNSView(_ view: MarkerView, context: Context) {}

    final class MarkerView: NSView {
        weak var deckDelegate: DeckAppDelegate?

        init(delegate: DeckAppDelegate) {
            deckDelegate = delegate
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            deckDelegate?.registerManagerWindow(window)
        }
    }
}
