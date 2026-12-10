#if canImport(WasmKit) && canImport(WasmKitWASI) && canImport(SystemPackage)
import Foundation
import SystemPackage
import WasmKit
import WasmKitWASI

/// Runs a WASI Preview 1 executable inside the app process. Guest programs get
/// only the app's shell filesystem root as a preopened directory; they cannot
/// spawn native processes or access arbitrary host paths.
enum WasmCommand {
    static let command = AnyShellCommand(
        name: "wasm",
        summary: "Run a WebAssembly WASI program inside the app sandbox.",
        usage: "<module.wasm> [arguments…]"
    ) { context, args in
        guard let path = args.first else {
            context.io.stderr("usage: wasm <module.wasm> [arguments…]\n")
            return 2
        }

        do {
            let modulePath = context.resolve(path)
            let moduleBytes = try context.filesystem.read(modulePath)
            guard moduleBytes.count <= 32 * 1024 * 1024 else {
                context.io.stderr("wasm: module exceeds the 32 MiB safety limit\n")
                return 1
            }
            let module = try WasmKit.parseWasm(bytes: Array(moduleBytes))
            let temporaryDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("toish-wasi-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

            let inputURL = temporaryDirectory.appendingPathComponent("stdin")
            let outputURL = temporaryDirectory.appendingPathComponent("stdout")
            let errorURL = temporaryDirectory.appendingPathComponent("stderr")
            try Data((context.io.stdin() ?? "").utf8).write(to: inputURL)
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
            FileManager.default.createFile(atPath: errorURL.path, contents: nil)

            let input = try FileDescriptor.open(FilePath(inputURL.path), .readOnly)
            let output = try FileDescriptor.open(
                FilePath(outputURL.path), .writeOnly,
                options: [.create, .truncate], permissions: [.ownerRead, .ownerWrite]
            )
            let errorOutput = try FileDescriptor.open(
                FilePath(errorURL.path), .writeOnly,
                options: [.create, .truncate], permissions: [.ownerRead, .ownerWrite]
            )
            defer {
                try? input.close()
                try? output.close()
                try? errorOutput.close()
            }

            let preopens: [String: String]
            if let local = context.filesystem as? LocalFileSystem {
                preopens = ["/": local.root]
            } else {
                // In-memory filesystems have no matching host path. In
                // particular, never map their virtual `/` to the real `/`.
                preopens = [:]
            }
            let wasi = try WASIBridgeToHost(
                args: [URL(fileURLWithPath: modulePath).lastPathComponent] + Array(args.dropFirst()),
                environment: context.environment.values,
                preopens: preopens,
                stdin: input,
                stdout: output,
                stderr: errorOutput
            )
            let engine = Engine()
            let store = Store(engine: engine)
            var imports = Imports()
            wasi.link(to: &imports, store: store)
            let instance = try module.instantiate(store: store, imports: imports)
            let exitCode = try wasi.start(instance)

            try? input.close()
            try? output.close()
            try? errorOutput.close()
            let stdout = try Data(contentsOf: outputURL)
            let stderr = try Data(contentsOf: errorURL)
            if stdout.count + stderr.count > 8 * 1024 * 1024 {
                context.io.stderr("wasm: output exceeded 8 MiB\n")
                return 1
            }
            if !stdout.isEmpty { context.io.stdout(String(decoding: stdout, as: UTF8.self)) }
            if !stderr.isEmpty { context.io.stderr(String(decoding: stderr, as: UTF8.self)) }
            return Int32(clamping: exitCode)
        } catch {
            context.io.stderr("wasm: \(error)\n")
            return 1
        }
    }
}
#else
import Foundation

enum WasmCommand {
    static let command = AnyShellCommand(
        name: "wasm",
        summary: "Run a WebAssembly WASI program when the runtime is included.",
        usage: "<module.wasm> [arguments…]"
    ) { context, _ in
        context.io.stderr("wasm: WasmKit is not included in this platform build.\n")
        return 1
    }
}
#endif
