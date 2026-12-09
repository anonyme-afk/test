import SwiftUI
import TermuxCore

/// File browser over the app sandbox.
struct FilesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var entries: [FileEntry] = []
    @State private var error: String?
    @State private var preview: FileEntry?
    @State private var editing: FileEntry?
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    private var fs: ShellFileSystem { model.filesystem }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    if entries.isEmpty {
                        ContentUnavailableView {
                            Label("Empty folder", systemImage: "folder")
                        } description: {
                            Text("Use the + button to create a file or folder, or run a command in the terminal.")
                        }
                    }
                    ForEach(entries, id: \.path) { entry in
                        Button {
                            open(entry)
                        } label: {
                            row(entry)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !entry.kind.isDirectory {
                                Button("Edit") { editing = entry }
                            }
                            Button("Delete", role: .destructive) { remove(entry) }
                        }
                    }
                }
            }
            .navigationTitle(PathResolver.lastComponent(of: fs.currentDirectory) == "/" ? "Files" : PathResolver.lastComponent(of: fs.currentDirectory))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        goUp()
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(fs.currentDirectory == fs.home)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("New folder") { showNewFolder = true }
                        Button("New file") { createFile() }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("New folder", isPresented: $showNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") { createFolder() }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
            .sheet(item: $preview) { entry in
                FilePreviewView(entry: entry, filesystem: fs) {
                    preview = nil
                    editing = entry
                }
            }
            .sheet(item: $editing) { entry in
                FileEditorView(entry: entry, filesystem: fs)
                    .onDisappear { refresh() }
            }
            .onAppear { refresh() }
            // A command run in the terminal may have created or deleted files,
            // so the listing is re-read whenever the app comes back.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refresh() }
            }
        }
    }

    private func row(_ entry: FileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind.isDirectory ? "folder" : "doc.text")
                .foregroundStyle(entry.kind.isDirectory ? model.theme.accent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                if !entry.kind.isDirectory {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if entry.kind.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private func open(_ entry: FileEntry) {
        if entry.kind.isDirectory {
            do {
                try fs.changeDirectory(to: entry.path)
                refresh()
            } catch {
                self.error = "\(error)"
            }
        } else {
            preview = entry
        }
    }

    private func goUp() {
        let parent = PathResolver.parent(of: fs.currentDirectory)
        guard PathResolver.isInside(parent, root: fs.root) else { return }
        do {
            try fs.changeDirectory(to: parent)
            refresh()
        } catch {
            self.error = "\(error)"
        }
    }

    private func refresh() {
        do {
            entries = try fs.list(".")
            error = nil
        } catch {
            entries = []
            self.error = "\(error)"
        }
    }

    private func createFolder() {
        guard !newFolderName.isEmpty else { return }
        do {
            try fs.createDirectory(newFolderName)
            newFolderName = ""
            refresh()
        } catch {
            self.error = "\(error)"
        }
    }

    private func createFile() {
        let name = "untitled-\(Int(Date().timeIntervalSince1970)).txt"
        do {
            try fs.createFile(name)
            refresh()
        } catch {
            self.error = "\(error)"
        }
    }

    private func remove(_ entry: FileEntry) {
        do {
            try fs.remove(entry.path, recursive: entry.kind.isDirectory)
            refresh()
        } catch {
            self.error = "\(error)"
        }
    }
}

/// Read-only text preview with an explicit size guard, so a huge log cannot
/// freeze the UI. The Edit action hands the same file to `FileEditorView`,
/// which writes through the same filesystem the shell uses.
struct FilePreviewView: View {
    let entry: FileEntry
    let filesystem: ShellFileSystem
    var onEdit: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var content = ""

    private let limit = 512 * 1024

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(content)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Edit") { onEdit() }
                        .disabled(entry.size > limit)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                guard entry.size <= limit else {
                    content = "File is \(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)); preview is limited to 512 KB."
                    return
                }
                if let data = try? filesystem.read(entry.path) {
                    content = String(decoding: data.prefix(limit), as: UTF8.self)
                }
            }
        }
    }
}
