import SwiftUI
import TermuxCore

/// Full profile editor.
///
/// Every field the JSON format supports is reachable here, and the raw JSON
/// tab edits the same document, so "edit it as code" is always available.
struct ProfileEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var profile: Profile
    @State private var rawJSON: String = ""
    @State private var mode: Mode = .form
    @State private var issues: [ValidationIssue] = []
    @State private var newEnvKey = ""
    @State private var newEnvValue = ""
    @State private var secretDraft = ""
    @State private var secretNotice: String?

    private static let presetIcons = [
        "terminal",
        "sparkles",
        "curlybraces",
        "cpu",
        "chevron.left.forwardslash.chevron.right",
        "network",
        "server.rack",
        "lock.shield",
        "folder",
        "doc.text",
        "wrench.and.screwdriver",
        "bolt",
    ]

    enum Mode: String, CaseIterable {
        case form = "Form"
        case json = "JSON"
    }

    init(profile: Profile) {
        _profile = State(initialValue: profile)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Editor", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if mode == .form {
                    form
                } else {
                    jsonEditor
                }

                if !issues.isEmpty {
                    Section("Problems") {
                        ForEach(issues, id: \.self) { issue in
                            Label(issue.message, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .font(.caption)
                        }
                    }
                }
            }
            .navigationTitle(profile.name.isEmpty ? "Profile" : profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!issues.isEmpty || profile.name.isEmpty)
                }
            }
            .onAppear { validate() }
            .onChange(of: mode) { _, newMode in
                if newMode == .json {
                    rawJSON = encodedJSON()
                }
            }
        }
    }

    private var form: some View {
        Group {
            Section("Identity") {
                TextField("Name", text: $profile.name)
                HStack {
                    Image(systemName: profile.icon.isEmpty ? "terminal" : profile.icon)
                        .foregroundStyle(model.theme.accent)
                        .frame(width: 24)
                    TextField("SF Symbol", text: $profile.icon)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Menu("Choose") {
                        ForEach(Self.presetIcons, id: \.self) { symbol in
                            Button {
                                profile.icon = symbol
                            } label: {
                                Label(symbol, systemImage: symbol)
                            }
                        }
                    }
                }
                TextField("Description", text: $profile.summary, axis: .vertical)
                Picker("Kind", selection: $profile.kind) {
                    ForEach(Profile.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Backend", selection: $profile.backend) {
                    ForEach(Profile.Backend.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }

            Section("Command") {
                TextField("Command", text: $profile.command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Arguments (space separated)", text: Binding(
                    get: { profile.arguments.joined(separator: " ") },
                    set: { profile.arguments = $0.split(separator: " ").map(String.init) }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                TextField("Working directory", text: $profile.workingDirectory)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section("Startup and shutdown") {
                TextField("Startup script", text: Binding(
                    get: { profile.startupScript ?? "" },
                    set: { profile.startupScript = $0.isEmpty ? nil : $0 }
                ), axis: .vertical)
                TextField("Shutdown script", text: Binding(
                    get: { profile.shutdownScript ?? "" },
                    set: { profile.shutdownScript = $0.isEmpty ? nil : $0 }
                ), axis: .vertical)
            }

            Section("Environment") {
                ForEach(profile.environment.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).font(.caption.monospaced())
                        Spacer()
                        Text(profile.environment[key] ?? "")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .onDelete { indexSet in
                    let keys = profile.environment.keys.sorted()
                    for index in indexSet { profile.environment.removeValue(forKey: keys[index]) }
                    validate()
                }
                HStack {
                    TextField("KEY", text: $newEnvKey)
                        .textInputAutocapitalization(.characters)
                    TextField("value", text: $newEnvValue)
                    Button("Add") {
                        guard !newEnvKey.isEmpty else { return }
                        profile.environment[newEnvKey] = newEnvValue
                        newEnvKey = ""
                        newEnvValue = ""
                        validate()
                    }
                }
                Text("Secrets belong in the Keychain. Use keychain:<id> as the value.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if profile.kind == .agent || profile.backend == .remote {
                apiSection
            }

            if profile.backend == .remote {
                connectionSection
            }

            Section("Terminal") {
                TextField("Font", text: $profile.terminal.fontName)
                Stepper("Size: \(Int(profile.terminal.fontSize))", value: $profile.terminal.fontSize, in: 9...28, step: 1)
                Stepper("Scrollback: \(profile.terminal.scrollbackLines)", value: $profile.terminal.scrollbackLines, in: 500...100_000, step: 500)
            }
        }
    }

    private var apiSection: some View {
        Section("API") {
            Picker("Provider", selection: Binding(
                get: { profile.api?.provider ?? .anthropic },
                set: { profile.api = (profile.api ?? APISettings()).with(provider: $0) }
            )) {
                Text("Anthropic").tag(APISettings.Provider.anthropic)
                Text("OpenAI-compatible").tag(APISettings.Provider.openAICompatible)
                Text("Google").tag(APISettings.Provider.google)
                Text("Custom").tag(APISettings.Provider.custom)
            }
            TextField("Base URL", text: Binding(
                get: { profile.api?.baseURL ?? "" },
                set: { profile.api = (profile.api ?? APISettings()).with(baseURL: $0) }
            ))
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            TextField("Model", text: Binding(
                get: { profile.api?.model ?? "" },
                set: { profile.api = (profile.api ?? APISettings()).with(model: $0) }
            ))
            .textInputAutocapitalization(.never)
            TextField("API key reference", text: Binding(
                get: { profile.api?.apiKey ?? "" },
                set: { profile.api = (profile.api ?? APISettings()).with(apiKey: $0.isEmpty ? nil : $0) }
            ))
            .textInputAutocapitalization(.never)

            HStack {
                SecureField("Paste the key to store it", text: $secretDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Store") { storeSecret() }
                    .disabled(secretDraft.count < 8)
            }

            if let secretNotice {
                Text(secretNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("The key goes to the Keychain and the profile keeps only a keychain:<id> reference. It is redacted from the session transcript.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var connectionSection: some View {
        Section("Connection") {
            TextField("Host", text: Binding(
                get: { profile.connection?.host ?? "" },
                set: { profile.connection = (profile.connection ?? ConnectionSettings()).with(host: $0) }
            ))
            .textInputAutocapitalization(.never)
            TextField("User", text: Binding(
                get: { profile.connection?.user ?? "" },
                set: { profile.connection = (profile.connection ?? ConnectionSettings()).with(user: $0) }
            ))
            .textInputAutocapitalization(.never)
            Stepper("Port: \(profile.connection?.port ?? 22)", value: Binding(
                get: { profile.connection?.port ?? 22 },
                set: { profile.connection = (profile.connection ?? ConnectionSettings()).with(port: $0) }
            ), in: 1...65535)
            TextField("Pinned host key (ssh-ed25519 …)", text: Binding(
                get: { profile.connection?.hostKey ?? "" },
                set: { profile.connection = (profile.connection ?? ConnectionSettings()).with(hostKey: $0) }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Text("Paste the server's full public host key. SSH refuses unpinned or changed keys.")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("SSH password", text: $secretDraft)
            Button("Store SSH password in Keychain") { storeConnectionSecret() }
                .disabled(secretDraft.count < 1)
            if let reference = profile.connection?.credentialRef {
                Label("Password stored securely (\(reference))", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let secretNotice {
                Text(secretNotice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var jsonEditor: some View {
        Section("Document") {
            TextEditor(text: $rawJSON)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 320)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Apply JSON") { applyJSON() }
        }
    }

    // MARK: - Actions

    private func validate() {
        issues = ProfileValidator.issues(for: profile, among: model.profiles)
    }

    private func encodedJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(profile) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func applyJSON() {
        guard let data = rawJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Profile.self, from: data) else {
            issues = [.emptyCommand]
            return
        }
        var restored = decoded
        restored.id = profile.id
        profile = restored
        validate()
    }

    private func save() {
        validate()
        guard issues.isEmpty else { return }
        model.save(profile)
        dismiss()
    }

    /// Writes the pasted key to the Keychain and points the profile at it.
    /// The key itself never enters the profile, the JSON export or the
    /// transcript.
    private func storeSecret() {
        let id = "profile-\(profile.id.uuidString)-api"
        do {
            let previousID = profile.api?.apiKey.flatMap(KeychainStore.id(from:))
            try KeychainStore.save(secretDraft, id: id)
            profile.api = (profile.api ?? APISettings())
                .with(apiKey: KeychainStore.reference(for: id))
            if let previousID, previousID != id { KeychainStore.delete(id: previousID) }
            secretDraft = ""
            secretNotice = "Stored in the Keychain as \(id)."
            validate()
        } catch {
            secretNotice = "\(error)"
        }
    }

    private func storeConnectionSecret() {
        let id = "profile-\(profile.id.uuidString)-ssh"
        do {
            let previousReference = profile.connection?.credentialRef ?? profile.connection?.identity
            let previousID = previousReference.flatMap(KeychainStore.id(from:))
            try KeychainStore.save(secretDraft, id: id)
            var connection = profile.connection ?? ConnectionSettings()
            connection.authentication = .password
            connection.credentialRef = KeychainStore.reference(for: id)
            profile.connection = connection
            if let previousID, previousID != id { KeychainStore.delete(id: previousID) }
            secretDraft = ""
            secretNotice = "SSH password stored in the Keychain."
            validate()
        } catch {
            secretNotice = "\(error)"
        }
    }
}

// MARK: - Convenience copies

private extension APISettings {
    func with(
        provider: Provider? = nil,
        baseURL: String? = nil,
        apiKey: String? = nil,
        model: String? = nil
    ) -> APISettings {
        var copy = self
        if let provider { copy.provider = provider }
        if let baseURL { copy.baseURL = baseURL }
        if let apiKey { copy.apiKey = apiKey }
        if let model { copy.model = model }
        return copy
    }
}

private extension ConnectionSettings {
    func with(host: String? = nil, user: String? = nil, port: Int? = nil, hostKey: String? = nil) -> ConnectionSettings {
        var copy = self
        if let host { copy.host = host }
        if let user { copy.user = user }
        if let port { copy.port = port }
        if let hostKey { copy.hostKey = hostKey }
        return copy
    }
}
