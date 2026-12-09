import XCTest
@testable import TermuxCore

final class ProfileTests: XCTestCase {

    func testRoundTripPreservesFields() throws {
        let original = Profile(
            name: "Claude",
            icon: "sparkles",
            summary: "agent",
            kind: .agent,
            backend: .remote,
            command: "claude",
            arguments: ["--model", "x"],
            environment: ["A": "1"],
            workingDirectory: "~/work",
            startupScript: "echo hi",
            api: APISettings(provider: .anthropic, baseURL: "https://gw", apiKey: "keychain:abc", model: "m"),
            connection: ConnectionSettings(host: "example.com", port: 2222, user: "me"),
            terminal: TerminalSettings(fontName: "Menlo", fontSize: 14, theme: "dark", cursorStyle: "bar", scrollbackLines: 500),
            metadata: ["note": "keep me"],
            isBuiltin: true
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Profile.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.name, "Claude")
        XCTAssertEqual(decoded.backend, .remote)
        XCTAssertEqual(decoded.arguments, ["--model", "x"])
        XCTAssertEqual(decoded.metadata["note"], "keep me")
        XCTAssertEqual(decoded.api?.model, "m")
        XCTAssertEqual(decoded.connection?.port, 2222)
        XCTAssertEqual(decoded.terminal.fontSize, 14)
    }

    func testMissingOptionalFieldsGetDefaults() throws {
        let json = #"{"name":"Bare"}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.icon, "terminal")
        XCTAssertEqual(profile.backend, .builtin)
        XCTAssertEqual(profile.workingDirectory, "~")
        XCTAssertFalse(profile.isBuiltin)
        XCTAssertEqual(profile.terminal.fontSize, 13)
    }

    func testUnknownKeysAreIgnored() throws {
        let json = #"{"name":"Extra","futureField":123}"#
        XCTAssertNoThrow(try JSONDecoder().decode(Profile.self, from: Data(json.utf8)))
    }

    func testValidationCatchesEmptyNameAndCommand() {
        let profile = Profile(name: "  ", command: "")
        let issues = ProfileValidator.issues(for: profile)
        XCTAssertTrue(issues.contains(.emptyName))
        XCTAssertTrue(issues.contains(.emptyCommand))
    }

    func testValidationCatchesPlaintextSecret() {
        var profile = Profile(name: "A", command: "claude")
        // A 38-character unbroken token: long enough to read as a credential.
        // Shaped to look like a placeholder, never like a real provider key.
        profile.environment["ANTHROPIC_API_KEY"] = "TESTFIXTURE0123456789abcdefghijklmnopq"
        let issues = ProfileValidator.issues(for: profile)
        XCTAssertTrue(issues.contains(.plaintextSecret(field: "environment.ANTHROPIC_API_KEY")))
    }

    func testKeychainReferenceIsAccepted() {
        var profile = Profile(name: "A", command: "claude")
        profile.environment["ANTHROPIC_API_KEY"] = "keychain:8F2A"
        XCTAssertTrue(ProfileValidator.issues(for: profile).isEmpty)
    }

    func testDuplicateNameDetected() {
        let a = Profile(name: "Same", command: "x")
        let b = Profile(name: "same", command: "x")
        XCTAssertTrue(ProfileValidator.issues(for: b, among: [a]).contains(.duplicateName("same")))
    }

    func testRemoteRequiresHost() {
        let profile = Profile(name: "R", kind: .remote, backend: .remote, command: "")
        XCTAssertTrue(ProfileValidator.issues(for: profile).contains(.missingConnectionHost))
    }

    func testInvalidPortDetected() {
        var profile = Profile(name: "R", kind: .remote, backend: .remote, command: "")
        profile.connection = ConnectionSettings(host: "h", port: 70000, user: "u")
        XCTAssertTrue(ProfileValidator.issues(for: profile).contains(.invalidPort(70000)))
    }

    func testRelativeWorkingDirectoryRejected() {
        let profile = Profile(name: "P", command: "sh", workingDirectory: "relative/path")
        XCTAssertTrue(ProfileValidator.issues(for: profile).contains(.relativeWorkingDirectory))
    }

    func testSampleProfilesAreValid() {
        let samples = SampleProfiles.all()
        // "Remote Host" is a template: it ships with an empty host on purpose
        // and validation is expected to flag it until the user fills it in.
        for profile in samples where profile != SampleProfiles.remoteHost {
            let issues = ProfileValidator.issues(for: profile, among: samples)
            XCTAssertTrue(issues.isEmpty, "\(profile.name): \(issues.map(\.message))")
        }
    }

    func testRemoteTemplateReportsMissingHost() {
        let samples = SampleProfiles.all()
        let issues = ProfileValidator.issues(for: SampleProfiles.remoteHost, among: samples)
        XCTAssertTrue(issues.contains(.missingConnectionHost))
    }

    func testSampleProfilesHaveUniqueNames() {
        let names = SampleProfiles.all().map { $0.name.lowercased() }
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testImportAcceptsSingleAndArray() throws {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-profile-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        let one = try store.importProfiles(from: Data(#"{"name":"Solo","command":"sh"}"#.utf8))
        XCTAssertEqual(one.count, 1)

        let many = try store.importProfiles(from: Data(#"[{"name":"A","command":"sh"},{"name":"B","command":"sh"}]"#.utf8))
        XCTAssertEqual(many.count, 2)
    }

    func testStoreSavesAndLoadsProfiles() throws {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-store-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        let profiles = SampleProfiles.all()
        try store.saveProfiles(profiles)
        let loaded = try store.loadProfiles()
        XCTAssertEqual(loaded.count, profiles.count)
        XCTAssertEqual(loaded.first?.name, profiles.first?.name)
    }

    func testStoreSavesAndLoadsSessions() throws {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-session-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.run("echo persisted")
        try store.save(session.snapshot())

        let loaded = try store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, session.id)
        XCTAssertTrue(loaded.first?.transcript.contains(where: { $0.text.contains("persisted") }) ?? false)
    }
}

final class BackendCapabilityTests: XCTestCase {

    func testIOSDoesNotClaimExternalExecution() {
        let capabilities = BackendCapability.current(platform: .iOS)
        let external = capabilities.first { $0.backend == .external }
        XCTAssertEqual(external?.availability, .unavailable)
    }

    func testExternalLauncherIsUnavailableOnEveryPlatformUntilImplemented() {
        for platform in [BackendCapability.Platform.iOS, .macOS, .other] {
            let external = BackendCapability.current(platform: platform).first { $0.backend == .external }
            XCTAssertEqual(external?.availability, .unavailable)
        }
    }

    func testBuiltinIsAlwaysAvailable() {
        for platform in [BackendCapability.Platform.iOS, .macOS, .other] {
            let capability = BackendCapability.current(platform: platform).first { $0.backend == .builtin }
            XCTAssertEqual(capability?.availability, .available)
        }
    }

    func testLauncherRejectsUnavailableBackend() {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-launch-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        let launcher = ProfileLauncher(store: store)
        let profile = Profile(name: "Ext", backend: .external, command: "sh")
        XCTAssertThrowsError(
            try launcher.makeSession(
                for: profile,
                among: [profile],
                filesystem: InMemoryFileSystem(),
                capabilities: BackendCapability.current(platform: .iOS)
            )
        )
    }

    func testLauncherBuildsEnvironmentForAnthropic() {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-env-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        var profile = Profile(name: "A", command: "claude")
        profile.api = APISettings(provider: .anthropic, baseURL: "https://gw.example", model: "claude-opus-5-5")
        let env = ProfileLauncher(store: store).environment(for: profile, base: [:])
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], "https://gw.example")
        XCTAssertEqual(env["ANTHROPIC_MODEL"], "claude-opus-5-5")
    }

    func testLauncherCreatesWorkingDirectory() throws {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-wd-\(UUID().uuidString)").path)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }

        let fs = InMemoryFileSystem()
        let profile = Profile(name: "P", command: "sh", workingDirectory: "~/projects/new")
        let session = try ProfileLauncher(store: store).makeSession(
            for: profile,
            among: [profile],
            filesystem: fs,
            capabilities: BackendCapability.current(platform: .macOS)
        )
        XCTAssertTrue(fs.isDirectory("~/projects/new"))
        XCTAssertEqual(session.filesystem.currentDirectory, "/home/user/projects/new")
    }
}
