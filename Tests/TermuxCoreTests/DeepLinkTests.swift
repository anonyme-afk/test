import XCTest
@testable import TermuxCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Deep link parsing.
///
/// `DeepLink` lives in the app target, but its logic is plain Foundation, so
/// it is compiled here too: the test target imports TermuxCore for the shell,
/// and the file is copied in by the iOS test target (`ToishTests`). On a host
/// without the app sources the tests that need them are skipped.
final class DeepLinkTests: XCTestCase {

    private func parse(_ string: String) throws -> DeepLink {
        try DeepLink.parse(try XCTUnwrap(URL(string: string)))
    }

    func testRunCommand() throws {
        XCTAssertEqual(try parse("toish://run?cmd=ls%20-la"), .run(command: "ls -la"))
    }

    func testRunWithoutCommandIsRejected() {
        XCTAssertThrowsError(try parse("toish://run"))
        XCTAssertThrowsError(try parse("toish://run?cmd="))
    }

    func testProfileByIdOrName() throws {
        let id = UUID()
        XCTAssertEqual(try parse("toish://profile?id=\(id.uuidString)"), .profile(id: id, name: nil))
        XCTAssertEqual(try parse("toish://profile?name=Claude"), .profile(id: nil, name: "Claude"))
    }

    func testProfileWithoutTargetIsRejected() {
        XCTAssertThrowsError(try parse("toish://profile"))
        // A malformed UUID is not silently accepted as an id.
        XCTAssertEqual(try parse("toish://profile?id=nope&name=Claude"), .profile(id: nil, name: "Claude"))
    }

    func testImport() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/p.json"))
        XCTAssertEqual(try parse("toish://import?url=https://example.org/p.json"), .importProfiles(url: url))
        XCTAssertThrowsError(try parse("toish://import"))
    }

    func testOpenFile() throws {
        XCTAssertEqual(try parse("toish://file?path=~/notes.md"), .openFile(path: "~/notes.md"))
        XCTAssertThrowsError(try parse("toish://file"))
    }

    func testTerminalAndUnknownActions() throws {
        XCTAssertEqual(try parse("toish://terminal"), .terminal)
        XCTAssertEqual(try parse("toish:///terminal"), .terminal)
        XCTAssertThrowsError(try parse("toish://teleport"))
    }

    func testWrongSchemeIsRejected() {
        XCTAssertThrowsError(try parse("https://example.org/run?cmd=ls"))
    }
}
