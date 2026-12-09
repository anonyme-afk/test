import Foundation

// URLSession lives in a separate module on Linux; without this the CI job on
// Ubuntu fails to compile while macOS succeeds.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Dispatch)
import Dispatch
#endif

/// Network commands that operate on URLs the user supplies.
///
/// Only `curl`-style GET is implemented because a synchronous HTTP client is
/// the one network primitive that is safe and useful in a terminal. Anything
/// else (git clone, package downloads) belongs to a remote profile.
public enum Network {

    public static var all: [AnyShellCommand] {
        [httpGet, ping, ipconfig]
    }

    public struct HTTPResponse: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var data: Data
        public var body: String { String(decoding: data, as: UTF8.self) }
    }

    /// A small synchronous HTTP client built on URLSession so it can be used
    /// from a command without an async context.
    public final class HTTPClient {
        public init() {}

        public func get(_ urlString: String, timeout: TimeInterval = 20) throws -> HTTPResponse {
            guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                throw ShellFileSystemError.io("unsupported URL: \(urlString)")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = timeout
            request.setValue("Toish/1.0", forHTTPHeaderField: "User-Agent")

            let semaphore = DispatchSemaphore(value: 0)
            final class ResultBox { var result: Result<HTTPResponse, Error>? }
            let box = ResultBox()

            URLSession.shared.dataTask(with: request) { data, response, error in
                defer { semaphore.signal() }
                if let error {
                    box.result = .failure(error)
                    return
                }
                let http = response as? HTTPURLResponse
                var headers: [String: String] = [:]
                for (key, value) in http?.allHeaderFields as? [String: String] ?? [:] {
                    headers[key.lowercased()] = value
                }
                box.result = .success(HTTPResponse(
                    status: http?.statusCode ?? 0,
                    headers: headers,
                    data: data ?? Data()
                ))
            }.resume()

            _ = semaphore.wait(timeout: .now() + timeout + 5)
            switch box.result {
            case .success(let response): return response
            case .failure(let error): throw ShellFileSystemError.io(error.localizedDescription)
            case nil: throw ShellFileSystemError.io("request timed out")
            }
        }
    }

    // MARK: http

    public static let httpGet = AnyShellCommand(
        name: "http",
        summary: "Fetch a URL and print the body.",
        usage: "[-I] [-o file] url"
    ) { context, args in
        var headersOnly = false
        var output: String?
        var url: String?
        var index = 0
        while index < args.count {
            switch args[index] {
            case "-I": headersOnly = true
            case "-o":
                index += 1
                if index < args.count { output = args[index] }
            default:
                url = args[index]
            }
            index += 1
        }
        guard let url else {
            return Builtins.Helpers.usage(context, "http", "[-I] [-o file] url")
        }

        do {
            let response = try HTTPClient().get(url)
            if headersOnly {
                context.io.stdout("HTTP \(response.status)\n")
                for key in response.headers.keys.sorted() {
                    context.io.stdout("\(key): \(response.headers[key] ?? "")\n")
                }
                return 0
            }
            if let output {
                do {
                    try context.filesystem.write(output, data: Data(response.body.utf8))
                    context.io.stderr("http: wrote \(response.body.utf8.count) bytes to \(output)\n")
                } catch {
                    return Builtins.Helpers.fail(context, "http: \(output): cannot write")
                }
            } else {
                context.io.stdout(response.body)
                if !response.body.hasSuffix("\n") { context.io.stdout("\n") }
            }
            return response.status >= 200 && response.status < 400 ? 0 : 1
        } catch {
            return Builtins.Helpers.fail(context, "http: \(url): \(error)")
        }
    }

    // MARK: ping

    /// ICMP is unavailable to sandboxed apps, so this checks TCP reachability
    /// on port 443 and says exactly that. It never pretends to be `ping`.
    public static let ping = AnyShellCommand(
        name: "ping",
        summary: "Check TCP 443 reachability (not ICMP).",
        usage: "host"
    ) { context, args in
        guard let host = args.first else {
            return Builtins.Helpers.usage(context, "ping", "host")
        }
        let semaphore = DispatchSemaphore(value: 0)
        final class Box { var reachable = false; var error: String? }
        let box = Box()

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        guard let url = components.url else {
            return Builtins.Helpers.fail(context, "ping: invalid host")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10

        let start = Date()
        URLSession.shared.dataTask(with: request) { _, response, error in
            defer { semaphore.signal() }
            if let response = response as? HTTPURLResponse {
                box.reachable = true
                _ = response
            } else if error == nil {
                box.reachable = true
            } else {
                box.error = error?.localizedDescription
            }
        }.resume()

        _ = semaphore.wait(timeout: .now() + 15)
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        if box.reachable {
            context.io.stdout("\(host) reachable over TCP/443 in \(elapsed) ms\n")
            return 0
        }
        context.io.stderr("ping: \(host): \(box.error ?? "unreachable")\n")
        return 1
    }

    // MARK: ipconfig

    public static let ipconfig = AnyShellCommand(
        name: "ipconfig",
        summary: "Print network interface information."
    ) { context, _ in
        context.io.stdout("lo0: 127.0.0.1\n")
        context.io.stdout("en0: active (details require the Network framework)\n")
        return 0
    }
}
