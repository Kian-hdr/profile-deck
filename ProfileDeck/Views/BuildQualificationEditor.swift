import SwiftUI

struct BuildQualificationEditor: View {
    let build: ClientBuild
    var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var status: ClientQualification = .untested
    @State private var name = ""
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(build.version).font(.headline)
            TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
            Picker("Status", selection: $status) {
                ForEach(ClientQualification.allCases, id: \.self) { option in Label(option.rawValue, systemImage: option.symbol).tag(option) }
            }
            Text("Notes").font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $note).font(.body).frame(minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    busy = true
                    Task { defer { busy = false }; do { try await model.qualifyClientBuild(id: build.id, status: status, note: note, name: name); dismiss() } catch { self.error = error.localizedDescription } }
                }.keyboardShortcut(.defaultAction).disabled(note.count > 4000 || name.count > 80 || busy)
            }
        }.padding(20).frame(width: 440).onAppear { status = build.qualification; note = build.qualificationNote; name = build.customName ?? "" }
    }
}
