import Foundation
import Crypto
import NIOCore
import NIOPosix
import NIOSSH

/// An SSH connection that keeps a channel open with a pseudo-terminal.
///
/// This is the difference between "run a command and read its output" and a
/// real remote shell: with a PTY allocated, `vim`, `htop`, `tmux` and anything
/// else that redraws the screen works, because the server line-disciplines the
/// stream and sends escape sequences this app's terminal already renders.
///
/// The transport is deliberately small: one channel, raw bytes in both
/// directions, and a window-change request for when the terminal resizes.
public final class SSHSession: @unchecked Sendable {

    public enum Failure: Error, CustomStringConvertible {
        case missingHostKey
        case invalidHostKey
        /// The host presented a different key than the one recorded earlier.
        case hostKeyChanged(host: String, previous: String, presented: String)
        case unsupportedAuth(RemoteRequest.AuthMethod)
        case missingCredential
        case invalidPrivateKey(String)
        case ptyRefused
        case shellRefused
        case closed

        public var description: String {
            switch self {
            case .missingHostKey:
                return "SSH refused the connection because this profile has no pinned host public key."
            case .invalidHostKey:
                return "The pinned SSH host key is not a valid OpenSSH public key."
            case .hostKeyChanged(let host, let previous, let presented):
                return """
                The host key of \(host) changed: refusing to connect.
                known:    \(previous)
                offered:  \(presented)
                If the server really rotated its key, forget the old one first (ssh-forget-host \(host)).
                """
            case .unsupportedAuth(let method):
                return "\(method.displayName) authentication is not supported by this transport."
            case .missingCredential:
                return "The SSH credential is missing from the Keychain."
            case .invalidPrivateKey(let detail):
                return "The SSH private key could not be used: \(detail)"
            case .ptyRefused:
                return "The server refused to allocate a pseudo-terminal, so an interactive session is not possible."
            case .shellRefused:
                return "The server refused to start a shell."
            case .closed:
                return "The SSH session is closed."
            }
        }
    }

    /// Bytes from the server, already decoded: the terminal view feeds them to
    /// its VT parser exactly as it does for a local command.
    public var onOutput: ((ArraySlice<UInt8>) -> Void)?
    /// Called once when the channel closes, with the exit status if the server
    /// reported one.
    public var onClose: ((Int32?) -> Void)?

    private let group: MultiThreadedEventLoopGroup
    private var tcpChannel: Channel?
    private var sessionChannel: Channel?
    private let lock = NSLock()
    private var closed = false
    private var exitStatus: Int32?

    private init(group: MultiThreadedEventLoopGroup) {
        self.group = group
    }

    /// Connects, authenticates, allocates a PTY and starts a shell.
    ///
    /// `credential` is the secret behind the request's `keychain:` reference:
    /// a password, a keyboard-interactive answer, or an OpenSSH private key.
    ///
    /// Host key checking is either pinned (when the profile carries one) or
    /// trust-on-first-use against `knownHostsPath`, which is what OpenSSH does
    /// by default. Pass nil for `knownHosts` to require a pinned key.
    public static func open(
        _ request: RemoteRequest,
        credential: String?,
        terminalType: String = "xterm-256color",
        columns: Int = 80,
        rows: Int = 24,
        knownHosts: KnownHosts.Configuration? = nil,
        onOutput: @escaping (ArraySlice<UInt8>) -> Void,
        onClose: @escaping (Int32?) -> Void
    ) async throws -> SSHSession {
        try request.validate()

        // A pinned key wins when the profile has one: it is a deliberate,
        // stronger statement than "trust the first key I saw".
        let serverAuth: NIOSSHClientServerAuthenticationDelegate
        if let pinned = request.hostKey, !pinned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expectedKey: NIOSSHPublicKey
            do {
                expectedKey = try NIOSSHPublicKey(openSSHPublicKey: pinned)
            } catch {
                throw Failure.invalidHostKey
            }
            serverAuth = PinnedHostKey(expected: expectedKey)
        } else if let knownHosts {
            serverAuth = TrustOnFirstUseHostKey(
                host: "\(request.host):\(request.port)",
                path: knownHosts.path,
                filesystem: knownHosts.filesystem
            )
        } else {
            throw Failure.missingHostKey
        }

        let auth = try SSHAuthentication.make(for: request, credential: credential)

        let group = MultiThreadedEventLoopGroup.singleton
        let session = SSHSession(group: group)
        session.onOutput = onOutput
        session.onClose = onClose

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(20))
            .channelInitializer { channel in
                let handler = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: serverAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )
                return channel.pipeline.addHandler(handler)
            }

        let tcp = try await bootstrap.connect(host: request.host, port: request.port).get()
        session.tcpChannel = tcp
        do {
            let ssh = try await tcp.pipeline.handler(type: NIOSSHHandler.self).get()

            let channelPromise = tcp.eventLoop.makePromise(of: Channel.self)
            let outputHandler = SessionOutputHandler(
                onOutput: { bytes in session.onOutput?(bytes) },
                onExit: { status in
                    session.lock.withLock { session.exitStatus = status }
                },
                onClosed: {
                    let (alreadyClosed, status) = session.lock.withLock {
                        let previous = session.closed
                        session.closed = true
                        return (previous, session.exitStatus)
                    }
                    if !alreadyClosed { session.onClose?(status) }
                }
            )
            ssh.createChannel(channelPromise) { channel, type in
                guard type == .session else {
                    return channel.eventLoop.makeFailedFuture(Failure.closed)
                }
                return channel.pipeline.addHandler(outputHandler)
            }
            // A refused handshake (bad host key, wrong password) closes the
            // connection without ever answering the channel request, so the
            // promise alone would wait forever. The close and a timeout both
            // fail it, which is what turns a hung connection into the error
            // the UI shows.
            let channel = try await Self.awaitReply(
                channelPromise,
                on: tcp,
                failure: Failure.closed
            )
            session.sessionChannel = channel

            // PTY first, then the shell: the order matters to every server.
            let ptyPromise = channel.eventLoop.makePromise(of: Void.self)
            channel.triggerUserOutboundEvent(
                SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: terminalType,
                    terminalCharacterWidth: columns,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    // ECHO and ICANON off: the app echoes locally, and the
                    // remote program needs every keystroke as it arrives.
                    terminalModes: SSHTerminalModes([
                        .ECHO: .init(rawValue: 0),
                        .ICANON: .init(rawValue: 0),
                    ])
                ),
                promise: ptyPromise
            )
            do {
                try await Self.awaitReply(ptyPromise, on: channel, failure: Failure.ptyRefused)
            } catch {
                throw Failure.ptyRefused
            }

            let shellPromise = channel.eventLoop.makePromise(of: Void.self)
            channel.triggerUserOutboundEvent(
                SSHChannelRequestEvent.ShellRequest(wantReply: true),
                promise: shellPromise
            )
            do {
                try await Self.awaitReply(shellPromise, on: channel, failure: Failure.shellRefused)
            } catch {
                throw Failure.shellRefused
            }
            return session
        } catch {
            try? await tcp.close().get()
            throw error
        }
    }

    /// Waits for a request reply, but never past the channel closing or
    /// `timeout`: a server that refuses the handshake closes the connection
    /// without replying, and an `await` on the bare promise would hang.
    private static func awaitReply<T>(
        _ promise: EventLoopPromise<T>,
        on channel: Channel,
        timeout: TimeAmount = .seconds(15),
        failure: Failure
    ) async throws -> T {
        let timeoutTask = channel.eventLoop.scheduleTask(in: timeout) {
            promise.fail(failure)
        }
        channel.closeFuture.whenComplete { _ in
            promise.fail(failure)
        }
        defer { timeoutTask.cancel() }
        return try await promise.futureResult.get()
    }

    /// Sends keystrokes (or anything else the user typed) to the remote shell.
    public func write(_ bytes: ArraySlice<UInt8>) {
        guard let channel = sessionChannel, channel.isActive else { return }
        var buffer = channel.allocator.buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    /// Tells the server the terminal changed size, so `vim` and `tmux` redraw
    /// correctly after a rotation.
    public func resize(columns: Int, rows: Int) {
        guard let channel = sessionChannel, channel.isActive else { return }
        channel.triggerUserOutboundEvent(
            SSHChannelRequestEvent.WindowChangeRequest(
                terminalCharacterWidth: columns,
                terminalRowHeight: rows,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0
            ),
            promise: nil
        )
    }

    /// Sends `exit`, then closes the channel.
    public func close() async {
        lock.withLock { closed = true }
        if let channel = sessionChannel {
            try? await channel.close().get()
        }
        if let tcp = tcpChannel {
            try? await tcp.close().get()
        }
    }
}

/// The host key check shared by every SSH entry point: the server must present
/// exactly the key the profile pinned, or the connection is refused.
struct PinnedHostKey: NIOSSHClientServerAuthenticationDelegate {
    let expected: NIOSSHPublicKey

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard hostKey == expected else {
            validationCompletePromise.fail(SSHSession.Failure.invalidHostKey)
            return
        }
        validationCompletePromise.succeed(())
    }
}

// MARK: - Channel output

/// Collects the server's bytes and reports the exit status.
///
/// Nothing is buffered beyond one read: a terminal session can run for hours,
/// so every chunk goes straight to the view.
private final class SessionOutputHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let onOutput: (ArraySlice<UInt8>) -> Void
    private let onExit: (Int32?) -> Void
    private let onClosed: () -> Void
    private var reportedExit = false

    init(
        onOutput: @escaping (ArraySlice<UInt8>) -> Void,
        onExit: @escaping (Int32?) -> Void,
        onClosed: @escaping () -> Void
    ) {
        self.onOutput = onOutput
        self.onExit = onExit
        self.onClosed = onClosed
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let packet = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = packet.data else { return }
        // stderr is merged into the same stream: in a PTY session the server
        // usually sends everything on the channel stream anyway, and a terminal
        // shows both the same way.
        onOutput(ArraySlice(Array(buffer.readableBytesView)))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let status = event as? SSHChannelRequestEvent.ExitStatus, !reportedExit {
            reportedExit = true
            onExit(Int32(status.exitStatus))
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !reportedExit {
            reportedExit = true
            onExit(nil)
        }
        onClosed()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onClosed()
        context.close(promise: nil)
    }
}
