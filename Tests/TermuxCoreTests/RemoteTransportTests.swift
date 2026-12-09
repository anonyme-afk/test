import XCTest
@testable import TermuxCore

final class RemoteTransportTests: XCTestCase {

    // MARK: - RemoteRequest validation

    func testValidateRejectsMissingHost() {
        let request = RemoteRequest(host: " ", port: 22, user: "alice")
        XCTAssertThrowsError(try request.validate()) { error in
            XCTAssertEqual(String(describing: error), RemoteRequest.RemoteError.missingHost.description)
        }
    }

    func testValidateRejectsMissingUser() {
        let request = RemoteRequest(host: "example.com", port: 22, user: "")
        XCTAssertThrowsError(try request.validate())
    }

    func testValidateRejectsInvalidPort() {
        let request = RemoteRequest(host: "example.com", port: 0, user: "alice")
        XCTAssertThrowsError(try request.validate())
        let high = RemoteRequest(host: "example.com", port: 70000, user: "alice")
        XCTAssertThrowsError(try high.validate())
    }

    func testValidateRequiresCredentialForPasswordAuth() {
        let request = RemoteRequest(host: "example.com", user: "alice", auth: .password, credentialRef: nil)
        XCTAssertThrowsError(try request.validate())
    }

    func testValidateAcceptsKeychainReferenceForPasswordAuth() throws {
        let request = RemoteRequest(host: "example.com", user: "alice", auth: .password, credentialRef: "keychain:abc-123")
        try request.validate()
    }

    func testValidateRejectsLiteralPassword() {
        // A literal secret in credentialRef is treated as missing, because
        // secrets never travel in the profile.
        let request = RemoteRequest(host: "example.com", user: "alice", auth: .password, credentialRef: "hunter2")
        XCTAssertThrowsError(try request.validate())
    }

    func testValidateAcceptsAgentAuthWithoutCredential() throws {
        let request = RemoteRequest(host: "example.com", user: "alice", auth: .agent, credentialRef: nil)
        try request.validate()
    }

    // MARK: - CLI argument assembly

    func testCLIArgumentsIncludePortUserHostAndCommand() {
        let request = RemoteRequest(host: "example.com", port: 2222, user: "alice", auth: .agent, command: "uname -a")
        let args = request.cliArguments()
        XCTAssertEqual(args, ["-p", "2222", "-o", "BatchMode=yes", "alice@example.com", "uname -a"])
    }

    func testCLIArgumentsWithoutCommandOmitCommand() {
        let request = RemoteRequest(host: "example.com", port: 22, user: "alice", auth: .agent, command: "")
        let args = request.cliArguments()
        XCTAssertEqual(args.last, "alice@example.com")
        XCTAssertEqual(args.count, 5)
    }

    func testCLIArgumentsUseBatchModeForNonPasswordAuth() {
        let key = RemoteRequest(host: "h", user: "u", auth: .key, credentialRef: "keychain:k")
        XCTAssertTrue(key.cliArguments().contains("BatchMode=yes"))
        let agent = RemoteRequest(host: "h", user: "u", auth: .agent)
        XCTAssertTrue(agent.cliArguments().contains("BatchMode=yes"))
    }

    // MARK: - Profile to RemoteRequest

    func testRemoteRequestFromProfileUsesConnectionAndCommand() throws {
        var profile = Profile(name: "srv", kind: .remote, backend: .remote)
        profile.connection = ConnectionSettings(
            host: "box.example.com", port: 2022, user: "deploy",
            identity: "keychain:ed25519-1", remoteCommand: "df -h"
        )
        profile.command = "uptime"
        let request = try ProfileLauncher.remoteRequest(for: profile)
        XCTAssertEqual(request.host, "box.example.com")
        XCTAssertEqual(request.port, 2022)
        XCTAssertEqual(request.user, "deploy")
        XCTAssertEqual(request.auth, .key)
        XCTAssertEqual(request.credentialRef, "keychain:ed25519-1")
        // The profile command wins over connection.remoteCommand.
        XCTAssertEqual(request.command, "uptime")
    }

    func testRemoteRequestFromProfileFallsBackToRemoteCommand() throws {
        var profile = Profile(name: "srv", kind: .remote, backend: .remote)
        profile.connection = ConnectionSettings(host: "box", user: "deploy", identity: "keychain:pw-1", remoteCommand: "df -h")
        let request = try ProfileLauncher.remoteRequest(for: profile)
        XCTAssertEqual(request.command, "df -h")
    }

    func testPasswordProfileIncludesCredentialReferenceAndPinnedHostKey() throws {
        var profile = Profile(name: "password ssh", kind: .remote, backend: .remote)
        profile.connection = ConnectionSettings(
            host: "box.example.com", user: "deploy", authentication: .password,
            credentialRef: "keychain:ssh-password", hostKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample"
        )
        let request = try ProfileLauncher.remoteRequest(for: profile)
        XCTAssertEqual(request.auth, .password)
        XCTAssertEqual(request.credentialRef, "keychain:ssh-password")
        XCTAssertEqual(request.hostKey, profile.connection?.hostKey)
    }

    func testRemoteRequestRejectsNonRemoteBackend() {
        let profile = Profile(name: "local", command: "ls")
        XCTAssertThrowsError(try ProfileLauncher.remoteRequest(for: profile))
    }

    // MARK: - Launcher integration

    private func remoteProfile() -> Profile {
        var profile = Profile(name: "srv", kind: .remote, backend: .remote)
        profile.connection = ConnectionSettings(
            host: "box.example.com", port: 22, user: "deploy",
            identity: "keychain:ed25519-1"
        )
        return profile
    }

    private func makeFS() -> ShellFileSystem {
        InMemoryFileSystem()
    }

    private func makeStore() -> SessionStore {
        SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path)
    }

    func testMakeRemoteSessionWithoutTransportThrowsHonestError() {
        let launcher = ProfileLauncher(store: makeStore())
        XCTAssertThrowsError(try launcher.makeRemoteSession(
            for: remoteProfile(), among: [], filesystem: makeFS(), transport: nil
        )) { error in
            XCTAssertEqual(String(describing: error), ProfileLauncher.RemoteLaunchError.noTransport.description)
        }
    }

    func testMakeRemoteSessionPreparesSessionAndNotesTarget() throws {
        let profile = remoteProfile()
        let launcher = ProfileLauncher(store: makeStore())
        let session = try launcher.makeRemoteSession(
            for: profile, among: [], filesystem: makeFS(), transport: LoopbackTransport()
        )
        XCTAssertEqual(session.profileID, profile.id)
        XCTAssertTrue(session.fullTranscript().contains("deploy@box.example.com:22"))
    }

    func testMakeRemoteSessionFailsOnInvalidProfileEvenWithTransport() {
        let launcher = ProfileLauncher(store: makeStore(), remoteTransport: LoopbackTransport())
        var bad = remoteProfile()
        bad.name = ""
        XCTAssertThrowsError(try launcher.makeRemoteSession(
            for: bad, among: [], filesystem: makeFS(), transport: launcher.remoteTransport
        ))
    }

    // MARK: - Execution through the transport

    func testRunAppendsStreamsAndExitCodeAndRedactsCredential() async throws {
        let transport = LoopbackTransport(script: [
            RemoteResult(stdout: "Linux box 6.1.0\n", stderr: "warning: disk 87%\n", exitCode: 0)
        ])
        let launcher = ProfileLauncher(store: makeStore())
        let session = try launcher.makeRemoteSession(
            for: remoteProfile(), among: [], filesystem: makeFS(), transport: transport
        )
        var redactor = SecretRedactor(secrets: [])
        redactor.add("s3cret-keychain-value-xyz")
        session.redactor = redactor

        let exit = try await ProfileLauncher.run(
            try ProfileLauncher.remoteRequest(for: remoteProfile()),
            on: transport,
            credential: "s3cret-keychain-value-xyz",
            in: session
        )
        XCTAssertEqual(exit, 0)
        XCTAssertEqual(session.lastExitCode, 0)
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("Linux box 6.1.0"))
        XCTAssertTrue(transcript.contains("warning: disk 87%"))
        XCTAssertFalse(transcript.contains("s3cret-keychain-value-xyz"))
    }

    func testRunSurfacesTransportFailureInSession() async throws {
        struct Boom: Error, CustomStringConvertible {
            var description: String { "connection refused" }
        }
        final class FailingTransport: RemoteTransport {
            func execute(_ request: RemoteRequest, credential: String?, deadline: TimeInterval?) async throws -> RemoteResult {
                throw Boom()
            }
        }
        let launcher = ProfileLauncher(store: makeStore())
        let session = try launcher.makeRemoteSession(
            for: remoteProfile(), among: [], filesystem: makeFS(), transport: FailingTransport()
        )
        do {
            _ = try await ProfileLauncher.run(
                try ProfileLauncher.remoteRequest(for: remoteProfile()),
                on: FailingTransport(),
                credential: nil,
                in: session
            )
            XCTFail("expected a transport failure")
        } catch let error as ProfileLauncher.RemoteLaunchError {
            XCTAssertTrue(String(describing: error).contains("connection refused"))
        }
        XCTAssertTrue(session.fullTranscript().contains("connection refused"))
    }

    func testLoopbackTransportPassesRequestAndCredentialThrough() async throws {
        let transport = LoopbackTransport(script: [RemoteResult.exit(7)])
        let request = RemoteRequest(host: "h", user: "u", command: "echo hi")
        let result = try await transport.execute(request, credential: "keychain:abc", deadline: 5)
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(transport.receivedRequests.count, 1)
        XCTAssertEqual(transport.receivedRequests.first?.host, "h")
        XCTAssertEqual(transport.receivedCredentials.first, "keychain:abc")
    }

    func testBuiltinSessionPathStillWorks() throws {
        var profile = Profile(name: "sh", command: "echo ok")
        profile.kind = .shell
        profile.backend = .builtin
        let launcher = ProfileLauncher(store: makeStore())
        let session = try launcher.makeSession(for: profile, among: [], filesystem: makeFS())
        XCTAssertEqual(session.title, "sh")
    }

    func testMakeSessionDelegatesToRemoteWhenTransportIsRegistered() throws {
        let profile = remoteProfile()
        let withTransport = ProfileLauncher(store: makeStore(), remoteTransport: LoopbackTransport())
        let session = try withTransport.makeSession(for: profile, among: [], filesystem: makeFS())
        XCTAssertEqual(session.profileID, profile.id)
        XCTAssertTrue(session.fullTranscript().contains("deploy@box.example.com:22"))

        let withoutTransport = ProfileLauncher(store: makeStore())
        XCTAssertThrowsError(try withoutTransport.makeSession(for: profile, among: [], filesystem: makeFS()))
    }

    func testRemoteRequestFromProfileIncludesArguments() throws {
        var profile = remoteProfile()
        profile.command = "claude"
        profile.arguments = ["--model", "sonnet"]
        let request = try ProfileLauncher.remoteRequest(for: profile)
        XCTAssertEqual(request.command, "claude --model sonnet")
    }

    func testRunRedactsCredentialFromTransportFailure() async throws {
        struct SecretBoom: Error, CustomStringConvertible {
            var description: String { "auth failed for s3cret-keychain-value-xyz" }
        }
        final class SecretFailingTransport: RemoteTransport {
            func execute(_ request: RemoteRequest, credential: String?, deadline: TimeInterval?) async throws -> RemoteResult {
                throw SecretBoom()
            }
        }
        let launcher = ProfileLauncher(store: makeStore())
        let session = try launcher.makeRemoteSession(
            for: remoteProfile(), among: [], filesystem: makeFS(), transport: SecretFailingTransport()
        )
        var redactor = SecretRedactor(secrets: [])
        redactor.add("s3cret-keychain-value-xyz")
        session.redactor = redactor

        do {
            _ = try await ProfileLauncher.run(
                try ProfileLauncher.remoteRequest(for: remoteProfile()),
                on: SecretFailingTransport(),
                credential: "s3cret-keychain-value-xyz",
                in: session
            )
            XCTFail("expected a transport failure")
        } catch let error as ProfileLauncher.RemoteLaunchError {
            XCTAssertFalse(String(describing: error).contains("s3cret-keychain-value-xyz"))
        }
        XCTAssertFalse(session.fullTranscript().contains("s3cret-keychain-value-xyz"))
    }

    func testLoopbackTransportHandlerExecutesViaCoreSession() async throws {
        let transport = LoopbackTransport { request, _ in
            let inner = ShellSession(filesystem: InMemoryFileSystem())
            var output = ""
            let code = inner.run(request.command) { entry in
                if entry.stream == .output { output += entry.text }
            }
            return RemoteResult(stdout: output, stderr: "", exitCode: code)
        }
        var profile = remoteProfile()
        profile.command = "echo hello-remote | wc -w"
        let launcher = ProfileLauncher(store: makeStore(), remoteTransport: transport)
        let session = try launcher.makeSession(for: profile, among: [], filesystem: makeFS())
        let exit = try await ProfileLauncher.run(
            try ProfileLauncher.remoteRequest(for: profile),
            on: transport,
            credential: nil,
            in: session
        )
        XCTAssertEqual(exit, 0)
        XCTAssertTrue(session.fullTranscript().contains("1"))
    }

    func testBackendCapabilityReflectsRemoteTransportPresence() {
        let unavailable = BackendCapability.current(platform: .iOS, hasRemoteTransport: false)
            .first { $0.backend == .remote }
        XCTAssertEqual(unavailable?.availability, .requiresSetup)

        let available = BackendCapability.current(platform: .iOS, hasRemoteTransport: true)
            .first { $0.backend == .remote }
        XCTAssertEqual(available?.availability, .available)
    }
}
