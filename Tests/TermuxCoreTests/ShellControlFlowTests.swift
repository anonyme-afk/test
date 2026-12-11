import XCTest
@testable import TermuxCore

/// Control-flow constructs: `if`, `for`, `while`/`until`, `case`, functions,
/// `break`/`continue`/`return`, and the per-command expansion a real shell does.
final class ShellControlFlowTests: XCTestCase {

    private func makeSession() -> ShellSession {
        ShellSession(filesystem: InMemoryFileSystem())
    }

    /// Runs a line and returns only what it printed, without the echoed prompt.
    private func output(_ session: ShellSession, _ line: String) -> String {
        let before = session.fullTranscript().count
        _ = session.run(line)
        let text = String(session.fullTranscript().dropFirst(before))
        return text
            .split(separator: "\n")
            .dropFirst() // the echoed input line
            .joined(separator: "\n")
    }

    // MARK: - if

    func testIfRunsOnlyTheMatchingBranch() {
        let session = makeSession()
        XCTAssertEqual(output(session, "if true; then echo yes; fi"), "yes")
        XCTAssertEqual(output(session, "if false; then echo yes; else echo no; fi"), "no")
        XCTAssertEqual(output(session, "if false; then echo a; elif true; then echo b; fi"), "b")
    }

    func testIfUsesTheExitStatusOfItsCondition() {
        let session = makeSession()
        XCTAssertEqual(output(session, "if [ 1 = 2 ]; then echo eq; else echo ne; fi"), "ne")
        XCTAssertEqual(output(session, "if echo cond; then echo after; fi"), "cond\nafter")
    }

    // MARK: - loops

    func testForLoopVisitsEveryWord() {
        let session = makeSession()
        XCTAssertEqual(output(session, "for i in a b c; do echo item-$i; done"), "item-a\nitem-b\nitem-c")
    }

    func testForLoopSeesVariablesChangedByTheBody() {
        let session = makeSession()
        // The body must expand again on each iteration, not once when parsed.
        XCTAssertEqual(output(session, "n=0; for i in x y; do n=$((n+1)); echo $n; done"), "1\n2")
    }

    func testWhileAndUntilLoops() {
        let session = makeSession()
        XCTAssertEqual(output(session, "n=1; while [ $n -le 2 ]; do echo w$n; n=$((n+1)); done"), "w1\nw2")
        XCTAssertEqual(output(session, "n=0; until [ $n -ge 2 ]; do echo u$n; n=$((n+1)); done"), "u0\nu1")
    }

    func testBreakAndContinue() {
        let session = makeSession()
        let line = "for i in 1 2 3 4 5; do if [ $i = 2 ]; then continue; fi; if [ $i = 4 ]; then break; fi; echo v$i; done"
        XCTAssertEqual(output(session, line), "v1\nv3")
    }

    func testNestedLoopsWithBreakLevels() {
        let session = makeSession()
        let line = "for a in 1 2; do for b in x y; do if [ $b = y ]; then break 2; fi; echo $a$b; done; done"
        XCTAssertEqual(output(session, line), "1x")
    }

    // MARK: - case

    func testCaseMatching() {
        let session = makeSession()
        let line = "case hello in h*) echo starts;; *) echo other;; esac"
        XCTAssertEqual(output(session, line), "starts")
        XCTAssertEqual(output(session, "case abc in x|abc) echo alt;; esac"), "alt")
        XCTAssertEqual(output(session, "case z in ?) echo one;; esac"), "one")
        XCTAssertEqual(output(session, "case z in a) echo a;; esac"), "")
    }

    // MARK: - functions

    func testFunctionDefinitionAndCall() {
        let session = makeSession()
        XCTAssertEqual(output(session, "greet() { echo bonjour $1; }; greet monde"), "bonjour monde")
        XCTAssertEqual(output(session, "add() { echo $(($1 + $2)); }; add 2 3"), "5")
    }

    func testFunctionReturnStopsTheBody() {
        let session = makeSession()
        let line = "f() { echo one; return 3; echo two; }; f; echo status:$?"
        XCTAssertEqual(output(session, line), "one\nstatus:3")
    }

    func testFunctionArgumentsDoNotLeak() {
        let session = makeSession()
        let line = "f() { echo arg:$1; }; f inner; echo still:$1"
        XCTAssertEqual(output(session, line), "arg:inner\nstill:")
    }

    func testLocalVariableIsRestoredOnReturn() {
        let session = makeSession()
        let line = "x=outer; f() { local x=inner; echo in:$x; }; f; echo out:$x"
        XCTAssertEqual(output(session, line), "in:inner\nout:outer")
    }

    func testFunctionKeywordSyntax() {
        let session = makeSession()
        XCTAssertEqual(output(session, "function hi { echo hi!; }; hi"), "hi!")
    }

    // MARK: - per-command expansion

    func testEachCommandSeesThePreviousOne() {
        let session = makeSession()
        XCTAssertEqual(output(session, "y=1; echo $y"), "1")
        XCTAssertEqual(output(session, "false; echo status:$?"), "status:1")
    }

    func testAndOrShortCircuit() {
        let session = makeSession()
        XCTAssertEqual(output(session, "true && echo yes || echo no"), "yes")
        XCTAssertEqual(output(session, "false && echo yes || echo no"), "no")
    }

    func testRedirectionStillWorksThroughTheStructuralPath() throws {
        let session = makeSession()
        _ = session.run("echo hello > f.txt")
        XCTAssertEqual(String(decoding: try session.filesystem.read("f.txt"), as: UTF8.self), "hello\n")
        _ = session.run("echo again >> f.txt")
        XCTAssertEqual(String(decoding: try session.filesystem.read("f.txt"), as: UTF8.self), "hello\nagain\n")
    }

    // MARK: - continuation across lines

    func testOpenConstructWaitsForTheClosingKeyword() {
        let session = makeSession()
        XCTAssertEqual(session.run("if true; then"), 0)
        XCTAssertTrue(session.isAwaitingMoreInput)
        XCTAssertEqual(session.run("echo inside"), 0)
        XCTAssertTrue(session.isAwaitingMoreInput)
        XCTAssertEqual(session.run("fi"), 0)
        XCTAssertFalse(session.isAwaitingMoreInput)
        XCTAssertTrue(session.fullTranscript().contains("inside"))
    }

    func testUnterminatedQuoteIsAnErrorNotAContinuation() {
        let session = makeSession()
        XCTAssertEqual(session.run("echo 'unterminated"), 2)
        XCTAssertFalse(session.isAwaitingMoreInput)
    }

    // MARK: - structural parsing

    func testStructureIsNilForAPlainCommand() throws {
        XCTAssertNil(try ShellControlFlowParser.structure("ls -l | wc -l"))
    }

    func testStructureKeepsQuotingIntact() throws {
        let nodes = try XCTUnwrap(try ShellControlFlowParser.structure("for i in 'a b' c; do echo \"$i\"; done"))
        guard case .forLoop(let variable, let words, _) = nodes[0] else {
            return XCTFail("expected a for loop, got \(nodes)")
        }
        XCTAssertEqual(variable, "i")
        XCTAssertEqual(words, "'a b' c")
    }

    func testIncompleteConstructThrowsIncomplete() {
        let tokens = try! ShellStructure.tokenize("if true; then echo x")
        XCTAssertThrowsError(try ShellControlFlowParser.parse(tokens)) { error in
            XCTAssertEqual(error as? ShellStructureError, .incomplete)
        }
    }

    func testStructuralTokenizerKeepsRedirectionsInsideWords() throws {
        let tokens = try ShellStructure.tokenize("cmd 2>&1 > out &")
        XCTAssertEqual(tokens, [
            .word("cmd"), .word("2>&1"), .word(">"), .word("out"), .background,
        ])
    }

    // MARK: - compound commands in pipelines

    func testLoopOutputFeedsTheFollowingCommand() {
        let session = makeSession()
        // The loop and the filter used to be two unrelated commands, so the
        // pipe printed everything, and `sort` ran with no input at all.
        XCTAssertEqual(output(session, "for f in a b c; do echo $f; done | grep b"), "b")
        XCTAssertEqual(output(session, "if true; then echo x; echo y; fi | wc -l"), "2")
        XCTAssertEqual(output(session, "for i in 3 1 2; do echo $i; done | sort | head -n 1"), "1")
    }

    func testACompoundCommandWithoutPipeStillRunsAlone() {
        let session = makeSession()
        XCTAssertEqual(output(session, "for x in 1 2; do echo $x; done; echo after"), "1\n2\nafter")
    }

    // MARK: - glob

    func testGlobMatching() {
        XCTAssertTrue(Glob.matches("hello.txt", pattern: "*.txt"))
        XCTAssertTrue(Glob.matches("abc", pattern: "a?c"))
        XCTAssertTrue(Glob.matches("b", pattern: "[a-c]"))
        XCTAssertFalse(Glob.matches("d", pattern: "[a-c]"))
        XCTAssertTrue(Glob.matches("d", pattern: "[!a-c]"))
        XCTAssertTrue(Glob.matches("anything", pattern: "*"))
        XCTAssertFalse(Glob.matches("abc", pattern: "ab"))
    }
}
