import XCTest
@testable import TermuxCore

/// A caller that drives several lines must stop when the session exits.
///
/// Found by running the CLI by hand: `echo before; exit 0; echo after` printed
/// `after`. The status code cannot carry this because `exit 0` is success.
final class ExitPropagationTests: XCTestCase {

    func testExitFlagIsSetByExit() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertFalse(session.exitRequested)
        session.run("exit 0")
        XCTAssertTrue(session.exitRequested)
    }

    func testSuccessfulCommandDoesNotSetExitFlag() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertEqual(session.run("echo ok"), 0)
        XCTAssertFalse(session.exitRequested)
    }

    func testExitStopsTheRestOfTheLine() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.run("echo before; exit 0; echo after")
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("before"))
        XCTAssertFalse(transcript.contains("\nafter\n"), transcript)
    }

    func testSourcedScriptStopsAtExit() throws {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        try session.filesystem.write(
            "run.sh",
            data: Data("echo first\nexit 0\necho second\n".utf8)
        )
        session.run("source run.sh")
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("first"), transcript)
        XCTAssertFalse(transcript.contains("second"), transcript)
    }

    func testExitCodeIsPreserved() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertEqual(session.run("exit 3"), 3)
        XCTAssertTrue(session.exitRequested)
    }
}
