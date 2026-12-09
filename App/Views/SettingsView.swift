import SwiftUI
import TermuxCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $model.theme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme)
                        }
                    }
                    Stepper("Terminal size: \(Int(model.fontSize)) pt", value: $model.fontSize, in: 9...28, step: 1)
                }

                Section("Execution engines") {
                    ForEach(model.capabilities, id: \.backend) { capability in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(capability.backend.displayName)
                                Text(capability.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(capability.availability.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Availability is reported as measured on this device. The app never offers an engine it cannot actually run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Storage") {
                    LabeledContent("Sandbox root", value: model.filesystem.root)
                    LabeledContent("Data directory", value: model.store.directory)
                    Button("Save all sessions now") {
                        model.persistAllSessions()
                    }
                }

                Section("Profiles") {
                    Button("Reload from disk") {
                        model.loadProfiles()
                    }
                    Button("Reset to built-in profiles", role: .destructive) {
                        model.profiles = SampleProfiles.all()
                        model.persistAllSessions()
                    }
                }

                Section("About") {
                    LabeledContent("App", value: "Toish")
                    LabeledContent("Core", value: "TermuxCore 1.0")
                    NavigationLink("Licences") {
                        LicencesView()
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

struct LicencesView: View {
    private let entries: [(String, String)] = [
        ("Toish", "GPL-3.0. Original work."),
        ("Apple SF Symbols", "Native iOS system iconography used throughout the app interface."),
        ("Lucide Icons", "ISC License. Used as inline SVG vectors in documentation screen renders (lucide.dev)."),
        ("SwiftTerm (planned)", "MIT. Copyright Miguel de Icaza and the xterm.js authors."),
        ("Termux", "GPLv3 only, with Apache-2.0 for terminal-view and terminal-emulator. Reference only; no code is linked in this build."),
        ("iSH", "GPLv3 with an additional iOS covenant. Reference only; not linked."),
        ("ios_system", "BSD-3-Clause, copyright Nicolas Holzschuch. Optional backend candidate; not linked."),
        ("WasmKit", "MIT, copyright the SwiftWasm project. Optional backend candidate; not linked."),
    ]

    var body: some View {
        List {
            ForEach(entries, id: \.0) { name, text in
                Section(name) {
                    Text(text).font(.caption)
                }
            }
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
