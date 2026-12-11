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

    // MARK: - Versions

    func testVersionComparisonIsNumericNotLexicographic() {
        // The reason this exists: string comparison puts 1.10 before 1.9.
        XCTAssertEqual(AptCommands.compareVersions("1.9", "1.10"), -1)
        XCTAssertEqual(AptCommands.compareVersions("1.10", "1.9"), 1)
        XCTAssertEqual(AptCommands.compareVersions("2.0", "2.0"), 0)
        XCTAssertEqual(AptCommands.compareVersions("2", "2.0.0"), 0)
        XCTAssertEqual(AptCommands.compareVersions("1.0.1", "1.0"), 1)
    }

    // MARK: - Installed manifest

    private func makeFilesystemContext() -> (ShellContext, InMemoryFileSystem) {
        let filesystem = InMemoryFileSystem()
        let context = ShellContext(
            filesystem: filesystem,
            environment: [:],
            io: ShellIO(),
            commandRegistry: .standard()
        )
        return (context, filesystem)
    }

    func testInstalledManifestComesFromDiskNotFromTheIndex() throws {
        let (context, _) = makeFilesystemContext()
        let manifest = PackageManifest(
            name: "tool", version: "1.2", files: ["tool.sh": "https://example.org/t.sh"], entry: "tool"
        )
        AptCommands.saveInstalledManifest(manifest, context: context)
        XCTAssertEqual(AptCommands.installedManifest(context, "tool"), manifest)
        XCTAssertNil(AptCommands.installedManifest(context, "other"))

        // An index that no longer lists the package must not change what the
        // app believes is installed.
        let index = [PackageManifest(name: "tool", version: "9.9", files: ["tool.sh": "https://example.org/t.sh"])]
        try context.filesystem.write(
            PathResolver.join("/pkg", "index.json"),
            data: try JSONEncoder().encode(index)
        )
        XCTAssertEqual(AptCommands.installedManifest(context, "tool")?.version, "1.2")

        AptCommands.forgetInstalledManifest(context, "tool")
        XCTAssertNil(AptCommands.installedManifest(context, "tool"))
    }

    func testManifestWithChecksumsAndDependenciesDecodes() throws {
        let json = """
        [{"name":"git","version":"2.0","files":{"git.sh":"https://example.org/git.sh"},
          "depends":["libcurl"],"checksums":{"git.sh":"abc123"}}]
        """
        let manifest = try JSONDecoder().decode([PackageManifest].self, from: Data(json.utf8))[0]
        XCTAssertEqual(manifest.depends, ["libcurl"])
        XCTAssertEqual(manifest.checksums, ["git.sh": "abc123"])
    }

    func testOldIndexWithoutNewFieldsStillDecodes() throws {
        let json = """
        [{"name":"old","version":"0.1","files":{"old.sh":"https://example.org/old.sh"}},
         {"name":"future","version":"3","files":{"f.sh":"https://example.org/f.sh"},"unknownField":true}]
        """
        let manifests = try JSONDecoder().decode([PackageManifest].self, from: Data(json.utf8))
        XCTAssertEqual(manifests.count, 2)
        XCTAssertEqual(manifests[0].depends, [])
        XCTAssertEqual(manifests[0].checksums, [:])
    }

    // MARK: - Backup and rollback without the network

    func testRollbackRestoresTheBackupAndRefusesWithoutOne() throws {
        let (context, filesystem) = makeFilesystemContext()
        let package = PathResolver.join("/pkg", "tool")
        let backup = AptCommands.backupPath(context, "tool")
        try filesystem.createDirectory(package)
        try filesystem.write(PathResolver.join(package, "tool.sh"), data: Data("new".utf8))
        try filesystem.createDirectory(backup)
        try filesystem.write(PathResolver.join(backup, "tool.sh"), data: Data("old".utf8))

        XCTAssertEqual(AptCommands.rollback(context, ["tool"]), 0)
        XCTAssertEqual(String(decoding: try filesystem.read(PathResolver.join(package, "tool.sh")), as: UTF8.self), "old")
        XCTAssertFalse(filesystem.exists(backup))

        // A second rollback has nothing left to restore.
        XCTAssertEqual(AptCommands.rollback(context, ["tool"]), 1)
    }

    func testCopyDirectoryRecurses() throws {
        let (_, filesystem) = makeFilesystemContext()
        try filesystem.createDirectory("/src/nested")
        try filesystem.write("/src/a.txt", data: Data("a".utf8))
        try filesystem.write("/src/nested/b.txt", data: Data("b".utf8))
        try AptCommands.copyDirectory(from: "/src", to: "/dst", filesystem: filesystem)
        XCTAssertEqual(String(decoding: try filesystem.read("/dst/a.txt"), as: UTF8.self), "a")
        XCTAssertEqual(String(decoding: try filesystem.read("/dst/nested/b.txt"), as: UTF8.self), "b")
    }

    func testSearchAndInfoReadTheCachedIndex() throws {
        let (context, filesystem) = makeFilesystemContext()
        let index = [
            PackageManifest(name: "python", version: "3.12", description: "runtime", files: ["p.wasm": "https://example.org/p.wasm"]),
            PackageManifest(name: "lua", version: "5.4", description: "small language", files: ["l.wasm": "https://example.org/l.wasm"]),
        ]
        try filesystem.createDirectory("/pkg")
        try filesystem.write("/pkg/index.json", data: try JSONEncoder().encode(index))

        let (_, searchText) = { () -> (Int32, String) in
            let (io, text) = ShellIO.capturing()
            context.io = io
            let status = AptCommands.search(context, ["language"])
            return (status, text())
        }()
        XCTAssertTrue(searchText.contains("lua"), searchText)
        XCTAssertFalse(searchText.contains("python"), searchText)

        let (io2, infoText) = ShellIO.capturing()
        context.io = io2
        XCTAssertEqual(AptCommands.info(context, ["python"]), 0)
        XCTAssertTrue(infoText().contains("version: 3.12"), infoText())
    }
}
