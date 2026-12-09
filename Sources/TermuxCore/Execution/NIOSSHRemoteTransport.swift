import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// A real SSH exec transport. Password authentication is supported; server
/// identity is pinned to the OpenSSH public key configured in the profile.
/// Interactive PTY sessions are intentionally handled by a separate API.
public struct NIOSSHRemoteTransport: RemoteTransport {
    public enum Failure: Error, CustomStringConvertible {
        case missingPinnedHostKey
        case invalidPinnedHostKey
        case unsupportedAuthentication(RemoteRequest.AuthMethod)
        case missingPassword
        case outputTooLarge
        case timedOut
        case invalidChannelType
        case passwordAuthenticationUnavailable

        public var description: String {
            switch self {
            case .missingPinnedHostKey:
                return "SSH refused the connection because this profile has no pinned host public key."
            case .invalidPinnedHostKey:
                return "The pinned SSH host key is not a valid OpenSSH public key."
            case .unsupportedAuthentication(let method):
                return "SSH authentication method \(method.displayName) is not supported by this transport yet."
            case .missingPassword:
                return "The SSH password is missing from the Keychain."
            case .outputTooLarge:
                return "The remote command exceeded the 8 MiB output limit."
            case .timedOut:
                return "The remote SSH command timed out."
            case .invalidChannelType:
                return "The SSH server opened an unexpected channel type."
            case .passwordAuthenticationUnavailable:
                return "The SSH server does not offer password authentication."
            }
        }
    }

    public init() {}

    public func execute(
        _ request: RemoteRequest,
        credential: String?,
        deadline: TimeInterval?
    ) async throws -> RemoteResult {
        try request.validate()
        guard let pinned = request.hostKey, !pinned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.missingPinnedHostKey
        }
        guard request.auth == .password else {
            throw Failure.unsupportedAuthentication(request.auth)
        }
        guard let credential, !credential.isEmpty else { throw Failure.missingPassword }
        let expectedKey: NIOSSHPublicKey
        do {
            expectedKey = try NIOSSHPublicKey(openSSHPublicKey: pinned)
        } catch {
            throw Failure.invalidPinnedHostKey
        }

        let auth = PasswordAuthentication(username: request.user, password: credential)
        let hostKey = PinnedHostKey(expected: expectedKey)
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(20))
            .channelInitializer { channel in
                let handler = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostKey)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )
                return channel.pipeline.addHandler(handler)
            }

        let tcp = try await bootstrap.connect(host: request.host, port: request.port).get()
        do {
            let ssh = try await tcp.pipeline.handler(type: NIOSSHHandler.self).get()
            let outputPromise = tcp.eventLoop.makePromise(of: RemoteResult.self)
            let output = SSHCommandOutput(promise: outputPromise)
            let channelPromise = tcp.eventLoop.makePromise(of: Channel.self)
            ssh.createChannel(channelPromise) { channel, type in
                guard type == .session else {
                    return channel.eventLoop.makeFailedFuture(Failure.invalidChannelType)
                }
                return channel.pipeline.addHandler(output)
            }
            let commandChannel = try await channelPromise.futureResult.get()
            let requestEvent = SSHChannelRequestEvent.ExecRequest(command: request.command, wantReply: true)
            try await commandChannel.triggerUserOutboundEvent(requestEvent).get()

            let timeoutTask: Scheduled<Void>? = deadline.map { interval in
                tcp.eventLoop.scheduleTask(in: .nanoseconds(Int64(max(0.1, interval) * 1_000_000_000))) {
                    outputPromise.fail(Failure.timedOut)
                    commandChannel.close(promise: nil)
                }
            }
            defer { timeoutTask?.cancel() }

            let result = try await outputPromise.futureResult.get()
            try? await commandChannel.close().get()
            try? await tcp.close().get()
            return result
        } catch {
            try? await tcp.close().get()
            throw error
        }
    }
}

private struct PasswordAuthentication: NIOSSHClientUserAuthenticationDelegate {
    let username: String
    let password: String

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.password) else {
            nextChallengePromise.fail(NIOSSHRemoteTransport.Failure.passwordAuthenticationUnavailable)
            return
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .password(.init(password: password))
            )
        )
    }
}

private struct PinnedHostKey: NIOSSHClientServerAuthenticationDelegate {
    let expected: NIOSSHPublicKey

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard hostKey == expected else {
            validationCompletePromise.fail(NIOSSHRemoteTransport.Failure.invalidPinnedHostKey)
            return
        }
        validationCompletePromise.succeed(())
    }
}

private final class SSHCommandOutput: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let promise: EventLoopPromise<RemoteResult>
    private var stdout = Data()
    private var stderr = Data()
    private var exitCode: Int32 = 0
    private var completed = false
    private let outputLimit = 8 * 1024 * 1024

    init(promise: EventLoopPromise<RemoteResult>) {
        self.promise = promise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure {
            context.fireErrorCaught($0)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let packet = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = packet.data else { return }
        switch packet.type {
        case .channel: stdout.append(contentsOf: buffer.readableBytesView)
        case .stdErr: stderr.append(contentsOf: buffer.readableBytesView)
        default: return
        }
        guard stdout.count + stderr.count <= outputLimit else {
            finish(.failure(NIOSSHRemoteTransport.Failure.outputTooLarge), context: context)
            return
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let status = event as? SSHChannelRequestEvent.ExitStatus {
            exitCode = Int32(status.exitStatus)
            finish(.success(RemoteResult(
                stdout: String(decoding: stdout, as: UTF8.self),
                stderr: String(decoding: stderr, as: UTF8.self),
                exitCode: exitCode
            )), context: context)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error), context: context)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !completed {
            finish(.success(RemoteResult(
                stdout: String(decoding: stdout, as: UTF8.self),
                stderr: String(decoding: stderr, as: UTF8.self),
                exitCode: exitCode
            )), context: context)
        }
        context.fireChannelInactive()
    }

    private func finish(_ result: Result<RemoteResult, Error>, context: ChannelHandlerContext) {
        guard !completed else { return }
        completed = true
        promise.completeWith(result)
        if case .failure = result { context.close(promise: nil) }
    }
}
