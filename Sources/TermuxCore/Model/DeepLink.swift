import Foundation

/// Every `toish://` URL the app understands.
///
/// The scheme is how other apps, Shortcuts, widgets and the user's own scripts
/// reach the shell without a plugin system: iOS routes a tapped link here, and
/// the app turns it into the same model calls the UI makes.
///
/// ```
/// toish://run?cmd=ls%20-la          run a command in a new session
/// toish://profile?id=<uuid>         launch a profile by id
/// toish://profile?name=Claude       …or by name
/// toish://import?url=https://…      import a profile document
/// toish://file?path=~/notes.md      open a file in the editor
/// toish://terminal                 just show the terminal tab
/// ```
///
/// Parsing lives here, in pure Foundation, so it is tested on every platform
/// rather than only where UIKit exists.
public enum DeepLink: Equatable, Sendable {
    case run(command: String)
    case profile(id: UUID?, name: String?)
    case importProfiles(url: URL)
    case openFile(path: String)
    case terminal

    public enum ParseError: Error, CustomStringConvertible {
        case notToishURL
        case unknownAction(String)
        case missingParameter(String)

        public var description: String {
            switch self {
            case .notToishURL:
                return "Not a toish:// URL."
            case .unknownAction(let action):
                return "Unknown action '\(action)' in the toish:// URL."
            case .missingParameter(let name):
                return "The toish:// URL is missing its '\(name)' parameter."
            }
        }
    }

    public static let scheme = "toish"

    public static func parse(_ url: URL) throws -> DeepLink {
        guard url.scheme?.lowercased() == scheme else { throw ParseError.notToishURL }
        // `toish://run` puts "run" in the host; `toish:///run` puts it in the path.
        let action = (url.host ?? "").lowercased().isEmpty
            ? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            : (url.host ?? "").lowercased()

        var parameters: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            if let value = item.value {
                parameters[item.name] = value
            }
        }

        switch action {
        case "run":
            guard let command = parameters["cmd"], !command.isEmpty else {
                throw ParseError.missingParameter("cmd")
            }
            return .run(command: command)
        case "profile":
            let id = parameters["id"].flatMap(UUID.init(uuidString:))
            let name = parameters["name"]
            if id == nil && (name ?? "").isEmpty {
                throw ParseError.missingParameter("id or name")
            }
            return .profile(id: id, name: name)
        case "import":
            guard let value = parameters["url"], let url = URL(string: value) else {
                throw ParseError.missingParameter("url")
            }
            return .importProfiles(url: url)
        case "file":
            guard let path = parameters["path"], !path.isEmpty else {
                throw ParseError.missingParameter("path")
            }
            return .openFile(path: path)
        case "terminal", "":
            return .terminal
        default:
            throw ParseError.unknownAction(action)
        }
    }
}

