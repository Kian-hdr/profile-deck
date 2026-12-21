import AppKit
import SwiftUI

struct AboutSettings: View {
    @Environment(\.colorScheme) private var colorScheme

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Profile Deck"
    }

    private var version: String {
        let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return "Version \(release)" + (build.map { " · Build \($0)" } ?? "")
    }

    private var appIcon: NSImage {
        var icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        }
        return icon
    }

    var body: some View {
        Section("About") {
            HStack(alignment: .center, spacing: 16) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(appName).font(.headline)
                    Text(version).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Text("Created by Kian Konrad").font(.subheadline)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Link("GPL-3.0-only", destination: URL(string: "https://github.com/Kian-hdr/profile-deck/blob/main/LICENSE")!)
                    Text("Open source software").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
