import XCTest
@testable import TermuxCore

/// Tests for the `apt` script-package command, exercised without the network:
/// every path that does not need HTTPS (usage, index rules, cached-index
/// handling) runs against an in-memory filesystem.
final class AptTests: XCTestCase {

    private func makeContext() -> (ShellContext, ShellIO, () -> String) {
        let (io, text) = ShellIO.capturing()
        let context = ShellContext(
            filesystem: InMemoryFileSystem(),
            environment: [:],
            io: io,
            commandRegistry: .standard()
        )
        return (context, io, text)
    }

    private func run(_ line: String) -> (Int32, String) {
        let (context, _, text) = makeContext()
        let script = try! ShellParser.parse(line: line, environment: [:], home: "/", lastExitCode: 0)
        let status = ShellInterpreter().execute(script, in: context)
        return (status, text())
    }

    func testAptWithoutArgumentsPrintsUsage() {
        let (status, output) = run("apt")
        XCTAssertEqual(status, 2)
        XCTAssertTrue(output.contains("usage: apt"))
    }

    func testUnknownSubCommandFails() {
        let (status, output) = run("apt teleport")
        XCTAssertEqual(status, 1)
        XCTAssertTrue(output.contains("unknown sub-command"))
    }

    func testInstallWithoutIndexFails() {
        let (status, output) = run("apt install tool")
        XCTAssertEqual(status, 1)
        // install refreshes the index first, which fails with its own message.
        XCTAssertTrue(output.contains("apt:"))
    }

    func testSetIndexRejectsPlainHTTP() {
        let (status, output) = run("apt set-index http://example.org/index.json")
        XCTAssertEqual(status, 1)
        XCTAssertTrue(output.contains("https"))
    }

    func testSetIndexAcceptsHTTPSAndShowIndexEchoesIt() {
        let (status, output) = run("apt set-index https://example.org/index.json; apt index")
        XCTAssertEqual(status, 0)
        XCTAssertTrue(output.contains("https://example.org/index.json"))
    }

    func testListWithoutCacheFails() {
        let (status, output) = run("apt list")
        XCTAssertEqual(status, 1)
        XCTAssertTrue(output.contains("apt update"))
    }

    func testManifestDecodes() throws {
        let json = """
        [{"name":"hello","version":"1.1","description":"says hello",
          "files":{"hello":"https://example.org/hello.sh"},"entry":"hello"}]
        """
        let manifests = try JSONDecoder().decode([PackageManifest].self, from: Data(json.utf8))
        XCTAssertEqual(manifests.count, 1)
        XCTAssertEqual(manifests[0].name, "hello")
        XCTAssertEqual(manifests[0].entry, "hello")
    }

    func testTextFileNameRules() {
        XCTAssertTrue(AptCommands.isInstallableFileName("tool.sh"))
        XCTAssertTrue(AptCommands.isInstallableFileName("README.txt"))
        XCTAssertTrue(AptCommands.isInstallableFileName("gitstatus"))
        XCTAssertTrue(AptCommands.isInstallableFileName("python.wasm"))
        XCTAssertFalse(AptCommands.isInstallableFileName("tool.bin"))
        XCTAssertFalse(AptCommands.isInstallableFileName("lib.dylib"))
        XCTAssertFalse(AptCommands.isInstallableFileName("payload.tar.gz"))
        XCTAssertFalse(AptCommands.isInstallableFileName("../escape.sh"))
        XCTAssertFalse(AptCommands.isInstallableFileName("..\\escape.wasm"))
    }
}
