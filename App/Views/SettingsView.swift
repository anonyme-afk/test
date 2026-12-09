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
    private let entries: [(String, String, String?)] = [
        ("Toish", "GPL-3.0. Original work.", "Toish-LICENSE.txt"),
        ("Apple SF Symbols", "Native iOS system iconography.", nil),
        ("Lucide Icons", "ISC; used in documentation renders.", nil),
        ("SwiftTerm", "MIT; terminal rendering and keyboard input.", "SwiftTerm-LICENSE.txt"),
        ("swift-nio-ssh", "Apache-2.0; SSH transport.", "swift-nio-ssh-LICENSE.txt"),
        ("SwiftNIO", "Apache-2.0; networking.", "swift-nio-LICENSE.txt"),
        ("SwiftNIO notices", "Upstream notices for bundled networking components.", "swift-nio-NOTICE.txt"),
        ("Swift Crypto", "Apache-2.0; cryptographic primitives.", "swift-crypto-LICENSE.txt"),
        ("Swift Crypto notices", "Upstream notices for bundled cryptographic components.", "swift-crypto-NOTICE.txt"),
        ("swift-asn1", "Apache-2.0.", "swift-asn1-LICENSE.txt"),
        ("swift-asn1 notices", "Upstream component notices.", "swift-asn1-NOTICE.txt"),
        ("swift-system", "Apache-2.0.", "swift-system-LICENSE.txt"),
        ("swift-atomics", "Apache-2.0.", "swift-atomics-LICENSE.txt"),
        ("swift-collections", "Apache-2.0.", "swift-collections-LICENSE.txt"),
        ("swift-argument-parser", "Apache-2.0 with Runtime Library Exception.", "swift-argument-parser-LICENSE.txt"),
        ("WasmKit", "MIT; WASI runtime.", "WasmKit-LICENSE.txt"),
        ("Termux", "GPLv3 reference only; no code linked." , nil),
        ("iSH", "GPLv3 reference only; no code linked.", nil),
        ("ios_system", "BSD-3-Clause reference only; not linked.", nil),
    ]

    var body: some View {
        List {
            ForEach(entries, id: \.0) { name, text, licenseFile in
                Section(name) {
                    Text(text).font(.caption)
                    if let licenseFile {
                        DisclosureGroup("Show license text") {
                            Text(licenseText(licenseFile))
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func licenseText(_ name: String) -> String {
        let file = URL(fileURLWithPath: name)
        guard let url = Bundle.main.url(
            forResource: file.deletingPathExtension().lastPathComponent,
            withExtension: file.pathExtension,
            subdirectory: "ThirdPartyLicenses"
        ), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "The license text is included with the app distribution."
        }
        return text
    }
}
