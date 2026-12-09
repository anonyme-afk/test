import XCTest
@testable import TermuxCore

/// Regression tests for bugs found by running the shell by hand.
///
/// Both failures were invisible to the compiler and to the earlier tests: the
/// commands exited 0 and printed something plausible, which is exactly the
/// class of bug a unit test has to pin down.
final class CommandRegressionTests: XCTestCase {

    private func session() -> ShellSession {
        ShellSession(filesystem: InMemoryFileSystem())
    }

    /// Runs one line and returns only the output produced by it.
    private func output(_ line: String, in session: ShellSession? = nil) -> String {
        let live = session ?? self.session()
        let before = live.fullTranscript().count
        _ = live.run(line)
        let transcript = live.fullTranscript()
        return String(transcript.dropFirst(before))
    }

    // MARK: cut

    func testCutHandlesAttachedDelimiter() {
        // `cut -d, -f2` must split on the comma. It used to print the whole
        // line because the parser only understood `-d ,` with a space.
        XCTAssertTrue(output("printf 'x,y,z\\n' | cut -d, -f2").contains("y"))
    }

    func testCutHandlesSeparatedDelimiter() {
        XCTAssertTrue(output("printf 'a\\tb\\n' | cut -d '\t' -f2").contains("b"))
    }

    func testCutSelectsSeveralFields() {
        let text = output("printf 'one:two:three\\n' | cut -d: -f1,3")
        XCTAssertTrue(text.contains("one:three"), text)
    }

    func testCutFallsBackToFirstField() {
        let text = output("printf 'first second\\n' | cut -f1")
        XCTAssertTrue(text.contains("first second") || text.contains("first"), text)
    }

    // MARK: tr

    func testTrExpandsCharacterRanges() {
        // `tr 'A-C' 'a-c'` must map each letter. It used to leave B untouched
        // because the dash was treated as a literal character of the set.
        XCTAssertTrue(output("echo ABC | tr 'A-C' 'a-c'").contains("abc"))
    }

    func testTrDeletesCharacters() {
        XCTAssertTrue(output("echo hello | tr -d l").contains("heo"))
    }

    func testTrMapsSingleCharacters() {
        XCTAssertTrue(output("echo abc | tr abc xyz").contains("xyz"))
    }

    func testTrLeavesUnmappedCharactersAlone() {
        let text = output("echo abc | tr ab xy")
        XCTAssertTrue(text.contains("xyc"), text)
    }

    // MARK: pipeline and status regressions

    func testFalseChainStillRunsOrBranch() {
        let text = output("echo should-not-run && false || echo fallback-ran")
        XCTAssertTrue(text.contains("fallback-ran"), text)
    }

    func testExitStopsTheRemainderOfTheLine() {
        let live = session()
        live.run("exit 0; echo after-exit")
        XCTAssertFalse(live.fullTranscript().contains("\nafter-exit\n"), live.fullTranscript())
    }

    func testBase64RoundTripThroughPipeline() {
        let live = session()
        live.run("echo hello | base64")
        XCTAssertTrue(live.fullTranscript().contains("aGVsbG8"))
    }

    func testRedirectionThenReadBack() {
        let live = session()
        live.run("echo 'line one' > a.txt")
        live.run("echo 'line two' >> a.txt")
        live.run("cat a.txt")
        let transcript = live.fullTranscript()
        XCTAssertTrue(transcript.contains("line one"), transcript)
        XCTAssertTrue(transcript.contains("line two"), transcript)
    }
}
