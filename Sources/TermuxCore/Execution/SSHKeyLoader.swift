import Foundation
import Crypto
import NIOCore
import NIOSSH

/// A minimal reader for the SSH wire encoding (`uint32` length + bytes) used
/// inside an OpenSSH key file. NIOSSH keeps its own version internal, so this
/// stays here instead of reaching into the library.
private extension ByteBuffer {
    mutating func readSSHString() -> ByteBuffer? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readSlice(length: Int(length))
    }

    mutating func readUInt32() -> UInt32? {
        readInteger(as: UInt32.self)
    }
}

private extension ByteBuffer {
    /// The bytes as `Data`, which is what the crypto initializers take.
    var data: Data { Data(readableBytesView) }
}

/// Reads an OpenSSH private key file into a `NIOSSHPrivateKey`.
///
/// Only what `ssh-keygen` writes by default is supported: the
/// `openssh-key-v1` container holding an **unencrypted** ed25519, ECDSA P-256,
/// P-384 or P-521 key. Encrypted keys and RSA are rejected with a message that
/// says what to do instead, rather than a generic parse error.
///
/// RSA is not a limitation of this app: swift-nio-ssh only signs with the
/// Curve25519 and NIST-P curves, so a 4096-bit RSA key could not be used even
/// if it parsed.
public enum SSHKeyLoader {

    public enum KeyError: Error, CustomStringConvertible {
        case notPEM
        case unsupportedContainer
        case encrypted
        case unsupportedAlgorithm(String)
        case malformed(String)

        public var description: String {
            switch self {
            case .notPEM:
                return "The key is not in OpenSSH format (expected '-----BEGIN OPENSSH PRIVATE KEY-----'). Convert it with: ssh-keygen -p -m RFC4716 -f key"
            case .unsupportedContainer:
                return "The key container is not the OpenSSH 'openssh-key-v1' format."
            case .encrypted:
                return "This private key is passphrase-protected, which is not supported. Store a decrypted key in the Keychain, or use an ssh-agent."
            case .unsupportedAlgorithm(let name):
                return "The key algorithm '\(name)' is not supported. Use an ed25519 or ECDSA (P-256/P-384/P-521) key: ssh-keygen -t ed25519 -f key"
            case .malformed(let detail):
                return "The private key could not be read: \(detail)"
            }
        }
    }

    private static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = "openssh-key-v1\u{0}"

    /// Parses `text` and returns the key plus its public half, ready for
    /// pinning or for showing to the user.
    public static func load(_ text: String) throws -> NIOSSHPrivateKey {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(header), trimmed.hasSuffix(footer) else { throw KeyError.notPEM }
        let body = trimmed
            .dropFirst(header.count)
            .dropLast(footer.count)
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let raw = Data(base64Encoded: body) else { throw KeyError.malformed("invalid base64") }

        var buffer = ByteBufferAllocator().buffer(capacity: raw.count)
        buffer.writeBytes(raw)
        let magicBytes = Array(magic.utf8)
        guard buffer.readBytes(length: magicBytes.count).map({ Array($0) }) == magicBytes else {
            throw KeyError.unsupportedContainer
        }

        // ciphername, kdfname, kdfoptions
        guard let cipher = buffer.readSSHString(),
              let kdfName = buffer.readSSHString(),
              let _ = buffer.readSSHString() else {
            throw KeyError.malformed("truncated header")
        }
        guard String(decoding: cipher.readableBytesView, as: UTF8.self) == "none",
              String(decoding: kdfName.readableBytesView, as: UTF8.self) == "none" else {
            throw KeyError.encrypted
        }

        // A single key per file.
        guard let keyCount = buffer.readUInt32(), keyCount == 1 else {
            throw KeyError.malformed("expected exactly one key")
        }
        guard let _ = buffer.readSSHString() else { throw KeyError.malformed("missing public key") }
        guard let privateBlock = buffer.readSSHString() else { throw KeyError.malformed("missing private key") }

        var priv = privateBlock
        guard let check1 = priv.readUInt32(),
              let check2 = priv.readUInt32() else {
            throw KeyError.malformed("truncated private block")
        }
        guard check1 == check2 else { throw KeyError.malformed("key checksum mismatch") }
        guard let algorithmBytes = priv.readSSHString() else { throw KeyError.malformed("missing algorithm") }
        let algorithm = String(decoding: algorithmBytes.readableBytesView, as: UTF8.self)

        switch algorithm {
        case "ssh-ed25519":
            // OpenSSH stores the 32-byte public key, then a 64-byte private
            // blob that is the 32-byte seed followed by the same public key.
            guard let _ = priv.readSSHString(),
                  let privateBlob = priv.readSSHString(), privateBlob.readableBytes == 64 else {
                throw KeyError.malformed("invalid ed25519 key material")
            }
            let seed = privateBlob.getBytes(at: privateBlob.readerIndex, length: 32) ?? []
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed))
            return NIOSSHPrivateKey(ed25519Key: key)

        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard let curveBytes = priv.readSSHString(),
                  let point = priv.readSSHString(),
                  let scalar = priv.readSSHString() else {
                throw KeyError.malformed("invalid ECDSA key material")
            }
            let curve = String(decoding: curveBytes.readableBytesView, as: UTF8.self)
            // `d` is an mpint: it may carry a leading zero (to keep it
            // positive) or be shorter than the curve size, while the crypto
            // initializer wants exactly the curve's byte count.
            let fieldSize: Int
            switch curve {
            case "nistp256": fieldSize = 32
            case "nistp384": fieldSize = 48
            default: fieldSize = 66
            }
            var scalarBytes = Array(scalar.readableBytesView)
            while scalarBytes.count > fieldSize, scalarBytes.first == 0 {
                scalarBytes.removeFirst()
            }
            while scalarBytes.count < fieldSize {
                scalarBytes.insert(0, at: 0)
            }
            let scalarData = Data(scalarBytes)
            switch curve {
            case "nistp256":
                let key = try P256.Signing.PrivateKey(rawRepresentation: scalarData)
                guard key.publicKey.x963Representation == point.data else {
                    throw KeyError.malformed("public key does not match the private scalar")
                }
                return NIOSSHPrivateKey(p256Key: key)
            case "nistp384":
                let key = try P384.Signing.PrivateKey(rawRepresentation: scalarData)
                guard key.publicKey.x963Representation == point.data else {
                    throw KeyError.malformed("public key does not match the private scalar")
                }
                return NIOSSHPrivateKey(p384Key: key)
            case "nistp521":
                let key = try P521.Signing.PrivateKey(rawRepresentation: scalarData)
                guard key.publicKey.x963Representation == point.data else {
                    throw KeyError.malformed("public key does not match the private scalar")
                }
                return NIOSSHPrivateKey(p521Key: key)
            default:
                throw KeyError.unsupportedAlgorithm(curve)
            }

        default:
            throw KeyError.unsupportedAlgorithm(algorithm)
        }
    }

    /// The `ssh-ed25519 AAAA…` line for a loaded key, so the user can paste it
    /// into `authorized_keys` without leaving the app.
    public static func openSSHPublicKey(for key: NIOSSHPrivateKey) -> String {
        String(openSSHPublicKey: key.publicKey)
    }
}
