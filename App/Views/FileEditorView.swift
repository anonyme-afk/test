import SwiftUI
import TermuxCore

/// Text editor for files in the sandbox.
///
/// Saves atomically through the same filesystem the shell uses, so a file
/// edited here is immediately visible to `cat` and vice versa.
struct FileEditorView: View {
    let entry: FileEntry
    let filesystem: ShellFileSystem

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var original = ""
    @State private var error: String?
    @State private var loaded = false

    private let sizeLimit = 512 * 1024

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!loaded)
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!loaded || text == original)
                }
            }
            .task { load() }
        }
    }

    private func load() {
        guard !loaded else { return }
        defer { loaded = true }
        guard entry.size <= sizeLimit else {
            error = "This file is larger than 512 KB. Editing it here is disabled."
            return
        }
        do {
            let data = try filesystem.read(entry.path)
            original = String(decoding: data, as: UTF8.self)
            text = original
        } catch {
            self.error = "\(error)"
        }
    }

    private func save() {
        do {
            try filesystem.write(entry.path, data: Data(text.utf8))
            original = text
            dismiss()
        } catch {
            self.error = "\(error)"
        }
    }
}
