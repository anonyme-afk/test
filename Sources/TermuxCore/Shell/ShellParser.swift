import Foundation

/// One simple command: a program and its arguments, plus its redirections.
public struct ShellCommand: Equatable, Sendable {
    public var words: [String]
    public var inputRedirect: String?
    public var outputRedirect: String?
    public var appendOutput: Bool
    public var errorRedirect: String?
    public var appendError: Bool
    public var mergeErrorToOutput: Bool

    public init(
        words: [String] = [],
        inputRedirect: String? = nil,
        outputRedirect: String? = nil,
        appendOutput: Bool = false,
        errorRedirect: String? = nil,
        appendError: Bool = false,
        mergeErrorToOutput: Bool = false
    ) {
        self.words = words
        self.inputRedirect = inputRedirect
        self.outputRedirect = outputRedirect
        self.appendOutput = appendOutput
        self.errorRedirect = errorRedirect
        self.appendError = appendError
        self.mergeErrorToOutput = mergeErrorToOutput
    }

    public var name: String { words.first ?? "" }
    public var arguments: [String] { Array(words.dropFirst()) }
    public var isEmpty: Bool { words.isEmpty }
}

/// Commands joined by `|`.
public struct ShellPipeline: Equatable, Sendable {
    public var commands: [ShellCommand]
    public var background: Bool

    public init(commands: [ShellCommand], background: Bool = false) {
        self.commands = commands
        self.background = background
    }
}

/// How a pipeline connects to the one before it.
public enum ShellConnector: Equatable, Sendable {
    case always
    case onSuccess
    case onFailure
}

public struct ShellStage: Equatable, Sendable {
    public var connector: ShellConnector
    public var pipeline: ShellPipeline

    public init(connector: ShellConnector = .always, pipeline: ShellPipeline) {
        self.connector = connector
        self.pipeline = pipeline
    }
}

/// A parsed command line.
public struct ShellScript: Equatable, Sendable {
    public var stages: [ShellStage]

    public init(stages: [ShellStage] = []) {
        self.stages = stages
    }

    public var isEmpty: Bool {
        stages.allSatisfy { $0.pipeline.commands.isEmpty }
    }
}

public enum ShellParser {

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case emptyRedirectTarget
        case trailingConnector
        case emptyPipeline

        public var description: String {
            switch self {
            case .emptyRedirectTarget: return "redirect without a target"
            case .trailingConnector: return "command line ends with an operator"
            case .emptyPipeline: return "empty command in a pipeline"
            }
        }
    }

    public static func parse(_ tokens: [ShellToken]) throws -> ShellScript {
        var stages: [ShellStage] = []
        var connector: ShellConnector = .always
        var pipelineCommands: [ShellCommand] = []
        var current = ShellCommand()
        var pendingBackground = false

        func finishCommand() throws {
            if !current.isEmpty {
                pipelineCommands.append(current)
                current = ShellCommand()
            }
        }

        func finishPipeline() throws {
            try finishCommand()
            guard !pipelineCommands.isEmpty else { throw ParseError.emptyPipeline }
            stages.append(ShellStage(connector: connector, pipeline: ShellPipeline(commands: pipelineCommands, background: pendingBackground)))
            pipelineCommands = []
            connector = .always
            pendingBackground = false
        }

        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case .word(let text):
                current.words.append(text)
                index += 1

            case .redirectOutput, .redirectAppend:
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else {
                    throw ParseError.emptyRedirectTarget
                }
                current.outputRedirect = target
                current.appendOutput = (token == .redirectAppend)
                index += 1

            case .redirectInput:
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else {
                    throw ParseError.emptyRedirectTarget
                }
                current.inputRedirect = target
                index += 1

            case .redirectError, .redirectErrorAppend:
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else {
                    throw ParseError.emptyRedirectTarget
                }
                current.errorRedirect = target
                current.appendError = (token == .redirectErrorAppend)
                index += 1

            case .redirectErrorToOutput:
                current.mergeErrorToOutput = true
                index += 1

            case .redirectAllOutput:
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else {
                    throw ParseError.emptyRedirectTarget
                }
                current.outputRedirect = target
                current.appendOutput = false
                current.mergeErrorToOutput = true
                index += 1

            case .pipe:
                try finishCommand()
                index += 1

            case .semicolon:
                try finishPipeline()
                index += 1

            case .background:
                pendingBackground = true
                try finishPipeline()
                index += 1

            case .andIf:
                try finishPipeline()
                connector = .onSuccess
                index += 1

            case .orIf:
                try finishPipeline()
                connector = .onFailure
                index += 1
            }
        }

        if !current.isEmpty || !pipelineCommands.isEmpty {
            try finishPipeline()
        }

        if connector != .always {
            throw ParseError.trailingConnector
        }

        return ShellScript(stages: stages)
    }

    public static func parse(
        line: String,
        environment: [String: String],
        home: String?,
        lastExitCode: Int32,
        commandSubstituter: ((String) -> String)? = nil,
        pathGlobber: ((String) -> [String]?)? = nil
    ) throws -> ShellScript {
        var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        // A trailing `\` continues on the next line; interactive shells handle
        // that at the read loop, so here it is only stripped.
        while trimmed.hasSuffix("\\") {
            trimmed.removeLast()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let tokens = try ShellTokenizer.tokenize(
            trimmed,
            environment: environment,
            home: home,
            lastExitCode: lastExitCode,
            commandSubstituter: commandSubstituter,
            pathGlobber: pathGlobber
        )
        return try parse(tokens)
    }
}
