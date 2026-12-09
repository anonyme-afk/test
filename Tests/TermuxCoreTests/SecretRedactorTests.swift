import XCTest
@testable import TermuxCore

final class SecretRedactorTests: XCTestCase {

    private let secret = "TESTFIXTURE0123456789abcdefghij"

    func testRedactsEveryOccurrence() {
        let redactor = SecretRedactor(secrets: [secret])
        let text = "key=\(secret) and again \(secret)\n"
        let output = redactor.redact(text)
        XCTAssertFalse(output.contains(secret))
        XCTAssertEqual(output.components(separatedBy: SecretRedactor.placeholder).count - 1, 2)
    }

    func testLeavesOrdinaryTextAlone() {
        let redactor = SecretRedactor(secrets: [secret])
        XCTAssertEqual(redactor.redact("ls -la\n"), "ls -la\n")
    }

    func testIgnoresShortValues() {
        let redactor = SecretRedactor(secrets: ["abc"])
        XCTAssertTrue(redactor.isEmpty)
        XCTAssertEqual(redactor.redact("abc abc"), "abc abc")
    }

    func testLongestSecretWins() {
        let short = "abcdefgh"
        let long = "abcdefghijklmnop"
        let redactor = SecretRedactor(secrets: [short, long])
        XCTAssertEqual(redactor.redact(long), SecretRedactor.placeholder)
    }

    func testSessionRedactsBeforeStoring() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.redactor = SecretRedactor(secrets: [secret])
        session.run("echo \(secret)")
        XCTAssertFalse(session.fullTranscript().contains(secret))
        XCTAssertTrue(session.fullTranscript().contains(SecretRedactor.placeholder))
    }

    func testSecretsCollectedFromEnvironment() {
        let env = ["API_KEY": secret, "SMALL": "x", "REF": "keychain:abc"]
        let found = SecretRedactor.secrets(in: env, keys: ["API_KEY", "SMALL", "REF"])
        XCTAssertEqual(found, [secret])
    }
}
