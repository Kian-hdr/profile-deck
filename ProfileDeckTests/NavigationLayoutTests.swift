import AppKit
import SwiftUI
import XCTest
@testable import ProfileDeck

final class NavigationLayoutTests: XCTestCase {
    @MainActor func testProfilesAndSettingsShareWindowAtSupportedSizes() async throws {
        let model = AppModel(demo: true)
        await model.bootstrap()
        let profiles = model.deck.profiles
        XCTAssertGreaterThan(profiles.count, 1)
        let host = NSHostingView(rootView: RootView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 470),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        for size in [NSSize(width: 620, height: 410), NSSize(width: 760, height: 620)] {
            window.setContentSize(size)
            for profile in profiles.prefix(3) {
                model.selectedProfileID = profile.id
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(model.selectedProfile?.id, profile.id)
                XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
                XCTAssertEqual(host.bounds.height, size.height, accuracy: 1)
            }
            model.clientBuilds = [ClientBuild(id: "fixture", version: "26.1212.42035", build: "42895", codexVersion: "codex-cli 0.178.0-alpha.5", architecture: "arm64", bundlePath: "/fixture/ChatGPT.app", source: "Fixture", verifiedAt: Date())]
            model.section = .versions
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
            XCTAssertEqual(host.bounds.height, size.height, accuracy: 1)
            model.section = .settings
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.contentView === host)
            XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
            model.section = .profiles
        }
    }
}
