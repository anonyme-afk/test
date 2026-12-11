import Foundation
import NIOCore
import NIOSSH

/// Builds the client authentication delegate for a `RemoteRequest`.
///
/// Shared by the exec transport and the interactive PTY session so both accept
/// exactly the same credentials: a password, a public key, or nothing for an
/// agent. swift-nio-ssh implements public-key, password and host-based auth
/// only, so keyboard-interactive is refused with a message that says so
/// instead of hanging after the handshake.
enum SSHAuthentication {

    static func make(
        for request: RemoteRequest,
        credential: String?
    ) throws -> NIOSSHClientUserAuthenticationDelegate {
        switch request.auth {
        case .password:
            guard let credential, !credential.isEmpty else {
                throw SSHSession.Failure.missingCredential
            }
            return PasswordAuthentication(username: request.user, password: credential)

        case .key:
            guard let credential, !credential.isEmpty else {
                throw SSHSession.Failure.missingCredential
            }
            do {
                let key = try SSHKeyLoader.load(credential)
                return PrivateKeyAuthentication(username: request.user, key: key)
            } catch {
                throw SSHSession.Failure.invalidPrivateKey(String(describing: error))
            }

        case .keyboardInteractive:
            throw SSHSession.Failure.unsupportedAuth(.keyboardInteractive)

        case .agent:
            throw SSHSession.Failure.unsupportedAuth(.agent)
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
            nextChallengePromise.fail(SSHSession.Failure.unsupportedAuth(.password))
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

private struct PrivateKeyAuthentication: NIOSSHClientUserAuthenticationDelegate {
    let username: String
    let key: NIOSSHPrivateKey

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            nextChallengePromise.fail(SSHSession.Failure.unsupportedAuth(.key))
            return
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .privateKey(.init(privateKey: key))
            )
        )
    }
}
