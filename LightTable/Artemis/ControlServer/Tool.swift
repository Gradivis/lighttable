import Foundation

/// One thing Artemis can do in the host app. Handlers run on the main actor, so they can touch app state directly.
public protocol ControlTool {
    var name: String { get }
    var description: String { get }
    /// JSON Schema for the arguments object.
    var inputSchema: JSON { get }
    /// True when the tool may answer `needs_confirmation` instead of acting (shown to Artemis in the schema).
    var mayNeedConfirmation: Bool { get }
    @MainActor func run(_ arguments: [String: JSON]) async throws -> ToolResult
}

public enum ToolResult {
    case ok(JSON)
    /// Nothing was done; the app holds a pending item for the user to confirm in its own UI.
    case needsConfirmation(PendingItem)
}

public struct PendingItem: Sendable {
    public let id: String
    public let summary: String

    public init(id: String = UUID().uuidString, summary: String) {
        self.id = id
        self.summary = summary
    }
}

/// The only error text a tool can send back to Artemis. Any other error is reported as "the tool failed",
/// so an error that happens to carry a secret never leaves the app. Keep messages free of secrets.
public struct ToolError: Error {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// A closure-backed tool, for hosts that would rather not declare a type per tool.
public struct Tool: ControlTool {
    public let name: String
    public let description: String
    public let inputSchema: JSON
    public let mayNeedConfirmation: Bool
    private let handler: @MainActor ([String: JSON]) async throws -> ToolResult

    public init(name: String, description: String, inputSchema: JSON = ["type": "object", "properties": [:]],
                mayNeedConfirmation: Bool = false, handler: @escaping @MainActor ([String: JSON]) async throws -> ToolResult) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.mayNeedConfirmation = mayNeedConfirmation
        self.handler = handler
    }

    @MainActor public func run(_ arguments: [String: JSON]) async throws -> ToolResult {
        try await handler(arguments)
    }
}

public enum RegistrationError: Error, Equatable {
    /// The name reads like publish-live, approve, post or delete, and the host did not allow it explicitly.
    case sensitiveName(String)
    case duplicate(String)
}

@MainActor
public final class ToolRegistry {
    public private(set) var tools: [String: ControlTool] = [:]

    public init() {}

    /// Registers a tool. A name that reads like publish-live, approve, post or delete is refused unless the
    /// host passes `allowSensitiveName: true` for that one tool, so such a tool can never appear by accident.
    public func register(_ tool: ControlTool, allowSensitiveName: Bool = false) throws {
        if Self.isSensitiveName(tool.name) && !allowSensitiveName { throw RegistrationError.sensitiveName(tool.name) }
        guard tools[tool.name] == nil else { throw RegistrationError.duplicate(tool.name) }
        tools[tool.name] = tool
    }

    public var sortedTools: [ControlTool] { tools.values.sorted { $0.name < $1.name } }

    nonisolated public static func isSensitiveName(_ name: String) -> Bool {
        let words = Set(nameWords(name))
        if !words.isDisjoint(with: ["approve", "post", "delete"]) { return true }
        if words.contains("publish") && words.contains("live") { return true }
        let squashed = name.lowercased().filter(\.isLetter)
        return squashed.contains("publishlive")
    }

    /// Splits snake_case, kebab-case and camelCase into lowercase words.
    nonisolated static func nameWords(_ name: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in name {
            if !character.isLetter && !character.isNumber {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if character.isUppercase && !current.isEmpty {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.lowercased() }
    }
}
