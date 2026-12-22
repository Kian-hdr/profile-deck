import SwiftUI

struct AboutSettings: View {
    private let identity = AppIdentity()

    var body: some View {
        Section("About") {
            HStack(alignment: .center, spacing: 16) {
                // Renditions of the bundled Icon Composer artwork, resolved by asset appearance.
                Image("AboutIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(identity.name).font(.headline)
                    Text(identity.versionLabel).font(.caption).monospacedDigit().foregroundStyle(.secondary)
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
