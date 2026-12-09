import XCTest
@testable import TermuxCore

final class PathResolverTests: XCTestCase {

    let home = "/home/user"

    func testAbsoluteExpandsTilde() {
        XCTAssertEqual(PathResolver.absolute("~", cwd: "/tmp", home: home), "/home/user")
        XCTAssertEqual(PathResolver.absolute("~/docs", cwd: "/tmp", home: home), "/home/user/docs")
    }

    func testAbsoluteResolvesRelativeToCwd() {
        XCTAssertEqual(PathResolver.absolute("a/b", cwd: "/home/user", home: home), "/home/user/a/b")
        XCTAssertEqual(PathResolver.absolute("../x", cwd: "/home/user/a", home: home), "/home/user/x")
    }

    func testNormalizeCollapsesDotsAndSlashes() {
        XCTAssertEqual(PathResolver.normalize("/a//b/./c/../d"), "/a/b/d")
        XCTAssertEqual(PathResolver.normalize("/.."), "/")
        XCTAssertEqual(PathResolver.normalize("/"), "/")
    }

    func testNormalizeCannotEscapeRoot() {
        XCTAssertEqual(PathResolver.normalize("/../../etc"), "/etc")
        XCTAssertEqual(PathResolver.absolute("../../..", cwd: "/a", home: home), "/")
    }

    func testParentAndLastComponent() {
        XCTAssertEqual(PathResolver.parent(of: "/a/b/c"), "/a/b")
        XCTAssertEqual(PathResolver.parent(of: "/"), "/")
        XCTAssertEqual(PathResolver.lastComponent(of: "/a/b/c"), "c")
        XCTAssertEqual(PathResolver.lastComponent(of: "/"), "/")
    }

    func testIsInside() {
        XCTAssertTrue(PathResolver.isInside("/sandbox/a", root: "/sandbox"))
        XCTAssertTrue(PathResolver.isInside("/sandbox", root: "/sandbox"))
        XCTAssertFalse(PathResolver.isInside("/sandbox-evil/a", root: "/sandbox"))
        XCTAssertFalse(PathResolver.isInside("/etc/passwd", root: "/sandbox"))
    }

    func testRelativePath() {
        XCTAssertEqual(PathResolver.relativePath(from: "/a/b", to: "/a/b/c"), "c")
        XCTAssertEqual(PathResolver.relativePath(from: "/a/b/c", to: "/a/b"), "..")
        XCTAssertEqual(PathResolver.relativePath(from: "/a", to: "/a"), ".")
    }
}
