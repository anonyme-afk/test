import Foundation
import Crypto
import NIOCore
import NIOSSH

/// A `known_hosts` store: trust on first use, and a hard stop when a host's key
/// changes.
///
/// Pinning a key by hand in a profile (which the app also supports) is precise
/// but painful: the user has to run `ssh-keyscan` somewhere else first. TOFU is
/// what OpenSSH itself does, and it is the behaviour a terminal user expects:
///
/// * first connection to a host: the key is recorded and the connection goes on;
/// * later connection with the same key: accepted;
/// * later connection with a **different** key: refused, because that is
///   exactly the signature of a man-in-the-middle. The user has to remove the
///   entry deliberately.
///
/// The store is a plain JSON file in the app's filesystem, so it is testable
/// without a network and it can be edited or exported like any other file.
public struct KnownHosts: Equatable, Sendable {

    public struct Entry: Codable, Equatable, Sendable {
        /// `host:port`, so two hosts behind one name stay distinct.
        public var host: String
        /// The OpenSSH public key line, e.g. `ssh-ed25519 AAAA…`.
        public var key: String
        /// SHA-256 fingerprint in the OpenSSH form, for display.
        public var fingerprint: String
        public var added: Date

        public init(host: String, key: String, fingerprint: String, added: Date = Date()) {
            self.host = host
            self.key = key
            self.fingerprint = fingerprint
            self.added = added
        }
    }

    /// What trusting a key means for this connection.
    public enum Verdict: Equatable, Sendable {
        /// Never seen: the caller records the key and connects.
        case newHost
        /// The same key as last time.
        case trusted
        /// A different key than last time: the connection must be refused.
        case changed(previous: String, presented: String)

        public var isAllowed: Bool {
            switch self {
            case .newHost, .trusted: return true
            case .changed: return false
            }
        }
    }

    public private(set) var entries: [Entry]

    /// Where the store lives and which filesystem holds it: the two things a
    /// caller needs to configure trust-on-first-use.
    public struct Configuration: Sendable {
        public var path: String
        public var filesystem: ShellFileSystem

        public init(path: String = KnownHosts.defaultPath, filesystem: ShellFileSystem) {
            self.path = path
            self.filesystem = filesystem
        }
    }

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    // MARK: - Storage

    /// The conventional location inside the sandboxed home directory.
    public static let defaultPath = "/home/user/.ssh/known_hosts.json"

    public static func load(from path: String, filesystem: ShellFileSystem) -> KnownHosts {
        guard let data = try? filesystem.read(path),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return KnownHosts()
        }
        return KnownHosts(entries: entries)
    }

    public func save(to path: String, filesystem: ShellFileSystem) {
        var parent = path
        if let slash = parent.lastIndex(of: "/") {
            parent = String(parent[parent.startIndex..<slash])
        }
        if !parent.isEmpty, !filesystem.exists(parent) {
            try? filesystem.createDirectory(parent)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? filesystem.write(path, data: data)
    }

    // MARK: - Trust

    /// `host` is normally `host:port`.
    public func verdict(for host: String, key: String) -> Verdict {
        guard let entry = entries.first(where: { $0.host == host }) else {
            return .newHost
        }
        return entry.key == key ? .trusted : .changed(previous: entry.key, presented: key)
    }

    /// Records `key` for `host`, replacing an existing entry.
    public mutating func record(host: String, key: String) {
        let fingerprint = KnownHosts.fingerprint(of: key)
        entries.removeAll { $0.host == host }
        entries.append(Entry(host: host, key: key, fingerprint: fingerprint))
    }

    /// Forgets a host, which is the deliberate act needed after a legitimate
    /// server key rotation.
    public mutating func forget(host: String) {
        entries.removeAll { $0.host == host }
    }

    // MARK: - Fingerprints

    /// The OpenSSH SHA-256 fingerprint: base64 of the digest, without padding,
    /// prefixed with `SHA256:`.
    public static func fingerprint(of key: String) -> String {
        let parts = key.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let blob = Data(base64Encoded: parts[1]) else {
            return "SHA256:invalid"
        }
        let digest = SHA256.hash(data: blob)
        let base64 = Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:" + base64
    }

    /// The OpenSSH public key line for a NIOSSH key, so it can be stored.
    public static func openSSHString(of key: NIOSSHPublicKey) -> String {
        String(openSSHPublicKey: key)
    }
}

/// Host key validation backed by `KnownHosts` instead of a pinned key.
///
/// This is the `serverAuthDelegate` an SSH connection uses when the profile has
/// no pinned key. A changed key fails the handshake with a message the UI can
/// show, and a new host is recorded on success.
public final class TrustOnFirstUseHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let path: String
    private let filesystem: ShellFileSystem
    private let lock = NSLock()
    private var store: KnownHosts

    /// The key presented by the server, once the handshake reached it.
    public private(set) var presented: String?

    public init(host: String, path: String = KnownHosts.defaultPath, filesystem: ShellFileSystem) {
        self.host = host
        self.path = path
        self.filesystem = filesystem
        self.store = KnownHosts.load(from: path, filesystem: filesystem)
    }

    public func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = KnownHosts.openSSHString(of: hostKey)
        lock.lock()
        let verdict = store.verdict(for: host, key: key)
        if verdict.isAllowed {
            if verdict == .newHost {
                store.record(host: host, key: key)
                store.save(to: path, filesystem: filesystem)
            }
            presented = key
        }
        lock.unlock()

        switch verdict {
        case .newHost, .trusted:
            validationCompletePromise.succeed(())
        case .changed(let previous, let current):
            validationCompletePromise.fail(SSHSession.Failure.hostKeyChanged(
                host: host,
                previous: previous,
                presented: current
            ))
        }
    }
}
