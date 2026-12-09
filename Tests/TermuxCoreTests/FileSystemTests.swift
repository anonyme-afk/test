import XCTest
@testable import TermuxCore

final class FileSystemTests: XCTestCase {

    func testWriteReadRoundTrip() throws {
        let fs = InMemoryFileSystem()
        try fs.write("a.txt", data: Data("hello".utf8))
        XCTAssertEqual(String(decoding: try fs.read("a.txt"), as: UTF8.self), "hello")
    }

    func testAppendExtends() throws {
        let fs = InMemoryFileSystem()
        try fs.write("a.txt", data: Data("one".utf8))
        try fs.append("a.txt", data: Data("two".utf8))
        XCTAssertEqual(String(decoding: try fs.read("a.txt"), as: UTF8.self), "onetwo")
    }

    func testCreateDirectoryRecursively() throws {
        let fs = InMemoryFileSystem()
        try fs.createDirectory("a/b/c")
        XCTAssertTrue(fs.isDirectory("a/b/c"))
        XCTAssertTrue(fs.exists("a"))
    }

    func testListIsSortedAndShallow() throws {
        let fs = InMemoryFileSystem()
        try fs.write("b.txt", data: Data())
        try fs.write("a.txt", data: Data())
        try fs.createDirectory("sub")
        let names = try fs.list(".").map(\.name)
        // `Documents` ships with the home directory, so it is part of the
        // listing; the point of the test is the order and the lack of descent
        // into `sub`.
        XCTAssertEqual(names, ["Documents", "a.txt", "b.txt", "sub"])
    }

    func testRemoveDirectoryRequiresRecursiveWhenNotEmpty() throws {
        let fs = InMemoryFileSystem()
        try fs.createDirectory("d")
        try fs.write("d/x", data: Data())
        XCTAssertThrowsError(try fs.remove("d", recursive: false))
        XCTAssertNoThrow(try fs.remove("d", recursive: true))
        XCTAssertFalse(fs.exists("d"))
    }

    func testRemoveHomeIsRefused() {
        let fs = InMemoryFileSystem()
        XCTAssertThrowsError(try fs.remove("~", recursive: true))
    }

    func testChangeDirectoryIntoFileFails() throws {
        let fs = InMemoryFileSystem()
        try fs.write("f", data: Data())
        XCTAssertThrowsError(try fs.changeDirectory(to: "f"))
    }

    func testCopyAndMove() throws {
        let fs = InMemoryFileSystem()
        try fs.write("src", data: Data("x".utf8))
        try fs.copyFile("src", to: "dst")
        XCTAssertEqual(String(decoding: try fs.read("dst"), as: UTF8.self), "x")
        try fs.move("dst", to: "moved")
        XCTAssertFalse(fs.exists("dst"))
        XCTAssertTrue(fs.exists("moved"))
    }

    func testLocalFileSystemStaysInsideRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = LocalFileSystem(root: root.path)
        try fs.write("inside.txt", data: Data("ok".utf8))
        XCTAssertEqual(String(decoding: try fs.read("inside.txt"), as: UTF8.self), "ok")
        XCTAssertThrowsError(try fs.read("../../../etc/passwd"))
    }

    func testLocalFileSystemRefusesEscapeViaDotDot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = LocalFileSystem(root: root.path)
        XCTAssertThrowsError(try fs.changeDirectory(to: "../../.."))
    }
}
