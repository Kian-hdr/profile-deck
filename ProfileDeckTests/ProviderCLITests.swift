import XCTest
@testable import ProfileDeck

final class ProviderCLITests: XCTestCase {
    func testResolvesCurrentAndLegacyNativeClientLayouts() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckCLI-\(UUID().uuidString)/Fixture.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let modern = app.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
        let legacy = app.appendingPathComponent("Contents/Resources/codex")

        XCTAssertNil(ProviderCLI.executableURL(in: app.path))
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: legacy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path)
        XCTAssertEqual(ProviderCLI.executableURL(in: app.path), legacy)

        try FileManager.default.createDirectory(at: modern.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: modern)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: modern.path)
        XCTAssertEqual(ProviderCLI.executableURL(in: app.path), modern)
    }
}
