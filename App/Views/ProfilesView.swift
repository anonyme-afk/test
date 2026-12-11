import SwiftUI
import UniformTypeIdentifiers
import TermuxCore

struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editing: Profile?
    @State private var creatingNew = false
    @State private var showingImporter = false
    @State private var showingExporter = false
    /// Built once when Export is tapped. Computing it in the view body wrote a
    /// temporary file on every redraw and could hand `fileExporter` nil.
    @State private var exportedDocument: JSONDocument?

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.profiles) { profile in
                    Button {
                        editing = profile
                    } label: {
                        row(profile)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            launch(profile)
                        } label: {
                            Label("Launch", systemImage: "play.fill")
                        }
                        Button {
                            editing = profile
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        Button {
                            _ = model.duplicate(profile)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        if !profile.isBuiltin {
                            Divider()
                            Button(role: .destructive) {
                                model.delete(profile)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            launch(profile)
                        } label: {
                            Label("Launch", systemImage: "play.fill")
                        }
                        .tint(model.theme.accent)
                    }
                    .swipeActions(edge: .trailing) {
                        if !profile.isBuiltin {
                            Button(role: .destructive) {
                                model.delete(profile)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        Button {
                            _ = model.duplicate(profile)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        .tint(.orange)
                    }
                }
            }
            .navigationTitle("Profiles")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Import JSON…") { showingImporter = true }
                        Button("Export all…") {
                            exportedDocument = model.exportProfiles([]).flatMap { JSONDocument(url: $0) }
                            showingExporter = exportedDocument != nil
                        }
                        // The standard iOS way out: AirDrop, Messages, Mail,
                        // Save to Files, any other app. The JSON is encoded
                        // only when the share actually happens.
                        ShareLink(
                            item: JSONExport(profiles: model.profiles),
                            preview: SharePreview("Toish profiles")
                        ) { Label("Share…", systemImage: "square.and.arrow.up") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        creatingNew = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $editing) { profile in
                ProfileEditorView(profile: profile)
            }
            .sheet(isPresented: $creatingNew) {
                ProfileEditorView(profile: Profile(name: "New Profile", command: "sh"))
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    model.importProfiles(from: url)
                case .failure(let error):
                    model.errorMessage = error.localizedDescription
                }
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: exportedDocument,
                contentType: .json,
                defaultFilename: "profiles"
            ) { _ in
                exportedDocument = nil
            }
        }
    }

    private func row(_ profile: Profile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: profile.icon)
                .frame(width: 28)
                .foregroundStyle(model.theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                Text(profile.summary.isEmpty ? profile.backend.displayName : profile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                launch(profile)
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Launch \(profile.name)")
        }
        .contentShape(Rectangle())
    }

    /// A profile that would not launch opens in the editor instead of raising
    /// a dead-end alert, which is where the user can actually fix it.
    private func launch(_ profile: Profile) {
        if ProfileValidator.issues(for: profile, among: model.profiles).isEmpty {
            model.launch(profile)
        } else {
            editing = profile
        }
    }
}

/// A profile export that is only written to a file when it is actually shared.
///
/// `Transferable` with a `FileRepresentation` is the template's idiom: the body
/// runs on demand, so nothing touches the disk while SwiftUI redraws.
struct JSONExport: Transferable {
    let profiles: [Profile]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { export in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = (try? encoder.encode(export.profiles)) ?? Data("[]".utf8)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("toish-profiles-\(UUID().uuidString).json")
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Minimal document wrapper so `fileExporter` can write the JSON export.
struct JSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(url: URL) {
        data = (try? Data(contentsOf: url)) ?? Data()
    }

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
