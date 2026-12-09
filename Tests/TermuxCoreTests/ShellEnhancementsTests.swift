import XCTest
@testable import TermuxCore

final class ShellEnhancementsTests: XCTestCase {

    private func makeSession() -> ShellSession {
        ShellSession(filesystem: InMemoryFileSystem())
    }

    // MARK: - Tokenizer & Parser

    func testCommentsAreIgnoredOutsideQuotes() throws {
        let tokens = try ShellTokenizer.tokenize("echo ok # trailing comment")
        XCTAssertEqual(tokens, [.word("echo"), .word("ok")])

        let quoted = try ShellTokenizer.tokenize("echo '# literal'")
        XCTAssertEqual(quoted, [.word("echo"), .word("# literal")])
    }

    func testArithmeticExpansionSupportsPrecedenceAndVariables() throws {
        let tokens = try ShellTokenizer.tokenize(
            "echo $((2 + 3 * 4)) $(( (x + 5) % 4 ))",
            environment: ["x": "7"]
        )
        XCTAssertEqual(tokens, [.word("echo"), .word("14"), .word("0")])
    }

    func testStderrRedirectionTokensParse() throws {
        let script = try ShellParser.parse(
            line: "cmd 2> err.txt; cmd2 2>> err2.txt; cmd3 2>&1; cmd4 &> all.txt",
            environment: [:],
            home: "/home/user",
            lastExitCode: 0
        )
        XCTAssertEqual(script.stages.count, 4)
        XCTAssertEqual(script.stages[0].pipeline.commands[0].errorRedirect, "err.txt")
        XCTAssertFalse(script.stages[0].pipeline.commands[0].appendError)
        XCTAssertEqual(script.stages[1].pipeline.commands[0].errorRedirect, "err2.txt")
        XCTAssertTrue(script.stages[1].pipeline.commands[0].appendError)
        XCTAssertTrue(script.stages[2].pipeline.commands[0].mergeErrorToOutput)
        XCTAssertEqual(script.stages[3].pipeline.commands[0].outputRedirect, "all.txt")
        XCTAssertTrue(script.stages[3].pipeline.commands[0].mergeErrorToOutput)
    }

    // MARK: - Interpreter: substitutions, assignments, stderr redirects

    func testCommandAndBacktickSubstitutionInSession() {
        let session = makeSession()
        session.run("echo \"count=$(printf 'a\\nb\\nc\\n' | wc -l)\"")
        XCTAssertTrue(session.fullTranscript().contains("count=3"), session.fullTranscript())

        session.run("echo `echo inner-tick`")
        XCTAssertTrue(session.fullTranscript().contains("inner-tick"), session.fullTranscript())
    }

    func testInlineVariableAssignmentAndScopedOverride() {
        let session = makeSession()
        XCTAssertEqual(session.run("GREETING=bonjour"), 0)
        session.run("echo $GREETING")
        XCTAssertTrue(session.fullTranscript().contains("\nbonjour\n"), session.fullTranscript())

        session.run("GREETING=salut env")
        XCTAssertTrue(session.fullTranscript().contains("GREETING=salut"), session.fullTranscript())
        session.run("echo after:$GREETING")
        XCTAssertTrue(session.fullTranscript().contains("after:bonjour"), session.fullTranscript())
    }

    func testStderrRedirectionsInSession() throws {
        let session = makeSession()
        _ = session.run("no-such-cmd 2> err.log")
        let errText = String(decoding: try session.filesystem.read("err.log"), as: UTF8.self)
        XCTAssertTrue(errText.contains("command not found"), errText)

        _ = session.run("no-such-cmd-2 2>&1 | grep -c 'command not found'")
        XCTAssertTrue(session.fullTranscript().contains("\n1\n"), session.fullTranscript())
    }

    // MARK: - New commands

    func testShRunsInlineCommandAndScriptFile() throws {
        let session = makeSession()
        XCTAssertEqual(session.run("sh -c \"echo via-sh\""), 0)
        XCTAssertTrue(session.fullTranscript().contains("\nvia-sh\n"))

        try session.filesystem.write("hello.sh", data: Data("# comment\necho from-script\n".utf8))
        XCTAssertEqual(session.run("sh hello.sh"), 0)
        XCTAssertTrue(session.fullTranscript().contains("\nfrom-script\n"))
    }

    func testPosixTestAndBracket() throws {
        let session = makeSession()
        try session.filesystem.write("file.txt", data: Data("abc".utf8))
        try session.filesystem.createDirectory("dir")

        XCTAssertEqual(session.run("[ -f file.txt ]"), 0)
        XCTAssertEqual(session.run("[ -d dir ]"), 0)
        XCTAssertEqual(session.run("[ -s file.txt ]"), 0)
        XCTAssertEqual(session.run("[ ! -f missing.txt ]"), 0)
        XCTAssertEqual(session.run("test 10 -gt 2"), 0)
        XCTAssertEqual(session.run("test 2 -gt 10"), 1)
        XCTAssertEqual(session.run("[ -z \"\" ]"), 0)
        XCTAssertEqual(session.run("[ a = b ]"), 1)
        XCTAssertEqual(session.run("[ -f file.txt"), 2)
    }

    func testDiffComparesFiles() throws {
        let session = makeSession()
        try session.filesystem.write("a.txt", data: Data("one\ntwo\n".utf8))
        try session.filesystem.write("b.txt", data: Data("one\ntwo\n".utf8))
        try session.filesystem.write("c.txt", data: Data("one\nthree\n".utf8))

        XCTAssertEqual(session.run("diff a.txt b.txt"), 0)
        XCTAssertEqual(session.run("diff -u a.txt c.txt"), 1)
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("-two"), transcript)
        XCTAssertTrue(transcript.contains("+three"), transcript)
        XCTAssertEqual(session.run("diff a.txt missing.txt"), 2)
    }

    func testXargsExecutesPipedItems() throws {
        let session = makeSession()
        try session.filesystem.write("f1.txt", data: Data("a\nb\n".utf8))
        try session.filesystem.write("f2.txt", data: Data("c\n".utf8))
        XCTAssertEqual(session.run("printf 'f1.txt\\nf2.txt\\n' | xargs wc -l"), 0)
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("2 f1.txt"), transcript)
        XCTAssertTrue(transcript.contains("1 f2.txt"), transcript)
    }

    func testJsonCommandInspectsAndExtracts() throws {
        let session = makeSession()
        try session.filesystem.write("data.json", data: Data(#"{"name":"Toish","nested":{"count":5}}"#.utf8))

        XCTAssertEqual(session.run("json keys data.json"), 0)
        XCTAssertTrue(session.fullTranscript().contains("name\nnested"), session.fullTranscript())

        XCTAssertEqual(session.run("json get nested.count data.json"), 0)
        XCTAssertTrue(session.fullTranscript().contains("\n5\n"), session.fullTranscript())
    }

    func testSha256SumMatchesStandardVector() throws {
        let session = makeSession()
        try session.filesystem.write("abc.txt", data: Data("abc".utf8))
        XCTAssertEqual(session.run("sha256sum abc.txt"), 0)
        XCTAssertTrue(
            session.fullTranscript().contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            session.fullTranscript()
        )
    }

    func testCompatibilityAliasesResolve() {
        let session = makeSession()
        XCTAssertEqual(session.run("where ls"), 0)
        XCTAssertTrue(session.fullTranscript().contains("/integrated/ls"))
        XCTAssertEqual(session.run("printenv SHELL"), 0)
        XCTAssertTrue(session.fullTranscript().contains("/integrated/toish"))
    }

    // MARK: - Remote SSH integration in ShellSession

    func testSshCommandReportsMissingTransportHonestly() {
        let session = makeSession()
        XCTAssertEqual(session.run("ssh alice@example.com uname"), 1)
        XCTAssertTrue(session.fullTranscript().contains("no remote transport"))
    }

    func testSshCommandAndRemoteSessionUseTransport() throws {
        let transport = LoopbackTransport { request, _ in
            RemoteResult(stdout: "remote:\(request.user)@\(request.host):\(request.command)\n", stderr: "", exitCode: 0)
        }
        var profile = Profile(name: "srv", kind: .remote, backend: .remote)
        profile.connection = ConnectionSettings(host: "box.example.com", port: 2222, user: "deploy", identity: "keychain:k")

        let storeDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: storeDir) }
        let launcher = ProfileLauncher(store: SessionStore(directory: storeDir), remoteTransport: transport)
        let session = try launcher.makeSession(for: profile, among: [], filesystem: InMemoryFileSystem())

        XCTAssertEqual(session.run("uname -a"), 0)
        XCTAssertTrue(
            session.fullTranscript().contains("remote:deploy@box.example.com:uname -a"),
            session.fullTranscript()
        )

        let localSession = makeSession()
        localSession.remoteTransport = transport
        XCTAssertEqual(localSession.run("ssh -p 2022 bob@other.host id"), 0)
        XCTAssertTrue(
            localSession.fullTranscript().contains("remote:bob@other.host:id"),
            localSession.fullTranscript()
        )
    }
}
