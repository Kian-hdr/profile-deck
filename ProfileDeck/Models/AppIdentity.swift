import Foundation

/// The companion's installed bundle is the single source for user-facing app identity.
struct AppIdentity {
    let name: String
    let version: String
    let build: String?

    init(bundle: Bundle = .main) {
        name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Profile Deck"
        version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    var versionLabel: String { "Version \(version)" + (build.map { " · Build \($0)" } ?? "") }
}
