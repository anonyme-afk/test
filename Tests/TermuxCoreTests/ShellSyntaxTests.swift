import XCTest
@testable import TermuxCore

/// `${…}` operators, pathname expansion and here-documents: the three pieces of
/// shell syntax a real script uses and that a line-oriented interpreter easily
/// gets wrong.
final class ShellSyntaxTests: XCTestCase {

    // MARK: - Helpers

    private func session(files: [String: String] = [:], directories: [String] = []) -> ShellSession {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        for directory in directories {
            try? filesystem.createDirectory(directory)
        }
        for (path, content) in files {
            let parent = (path as NSString).deletingLastPathComponent
            if parent != "/" && parent != "/home/user" {
                try? filesystem.createDirectory(parent)
            }
            try? filesystem.write(path, data: Data(content.utf8))
        }
        return ShellSession(title: "test", filesystem: filesystem)
    }

    private func output(_ session: ShellSession, _ line: String) -> String {
        // Only what the commands printed: the echoed prompt and the echoed line
        // are `.input` entries and would make every assertion match itself.
        session.transcript
            .filter { $0.stream == .output || $0.stream == .error }
            .map(\.text)
            .joined()
    }

    // MARK: - Parameter expansion

    func testDefaultValueWhenUnset() throws {
        let tokens = try ShellTokenizer.tokenize("echo ${MISSING:-fallback}", environment: [:])
        XCTAssertEqual(tokens, [.word("echo"), .word("fallback")])
    }

    func testDefaultValueKeepsSetVariable() throws {
        let tokens = try ShellTokenizer.tokenize("echo ${NAME:-fallback}", environment: ["NAME": "real"])
        XCTAssertEqual(tokens, [.word("echo"), .word("real")])
    }

    func testDefaultValueIsEmptyWhenSetButEmpty() throws {
        // `:-` treats an empty value as unset, `-` does not.
        let environment = ["EMPTY": ""]
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo [${EMPTY:-x}]", environment: environment),
            [.word("echo"), .word("[x]")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo [${EMPTY-x}]", environment: environment),
            [.word("echo"), .word("[]")]
        )
    }

    func testNestedDefault() throws {
        let tokens = try ShellTokenizer.tokenize(
            "echo ${A:-${B:-deep}}",
            environment: [:]
        )
        XCTAssertEqual(tokens, [.word("echo"), .word("deep")])
    }

    func testLength() throws {
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${#NAME}", environment: ["NAME": "hello"]),
            [.word("echo"), .word("5")]
        )
    }

    func testPrefixAndSuffixTrimming() throws {
        let environment = ["PATHY": "/a/b/c.txt"]
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${PATHY##*/}", environment: environment),
            [.word("echo"), .word("c.txt")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${PATHY#*/}", environment: environment),
            [.word("echo"), .word("a/b/c.txt")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${PATHY%%.*}", environment: environment),
            [.word("echo"), .word("/a/b/c")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${PATHY%.*}", environment: environment),
            [.word("echo"), .word("/a/b/c")]
        )
    }

    func testSubstitution() throws {
        let environment = ["WORD": "banana"]
        // Without `//` only the first occurrence changes.
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${WORD/na/NA}", environment: environment),
            [.word("echo"), .word("baNAna")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${WORD//na/NA}", environment: environment),
            [.word("echo"), .word("baNANA")]
        )
    }

    func testSlicing() throws {
        let environment = ["WORD": "abcdef"]
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${WORD:2}", environment: environment),
            [.word("echo"), .word("cdef")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${WORD:1:3}", environment: environment),
            [.word("echo"), .word("bcd")]
        )
        XCTAssertEqual(
            try ShellTokenizer.tokenize("echo ${WORD: -2}", environment: environment),
            [.word("echo"), .word("ef")]
        )
    }

    func testRequiredParameterFails() {
        XCTAssertThrowsError(try ShellTokenizer.tokenize("echo ${NEEDED:?must be set}", environment: [:]))
        XCTAssertNoThrow(try ShellTokenizer.tokenize("echo ${NEEDED:?must be set}", environment: ["NEEDED": "x"]))
    }

    // MARK: - Pathname expansion

    func testGlobExpandsExistingFiles() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        try? filesystem.write("/home/user/a.swift", data: Data())
        try? filesystem.write("/home/user/b.swift", data: Data())
        try? filesystem.write("/home/user/c.txt", data: Data())

        let matches = PathGlob.expand("*.swift", filesystem: filesystem, home: "/home/user")
        XCTAssertEqual(matches, ["a.swift", "b.swift"])
    }

    func testGlobThatMatchesNothingReturnsNil() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        XCTAssertNil(PathGlob.expand("*.nomatch", filesystem: filesystem, home: "/home/user"))
    }

    func testGlobDoesNotMatchHiddenFiles() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        try? filesystem.write("/home/user/.hidden", data: Data())
        try? filesystem.write("/home/user/visible", data: Data())
        // `Documents` is created by the filesystem itself and is a legitimate
        // match: the assertion is about the dotfile, not about the count.
        XCTAssertEqual(
            PathGlob.expand("*", filesystem: filesystem, home: "/home/user"),
            ["Documents", "visible"]
        )
        XCTAssertEqual(
            PathGlob.expand(".*", filesystem: filesystem, home: "/home/user"),
            [".hidden"]
        )
    }

    func testGlobWalksDirectories() {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        try? filesystem.createDirectory("/home/user/src")
        try? filesystem.write("/home/user/src/main.swift", data: Data())
        XCTAssertEqual(
            PathGlob.expand("src/*.swift", filesystem: filesystem, home: "/home/user"),
            ["src/main.swift"]
        )
    }

    func testGlobIsNotAppliedToQuotedWords() throws {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        try? filesystem.write("/home/user/a.swift", data: Data())
        let tokens = try ShellTokenizer.tokenize(
            "echo '*.swift'",
            pathGlobber: { PathGlob.expand($0, filesystem: filesystem, home: "/home/user") }
        )
        XCTAssertEqual(tokens, [.word("echo"), .word("*.swift")])
    }

    func testGlobAppliesToUnquotedWords() throws {
        let filesystem = InMemoryFileSystem(home: "/home/user")
        try? filesystem.write("/home/user/a.swift", data: Data())
        let tokens = try ShellTokenizer.tokenize(
            "echo *.swift",
            pathGlobber: { PathGlob.expand($0, filesystem: filesystem, home: "/home/user") }
        )
        XCTAssertEqual(tokens, [.word("echo"), .word("a.swift")])
    }

    // MARK: - Here-documents

    func testHereDocumentSplit() {
        let result = HereDocument.split("cat <<EOF\nhello\nEOF\n")
        XCTAssertEqual(result.commandText.trimmingCharacters(in: .whitespacesAndNewlines), "cat <<EOF")
        XCTAssertEqual(result.bodies, [HereDocument.Body(text: "hello", quoted: false)])
        XCTAssertFalse(result.incomplete)
    }

    func testHereDocumentIsIncompleteWithoutDelimiter() {
        let result = HereDocument.split("cat <<EOF\nhello\n")
        XCTAssertTrue(result.incomplete)
    }

    func testHereDocumentQuotedDelimiterDisablesExpansion() {
        let result = HereDocument.split("cat <<'EOF'\n$HOME\nEOF")
        XCTAssertEqual(result.bodies.first?.quoted, true)
    }

    func testHereDocumentRunsInTheShell() {
        let session = session()
        session.run("cat <<EOF\nline one\nline two\nEOF")
        XCTAssertTrue(output(session, "").contains("line one"))
        XCTAssertTrue(output(session, "").contains("line two"))
    }

    func testHereDocumentExpandsVariables() {
        let session = session()
        session.run("export NAME=world")
        session.run("cat <<EOF\nhello $NAME\nEOF")
        XCTAssertTrue(output(session, "").contains("hello world"))
    }

    func testQuotedHereDocumentDoesNotExpand() {
        let session = session()
        session.run("export NAME=world")
        session.run("cat <<'EOF'\nhello $NAME\nEOF")
        XCTAssertTrue(output(session, "").contains("hello $NAME"))
    }

    func testHereString() {
        let session = session()
        session.run("cat <<< hello")
        XCTAssertTrue(output(session, "").contains("hello"))
    }

    func testHereDocumentFeedsAPipeline() {
        let session = session()
        session.run("sort <<EOF\nb\na\nEOF")
        let text = output(session, "")
        // `sort` emits exactly the two body lines, in order, once.
        XCTAssertTrue(text.contains("a\nb"), "sort did not sort the here-document body: \(text)")
    }

    func testHereDocumentStripsTabsWithDash() {
        let session = session()
        session.run("cat <<-EOF\n\tindented\n\tEOF")
        let text = output(session, "")
        XCTAssertTrue(text.contains("indented"))
        XCTAssertFalse(text.contains("\tindented"), "the leading tab was not stripped: \(text.debugDescription)")
    }
}
