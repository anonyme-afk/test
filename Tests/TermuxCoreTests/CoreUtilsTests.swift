import XCTest
@testable import TermuxCore

/// The utility commands and the host-key store added for Termux parity.
final class CoreUtilsTests: XCTestCase {

    private func makeSession() -> ShellSession {
        ShellSession(title: "test", filesystem: InMemoryFileSystem(home: "/home/user"))
    }

    private func output(_ session: ShellSession) -> String {
        session.transcript
            .filter { $0.stream == .output || $0.stream == .error }
            .map(\.text)
            .joined()
    }

    private func run(_ session: ShellSession, _ line: String) -> String {
        session.run(line)
        return output(session)
    }

    // MARK: - Path helpers

    func testBasename() {
        let session = makeSession()
        XCTAssertTrue(run(session, "basename /a/b/c.txt").contains("c.txt"))
        XCTAssertTrue(run(session, "basename /a/b/c.txt .txt").contains("c"))
    }

    func testDirname() {
        let session = makeSession()
        XCTAssertTrue(run(session, "dirname /a/b/c.txt").contains("/a/b"))
        XCTAssertTrue(run(session, "dirname plain").contains("."))
    }

    // MARK: - rmdir

    func testRmdirRemovesEmptyDirectoryOnly() {
        let session = makeSession()
        session.run("mkdir /home/user/empty")
        session.run("rmdir /home/user/empty")
        XCTAssertFalse(session.filesystem.exists("/home/user/empty"))

        session.run("mkdir /home/user/full")
        session.run("touch /home/user/full/file")
        let status = session.run("rmdir /home/user/full")
        XCTAssertNotEqual(status, 0)
        XCTAssertTrue(session.filesystem.exists("/home/user/full"))
    }

    // MARK: - expr

    func testExprArithmeticAndComparison() {
        let session = makeSession()
        XCTAssertTrue(run(session, "expr 2 + 3").contains("5"))
        XCTAssertTrue(run(session, "expr 7 % 4").contains("3"))
        XCTAssertEqual(session.run("expr 1 = 1"), 0)
        XCTAssertEqual(session.run("expr 1 = 2"), 1)
    }

    func testExprStringFunctions() {
        let session = makeSession()
        XCTAssertTrue(run(session, "expr length hello").contains("5"))
        XCTAssertTrue(run(session, "expr substr abcdef 2 3").contains("bcd"))
    }

    func testExprDivisionByZeroFails() {
        let session = makeSession()
        XCTAssertNotEqual(session.run("expr 1 / 0"), 0)
    }

    // MARK: - cmp / comm

    func testCmpDetectsEqualityAndDifference() {
        let session = makeSession()
        session.run("echo same > a")
        session.run("echo same > b")
        session.run("echo different > c")
        XCTAssertEqual(session.run("cmp a b"), 0)
        XCTAssertNotEqual(session.run("cmp a c"), 0)
    }

    func testComm() {
        let session = makeSession()
        session.run("printf 'a\\nb\\n' > one")
        session.run("printf 'b\\nc\\n' > two")
        let text = run(session, "comm one two")
        XCTAssertTrue(text.contains("a"))
        XCTAssertTrue(text.contains("b"))
        XCTAssertTrue(text.contains("c"))
    }

    // MARK: - text helpers

    func testTacReversesLines() {
        let session = makeSession()
        session.run("printf 'one\\ntwo\\nthree\\n' > f")
        let text = run(session, "tac f")
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, ["three", "two", "one"])
    }

    func testFoldWraps() {
        let session = makeSession()
        session.run("printf 'abcdefghij\\n' > f")
        XCTAssertEqual(run(session, "fold -w 4 f"), "abcd\nefgh\nij\n")
    }

    func testPaste() {
        let session = makeSession()
        session.run("printf 'a\\nb\\n' > one")
        session.run("printf '1\\n2\\n' > two")
        XCTAssertEqual(run(session, "paste one two"), "a\t1\nb\t2\n")
    }

    func testShufKeepsEveryLine() {
        let session = makeSession()
        session.run("printf 'a\\nb\\nc\\n' > f")
        let lines = run(session, "shuf f").split(separator: "\n").map(String.init)
        XCTAssertEqual(Set(lines), Set(["a", "b", "c"]))
    }

    // MARK: - mktemp / realpath / truncate

    func testMktempCreatesAUniqueFile() {
        let session = makeSession()
        let first = run(session, "mktemp").trimmingCharacters(in: .whitespacesAndNewlines)
        let second = run(session, "mktemp").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(session.filesystem.exists(first))
    }

    func testMktempDirectory() {
        let session = makeSession()
        let path = run(session, "mktemp -d").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(session.filesystem.isDirectory(path))
    }

    func testRealpath() {
        let session = makeSession()
        XCTAssertTrue(run(session, "realpath ../x").contains("/home/x"))
    }

    func testTruncateGrowsAndShrinks() {
        let session = makeSession()
        session.run("printf 'abcdefghij' > f")
        session.run("truncate -s 4 f")
        XCTAssertEqual(session.filesystem.exists("/home/user/f") ? (try? session.filesystem.read("/home/user/f")).map { String(decoding: $0, as: UTF8.self) } : nil, "abcd")
        session.run("truncate -s 6 f")
        let data = (try? session.filesystem.read("/home/user/f")) ?? Data()
        XCTAssertEqual(data.count, 6)
    }

    // MARK: - known_hosts

    func testKnownHostsFirstUseThenTrust() {
        var store = KnownHosts()
        XCTAssertEqual(store.verdict(for: "example.com:22", key: "ssh-ed25519 AAAA"), .newHost)
        store.record(host: "example.com:22", key: "ssh-ed25519 AAAA")
        XCTAssertEqual(store.verdict(for: "example.com:22", key: "ssh-ed25519 AAAA"), .trusted)
    }

    func testKnownHostsRefusesAChangedKey() {
        var store = KnownHosts()
        store.record(host: "example.com:22", key: "ssh-ed25519 AAAA")
        let verdict = store.verdict(for: "example.com:22", key: "ssh-ed25519 BBBB")
        XCTAssertFalse(verdict.isAllowed)
        if case .changed(let previous, let presented) = verdict {
            XCTAssertEqual(previous, "ssh-ed25519 AAAA")
            XCTAssertEqual(presented, "ssh-ed25519 BBBB")
        } else {
            XCTFail("expected .changed")
        }
    }

    func testKnownHostsForgetAllowsTheNewKey() {
        var store = KnownHosts()
        store.record(host: "example.com:22", key: "ssh-ed25519 AAAA")
        store.forget(host: "example.com:22")
        XCTAssertEqual(store.verdict(for: "example.com:22", key: "ssh-ed25519 BBBB"), .newHost)
    }

    func testKnownHostsRoundTripsThroughTheFilesystem() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        var store = KnownHosts()
        store.record(host: "example.com:22", key: "ssh-ed25519 AAAA")
        store.save(to: KnownHosts.defaultPath, filesystem: filesystem)

        let reloaded = KnownHosts.load(from: KnownHosts.defaultPath, filesystem: filesystem)
        XCTAssertEqual(reloaded.entries.count, 1)
        XCTAssertEqual(reloaded.verdict(for: "example.com:22", key: "ssh-ed25519 AAAA"), .trusted)
    }

    func testFingerprintIsOpenSSHFormatted() {
        // The key blob of an ed25519 key is base64; the fingerprint is the
        // SHA-256 of the decoded blob, in the OpenSSH `SHA256:` form.
        let fingerprint = KnownHosts.fingerprint(of: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl")
        XCTAssertTrue(fingerprint.hasPrefix("SHA256:"))
        XCTAssertFalse(fingerprint.hasSuffix("="))
    }

    func testSshForgetHostCommand() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        var store = KnownHosts()
        store.record(host: "example.com:22", key: "ssh-ed25519 AAAA")
        store.save(to: KnownHosts.defaultPath, filesystem: filesystem)

        let session = ShellSession(title: "test", filesystem: filesystem)
        session.run("ssh-forget-host example.com:22")
        let reloaded = KnownHosts.load(from: KnownHosts.defaultPath, filesystem: filesystem)
        XCTAssertTrue(reloaded.entries.isEmpty)
    }
}
