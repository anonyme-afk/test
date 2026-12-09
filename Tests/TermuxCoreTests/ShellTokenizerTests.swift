import XCTest
@testable import TermuxCore

final class ShellTokenizerTests: XCTestCase {

    private func words(_ line: String, environment: [String: String] = [:], home: String = "/home/user") throws -> [String] {
        let tokens = try ShellTokenizer.tokenize(line, environment: environment, home: home)
        return tokens.compactMap {
            if case .word(let text) = $0 { return text }
            return nil
        }
    }

    func testSplitsOnWhitespace() throws {
        XCTAssertEqual(try words("ls -l /tmp"), ["ls", "-l", "/tmp"])
    }

    func testSingleQuotesAreLiteral() throws {
        XCTAssertEqual(try words("echo 'a b'"), ["echo", "a b"])
        XCTAssertEqual(try words("echo 'no $HOME here'"), ["echo", "no $HOME here"])
    }

    func testDoubleQuotesExpandVariables() throws {
        let words = try words("echo \"hi $NAME\"", environment: ["NAME": "world"])
        XCTAssertEqual(words, ["echo", "hi world"])
    }

    func testBracedVariable() throws {
        let words = try words("echo ${NAME}tail", environment: ["NAME": "x"])
        XCTAssertEqual(words, ["echo", "xtail"])
    }

    func testExitStatusExpansion() throws {
        let tokens = try ShellTokenizer.tokenize("echo $?", lastExitCode: 42)
        XCTAssertEqual(tokens, [.word("echo"), .word("42")])
    }

    func testUndefinedVariableIsEmpty() throws {
        XCTAssertEqual(try words("echo [$NOPE]"), ["echo", "[]"])
    }

    func testTildeExpansion() throws {
        XCTAssertEqual(try words("cd ~/work"), ["cd", "/home/user/work"])
        XCTAssertEqual(try words("cd ~"), ["cd", "/home/user"])
    }

    func testOperators() throws {
        let tokens = try ShellTokenizer.tokenize("a && b || c ; d | e & f")
        XCTAssertEqual(tokens, [
            .word("a"), .andIf,
            .word("b"), .orIf,
            .word("c"), .semicolon,
            .word("d"), .pipe,
            .word("e"), .background,
            .word("f"),
        ])
    }

    func testRedirections() throws {
        let tokens = try ShellTokenizer.tokenize("echo hi > out >> more < in")
        XCTAssertEqual(tokens, [
            .word("echo"), .word("hi"), .redirectOutput, .word("out"),
            .redirectAppend, .word("more"), .redirectInput, .word("in"),
        ])
    }

    func testEscapedSpace() throws {
        XCTAssertEqual(try words("echo a\\ b"), ["echo", "a b"])
    }

    func testUnterminatedQuoteThrows() {
        XCTAssertThrowsError(try ShellTokenizer.tokenize("echo 'abc"))
        XCTAssertThrowsError(try ShellTokenizer.tokenize("echo \"abc"))
    }
}
