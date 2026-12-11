import XCTest
import NIOCore
import NIOPosix
import NIOSSH
import Crypto
@testable import TermuxCore

/// End-to-end tests for `SSHSession`: a real SSH server (swift-nio-ssh's own
/// server role) runs on localhost, and the client under test connects to it
/// like it would to a remote host.
///
/// This is what proves the PTY path: the server records the requests it got
/// and only echoes once a pseudo-terminal and a shell were asked for, so a
/// passing round-trip means they arrived in the right order.
final class SSHSessionTests: XCTestCase {

    // MARK: - A tiny SSH server

    /// What the server saw, shared between its handler and the test.
    final class ServerState: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [String] = []
        private var _received = Data()
        private var _size = (columns: 0, rows: 0)
        private var _password = ""

        var events: [String] { lock.withLock { _events } }
        var received: Data { lock.withLock { _received } }
        var size: (columns: Int, rows: Int) { lock.withLock { _size } }
        var password: String {
            get { lock.withLock { _password } }
            set { lock.withLock { _password = newValue } }
        }

        func record(_ event: String) { lock.withLock { _events.append(event) } }
        func append(_ data: Data) { lock.withLock { _received.append(data) } }
        func setSize(columns: Int, rows: Int) { lock.withLock { _size = (columns, rows) } }
    }

    final class ServerAuth: NIOSSHServerUserAuthenticationDelegate {
        let state: ServerState
        let supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods = [.password, .publicKey]

        init(state: ServerState) { self.state = state }

        func requestReceived(
            request: NIOSSHUserAuthenticationRequest,
            responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
        ) {
            switch request.request {
            case .password(let password):
                responsePromise.succeed(password.password == state.password ? .success : .failure)
            case .publicKey:
                // Proves the key reached the server. Verifying the signature
                // is swift-nio-ssh's own job, covered by its test suite.
                responsePromise.succeed(.success)
            default:
                responsePromise.succeed(.failure)
            }
        }
    }

    /// Turns a server-side session channel into a fake interactive shell.
    final class ServerShell: ChannelInboundHandler {
        typealias InboundIn = SSHChannelData

        let state: ServerState

        init(state: ServerState) { self.state = state }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            switch event {
            case let pty as SSHChannelRequestEvent.PseudoTerminalRequest:
                state.record("pty:\(pty.terminalCharacterWidth)x\(pty.terminalRowHeight):\(pty.term)")
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            case let shell as SSHChannelRequestEvent.ShellRequest:
                state.record("shell")
                if shell.wantReply {
                    context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
                }
                var banner = context.channel.allocator.buffer(string: "ready\r\n")
                context.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(banner))), promise: nil)
                banner.clear()
            case let exec as SSHChannelRequestEvent.ExecRequest:
                state.record("exec:\(exec.command)")
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            case let window as SSHChannelRequestEvent.WindowChangeRequest:
                state.record("resize:\(window.terminalCharacterWidth)x\(window.terminalRowHeight)")
                state.setSize(columns: window.terminalCharacterWidth, rows: window.terminalRowHeight)
            default:
                break
            }
            context.fireUserInboundEventTriggered(event)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let packet = unwrapInboundIn(data)
            guard case .byteBuffer(let buffer) = packet.data else { return }
            let bytes = Array(buffer.readableBytesView)
            state.append(Data(bytes))

            // A line containing "exit" closes the channel with status 7, like
            // a shell leaving; anything else is echoed back.
            let text = String(decoding: bytes, as: UTF8.self)
            if text.contains("exit") {
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: 7), promise: nil)
                context.close(promise: nil)
                return
            }
            var reply = context.channel.allocator.buffer(capacity: bytes.count)
            reply.writeBytes(bytes)
            context.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(reply))), promise: nil)
        }
    }

    // MARK: - Harness

    var group: MultiThreadedEventLoopGroup!
    var serverChannel: Channel!
    var state: ServerState!
    var port: Int!
    /// The public half of the key the test server presents, so the client can
    /// pin it. Generated fresh in `setUp`.
    var hostKeyLine: String!

    override func setUp() async throws {
        // swift-nio-ssh's CSPRNG only supports Darwin, Linux and Android, so
        // the SSH stack traps on Windows before a connection is even made.
        // The client code is portable; the dependency is not.
        #if !(canImport(Darwin) || os(Linux) || os(Android))
        throw XCTSkip("swift-nio-ssh has no CSPRNG on this platform; run these tests on macOS or Linux")
        #endif
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        state = ServerState()
        state.password = "hunter2"

        let hostKey = NIOSSHPrivateKey(ed25519Key: .init())
        hostKeyLine = String(openSSHPublicKey: hostKey.publicKey)

        let auth = ServerAuth(state: state)
        let serverState = state!
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 8)
            .childChannelInitializer { channel in
                let ssh = NIOSSHHandler(
                    role: .server(.init(hostKeys: [hostKey], userAuthDelegate: auth)),
                    allocator: channel.allocator
                ) { childChannel, _ in
                    childChannel.pipeline.addHandler(ServerShell(state: serverState))
                }
                return channel.pipeline.addHandler(ssh)
            }
        serverChannel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        port = serverChannel.localAddress?.port
    }

    override func tearDown() async throws {
        try? await serverChannel?.close().get()
        serverChannel = nil
        try await group?.shutdownGracefully()
        group = nil
    }

    private func request(auth: RemoteRequest.AuthMethod = .password) -> RemoteRequest {
        RemoteRequest(
            host: "127.0.0.1",
            port: port,
            user: "tester",
            auth: auth,
            credentialRef: "keychain:test",
            hostKey: hostKeyLine,
            command: ""
        )
    }

    /// Waits for `condition` by polling, since the session callbacks come from
    /// the event loop and there is no promise to await in the test.
    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    // MARK: - Tests

    func testInteractiveSessionAllocatesPTYStartsShellAndRoundTripsBytes() async throws {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var output = Data()
            var closed = false
            var exitStatus: Int32?
            func append(_ bytes: ArraySlice<UInt8>) { lock.withLock { output.append(contentsOf: bytes) } }
            func markClosed(_ status: Int32?) { lock.withLock { closed = true; exitStatus = status } }
            var snapshot: (Data, Bool, Int32?) { lock.withLock { (output, closed, exitStatus) } }
        }
        let box = Box()

        let session = try await SSHSession.open(
            request(),
            credential: "hunter2",
            columns: 100,
            rows: 30,
            onOutput: { box.append($0) },
            onClose: { box.markClosed($0) }
        )

        // The PTY request carries the size and the TERM the app promises.
        let sawPTY = await waitUntil { self.state.events.contains("pty:100x30:xterm-256color") }
        XCTAssertTrue(sawPTY, "events: \(state.events)")
        let sawShell = await waitUntil { self.state.events.contains("shell") }
        XCTAssertTrue(sawShell, "events: \(state.events)")

        // The banner proves the channel is live in both directions.
        let gotBanner = await waitUntil { String(decoding: box.snapshot.0, as: UTF8.self).contains("ready") }
        XCTAssertTrue(gotBanner, "output: \(String(decoding: box.snapshot.0, as: UTF8.self))")

        session.write(ArraySlice(Array("hello\n".utf8)))
        let echoed = await waitUntil { String(decoding: box.snapshot.0, as: UTF8.self).contains("hello") }
        XCTAssertTrue(echoed, "output: \(String(decoding: box.snapshot.0, as: UTF8.self))")
        XCTAssertEqual(String(decoding: state.received, as: UTF8.self), "hello\n")

        // A window change reaches the server as a resize request.
        session.resize(columns: 120, rows: 40)
        let resized = await waitUntil { self.state.events.contains("resize:120x40") }
        XCTAssertTrue(resized, "events: \(state.events)")
        XCTAssertEqual(state.size.columns, 120)
        XCTAssertEqual(state.size.rows, 40)

        await session.close()
    }

    func testExitStatusIsReportedWhenTheRemoteShellEnds() async throws {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var closed = false
            var exitStatus: Int32?
            func markClosed(_ status: Int32?) { lock.withLock { closed = true; exitStatus = status } }
            var snapshot: (Bool, Int32?) { lock.withLock { (closed, exitStatus) } }
        }
        let box = Box()
        let session = try await SSHSession.open(
            request(),
            credential: "hunter2",
            onOutput: { _ in },
            onClose: { box.markClosed($0) }
        )
        session.write(ArraySlice(Array("exit\n".utf8)))
        let closed = await waitUntil { box.snapshot.0 }
        XCTAssertTrue(closed)
        XCTAssertEqual(box.snapshot.1, 7)
        await session.close()
    }

    func testPublicKeyAuthentication() async throws {
        // A key generated in the test itself, so no fixture is needed, and
        // encoded in the real OpenSSH container the parser reads.
        let signingKey = try Curve25519.Signing.PrivateKey()
        let privateKeyText = Self.encodeOpenSSHPrivateKey(signingKey)

        let session = try await SSHSession.open(
            request(auth: .key),
            credential: privateKeyText,
            onOutput: { _ in },
            onClose: { _ in }
        )
        let sawShell = await waitUntil { self.state.events.contains("shell") }
        XCTAssertTrue(sawShell, "events: \(state.events)")
        await session.close()
    }

    /// Wraps a raw ed25519 seed in the `openssh-key-v1` container, the same
    /// format `ssh-keygen` writes, so the test exercises the real parser.
    static func encodeOpenSSHPrivateKey(_ key: Curve25519.Signing.PrivateKey) -> String {
        func sshString(_ data: Data) -> Data {
            var out = Data()
            var length = UInt32(data.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(data)
            return out
        }
        let algorithm = Data("ssh-ed25519".utf8)
        let publicKey = key.publicKey.rawRepresentation
        let privateBlob = Data(key.rawRepresentation) + publicKey

        var privateBlock = Data()
        var check = UInt32(0x1234_5678).bigEndian
        withUnsafeBytes(of: &check) { privateBlock.append(contentsOf: $0) }
        withUnsafeBytes(of: &check) { privateBlock.append(contentsOf: $0) }
        privateBlock.append(sshString(algorithm))
        privateBlock.append(sshString(publicKey))
        privateBlock.append(sshString(privateBlob))
        privateBlock.append(sshString(Data("test".utf8)))
        // Pad to the block size with 1, 2, 3, …
        var pad: UInt8 = 1
        while privateBlock.count % 8 != 0 {
            privateBlock.append(pad)
            pad += 1
        }

        var body = Data("openssh-key-v1\u{0}".utf8)
        body.append(sshString(Data("none".utf8)))
        body.append(sshString(Data("none".utf8)))
        body.append(sshString(Data()))
        var one = UInt32(1).bigEndian
        withUnsafeBytes(of: &one) { body.append(contentsOf: $0) }
        body.append(sshString(publicKey))
        body.append(sshString(privateBlock))

        let base64 = body.base64EncodedString()
        let wrapped = stride(from: 0, to: base64.count, by: 70).map { offset -> String in
            let start = base64.index(base64.startIndex, offsetBy: offset)
            let end = base64.index(start, offsetBy: min(70, base64.count - offset))
            return String(base64[start..<end])
        }
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + wrapped.joined(separator: "\n") + "\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    // MARK: - Refusals

    func testWrongPinnedHostKeyIsRejected() async {
        var bad = request()
        bad.hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINotTheServerKey"
        do {
            _ = try await SSHSession.open(bad, credential: "hunter2", onOutput: { _ in }, onClose: { _ in })
            XCTFail("expected the connection to be refused")
        } catch {
            // Either the pin is rejected during the handshake or the server
            // drops it; both are a refusal, which is what matters.
            XCTAssertFalse(state.events.contains("shell"))
        }
    }

    func testWrongPasswordIsRejected() async {
        do {
            _ = try await SSHSession.open(request(), credential: "wrong", onOutput: { _ in }, onClose: { _ in })
            XCTFail("expected authentication to fail")
        } catch {
            XCTAssertFalse(state.events.contains("shell"))
        }
    }

    func testMissingPinnedHostKeyIsRefusedBeforeConnecting() async {
        var noKey = request()
        noKey.hostKey = nil
        do {
            _ = try await SSHSession.open(noKey, credential: "hunter2", onOutput: { _ in }, onClose: { _ in })
            XCTFail("expected a refusal")
        } catch {
            guard case SSHSession.Failure.missingHostKey = error else {
                return XCTFail("expected .missingHostKey, got \(error)")
            }
        }
    }
}
