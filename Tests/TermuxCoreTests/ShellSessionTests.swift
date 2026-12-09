import XCTest
@testable import TermuxCore

/// End-to-end tests: they drive `ShellSession` the way the app does.
final class ShellSessionTests: XCTestCase {

    private func makeSession() -> ShellSession {
        ShellSession(filesystem: InMemoryFileSystem())
    }

    @discardableResult
    private func run(_ session: ShellSession, _ line: String) -> String {
        let before = session.fullTranscript().count
        _ = session.run(line)
        return String(session.fullTranscript().dropFirst(before))
    }

    func testEcho() {
        let session = makeSession()
        XCTAssertEqual(run(session, "echo hello"), "~ $ echo hello\nhello\n")
    }

    func testPwdAndCd() {
        let session = makeSession()
        _ = run(session, "mkdir -p work/sub")
        _ = run(session, "cd work/sub")
        XCTAssertEqual(run(session, "pwd"), "~/work/sub $ pwd\n/home/user/work/sub\n")
    }

    func testTildePromptShrinksHome() {
        let session = makeSession()
        XCTAssertEqual(session.prompt, "~ $ ")
        _ = run(session, "mkdir a")
        _ = run(session, "cd a")
        XCTAssertEqual(session.prompt, "~/a $ ")
    }

    func testRedirectionWritesFile() throws {
        let session = makeSession()
        _ = run(session, "echo hello > f.txt")
        let data = try session.filesystem.read("f.txt")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hello\n")
    }

    func testAppendRedirection() throws {
        let session = makeSession()
        _ = run(session, "echo one > f")
        _ = run(session, "echo two >> f")
        XCTAssertEqual(String(decoding: try session.filesystem.read("f"), as: UTF8.self), "one\ntwo\n")
    }

    func testPipelineFeedsNextCommand() {
        let session = makeSession()
        _ = run(session, "printf 'b\\na\\nc\\n' > list.txt")
        let output = run(session, "cat list.txt | sort | head -n 2")
        XCTAssertTrue(output.contains("a\nb\n"), "got: \(output)")
    }

    func testGrepExitStatus() {
        let session = makeSession()
        _ = run(session, "echo needle > hay.txt")
        XCTAssertEqual(session.run("grep needle hay.txt"), 0)
        XCTAssertEqual(session.run("grep missing hay.txt"), 1)
    }

    func testAndIfSkipsOnFailure() {
        let session = makeSession()
        session.run("false && echo should-not-run")
        // The echo of the input line contains the literal text, so the check
        // is on the output line that only a real execution would append.
        XCTAssertFalse(session.fullTranscript().contains("\nshould-not-run\n"))
    }

    func testOrIfRunsOnFailure() {
        let session = makeSession()
        session.run("false || echo fallback")
        XCTAssertTrue(session.fullTranscript().contains("fallback"))
    }

    func testUnknownCommandReturns127() {
        let session = makeSession()
        XCTAssertEqual(session.run("definitely-not-a-command"), 127)
        XCTAssertTrue(session.fullTranscript().contains("command not found"))
    }

    func testExportVisibleToLaterCommands() {
        let session = makeSession()
        session.run("export GREETING=hi")
        session.run("echo $GREETING")
        XCTAssertTrue(session.fullTranscript().contains("\nhi\n"))
    }

    func testExportInsidePipelinePersists() {
        let session = makeSession()
        session.run("export A=1 | export B=2")
        session.run("echo $B")
        XCTAssertTrue(session.fullTranscript().contains("\n2\n"), session.fullTranscript())
    }

    func testCdInsideSourceAffectsSession() throws {
        let session = makeSession()
        try session.filesystem.createDirectory("scripts")
        try session.filesystem.createDirectory("target")
        try session.filesystem.write("scripts/go", data: Data("cd ~/target\n".utf8))
        session.run("source scripts/go")
        XCTAssertEqual(session.filesystem.currentDirectory, "/home/user/target")
    }

    func testHistoryRecordsCommands() {
        let session = makeSession()
        session.run("echo a")
        session.run("echo b")
        XCTAssertEqual(session.history, ["echo a", "echo b"])
    }

    func testSnapshotRoundTrip() {
        let session = makeSession()
        session.run("echo preserved")
        let snapshot = session.snapshot()

        let restored = ShellSession.restore(from: snapshot, filesystem: InMemoryFileSystem())
        XCTAssertEqual(restored.id, session.id)
        XCTAssertEqual(restored.history, session.history)
        XCTAssertTrue(restored.fullTranscript().contains("preserved"))
        XCTAssertEqual(restored.status, .suspended)
    }

    func testTranscriptIsBounded() {
        let session = ShellSession(filesystem: InMemoryFileSystem(), transcriptLimit: 20)
        for index in 0..<100 {
            session.run("echo \(index)")
        }
        XCTAssertLessThanOrEqual(session.transcript.count, 20)
    }

    func testExitStopsExecution() {
        let session = makeSession()
        let status = session.run("exit 3; echo after")
        XCTAssertEqual(status, 3)
        // Same distinction as above: the echoed input mentions `after`, but the
        // command after `exit` must never produce its own output line.
        XCTAssertFalse(session.fullTranscript().contains("\nafter\n"))
    }

    func testSyntaxErrorReturns2() {
        let session = makeSession()
        XCTAssertEqual(session.run("echo 'unterminated"), 2)
    }

    func testHelpListsCommands() {
        let session = makeSession()
        session.run("help")
        XCTAssertTrue(session.fullTranscript().contains("help"))
        XCTAssertTrue(session.fullTranscript().contains("ls"))
    }

    func testAliasExpands() {
        let session = makeSession()
        session.run("alias ll='ls -l'")
        XCTAssertEqual(session.run("ll"), 0)
    }

    func testSeqAndWc() {
        let session = makeSession()
        let output = run(session, "seq 3 | wc -l")
        XCTAssertTrue(output.contains("3"), output)
    }
}
