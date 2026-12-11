import XCTest
@testable import TermuxCore

/// The queue of typed-but-not-yet-run commands that survives a suspension.
final class CommandQueueTests: XCTestCase {

    func testPushIgnoresBlankLinesAndKeepsOrder() {
        var queue = CommandQueue()
        queue.push("first")
        queue.push("   ")
        queue.push("  second  ")
        XCTAssertEqual(queue.lines, ["first", "second"])
    }

    func testPopTakesTheOldestLineFirst() {
        var queue = CommandQueue(lines: ["a", "b"])
        XCTAssertEqual(queue.pop(), "a")
        XCTAssertEqual(queue.pop(), "b")
        XCTAssertNil(queue.pop())
        XCTAssertTrue(queue.isEmpty)
    }

    func testClearDropsEverythingAndDropFirstKeepsTheRest() {
        var queue = CommandQueue(lines: ["running", "next", "later"])
        queue.dropFirst()
        XCTAssertEqual(queue.lines, ["next", "later"])
        queue.clear()
        XCTAssertTrue(queue.isEmpty)
    }

    func testStoreRoundTripsAQueue() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-queue-\(UUID().uuidString)").path
        let store = CommandQueueStore(directory: directory)
        let id = UUID()
        var queue = CommandQueue()
        queue.push("ls -l")
        queue.push("echo done")
        store.save(queue, for: id)

        let loaded = try XCTUnwrap(store.load(for: id))
        XCTAssertEqual(loaded.lines, ["ls -l", "echo done"])

        store.delete(for: id)
        XCTAssertNil(store.load(for: id))
        try? FileManager.default.removeItem(atPath: directory)
    }

    func testStoreReturnsNilForAnUnknownSession() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-queue-\(UUID().uuidString)").path
        let store = CommandQueueStore(directory: directory)
        XCTAssertNil(store.load(for: UUID()))
    }

    func testCorruptFileIsIgnoredRatherThanCrashing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("toish-queue-\(UUID().uuidString)").path
        let store = CommandQueueStore(directory: directory)
        let id = UUID()
        // A half-written file is exactly what a kill mid-save could leave if
        // the write were not atomic; loading must survive it either way.
        try Data("{ not json".utf8).write(
            to: URL(fileURLWithPath: directory).appendingPathComponent("\(id.uuidString).queue.json")
        )
        XCTAssertNil(store.load(for: id))
        try? FileManager.default.removeItem(atPath: directory)
    }
}
