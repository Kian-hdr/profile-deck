import AppKit
import SwiftUI
import XCTest
@testable import ProfileDeck

final class NavigationLayoutTests: XCTestCase {
    @MainActor func testCompactManagerHostsProfilesAtSmallWindowSizes() async throws {
        let model = AppModel(demo: true)
        await model.bootstrap()
        let profiles = model.deck.profiles
        XCTAssertGreaterThan(profiles.count, 1)
        let host = NSHostingView(rootView: RootView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 370, height: 230),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        for size in [NSSize(width: 320, height: 175), NSSize(width: 430, height: 410)] {
            window.setContentSize(size)
            for profile in profiles.prefix(3) {
                model.selectedProfileID = profile.id
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(model.selectedProfile?.id, profile.id)
                XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
                XCTAssertEqual(host.bounds.height, size.height, accuracy: 1)
            }
        }
    }
}
