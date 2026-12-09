import XCTest
@testable import TermuxCore

/// `unalias` and `source` semantics.
///
/// Found by reading `ShellControl.swift` after the QA pass: `unalias` was a
/// stub that returned 0 without touching the registry, and `source` stopped the
/// file at the first failing command, which is not what a POSIX shell does.
final class ShellControlTests: XCTestCase {

    // MARK: - unalias

    func testUnaliasRemovesTheAlias() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.run("alias ll='ls -l'")
        XCTAssertEqual(session.run("ll"), 0, "alias should work before removal")

        XCTAssertEqual(session.run("unalias ll"), 0)

        // Once removed, `ll` is no longer a command.
        XCTAssertEqual(session.run("ll"), 127)
        XCTAssertFalse(session.fullTranscript().contains("unalias: ll"))
    }

    func testUnaliasReportsAMissingName() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertEqual(session.run("unalias nope"), 1)
        XCTAssertTrue(
            session.fullTranscript().contains("unalias: nope: not found"),
            session.fullTranscript()
        )
    }

    func testUnaliasAllClearsEveryAlias() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.run("alias a='echo A'")
        session.run("alias b='echo B'")
        XCTAssertEqual(session.run("unalias -a"), 0)
        XCTAssertEqual(session.run("a"), 127)
        XCTAssertEqual(session.run("b"), 127)
    }

    func testUnaliasWithoutArgumentsPrintsUsage() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertNotEqual(session.run("unalias"), 0)
        XCTAssertTrue(session.fullTranscript().contains("usage"), session.fullTranscript())
    }

    func testUnaliasKeepsOtherAliases() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.run("alias keeps='echo kept'")
        session.run("alias drops='echo gone'")
        session.run("unalias drops")
        XCTAssertEqual(session.run("keeps"), 0)
        XCTAssertTrue(session.fullTranscript().contains("kept"))
    }

    // MARK: - source

    func testSourcedFileContinuesAfterAFailingCommand() throws {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        try session.filesystem.write(
            "fail.sh",
            data: Data("echo first\nmissing-command-xyz\necho third\n".utf8)
        )

        session.run("source fail.sh")
        let transcript = session.fullTranscript()

        XCTAssertTrue(transcript.contains("first"), transcript)
        XCTAssertTrue(
            transcript.contains("third"),
            "source must keep going after a failing command; transcript was:\n\(transcript)"
        )
    }

    func testSourcedFileReturnsTheLastStatus() throws {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        try session.filesystem.write(
            "status.sh",
            data: Data("echo first\nmissing-command-xyz\n".utf8)
        )
        XCTAssertEqual(session.run("source status.sh"), 127)
    }

    func testSourcedFileStillStopsAtExit() throws {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        try session.filesystem.write(
            "quit.sh",
            data: Data("echo first\nexit 0\necho never\n".utf8)
        )
        session.run("source quit.sh")
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("first"), transcript)
        XCTAssertFalse(transcript.contains("never"), transcript)
    }

    func testSourcedFileChangesTheCallerDirectory() throws {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        try session.filesystem.createDirectory("work")
        try session.filesystem.write("jump.sh", data: Data("cd work\n".utf8))

        session.run("source jump.sh")
        XCTAssertTrue(
            session.filesystem.currentDirectory.hasSuffix("/work"),
            session.filesystem.currentDirectory
        )
    }

    func testSourceMissingFileFails() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertEqual(session.run("source nowhere.sh"), 1)
    }
}
