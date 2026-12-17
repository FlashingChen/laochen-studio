import Foundation

/// Wire protocol: newline-delimited JSON. One `IPCRequest` line in, one `IPCResponse` line out.
public struct IPCRequest: Codable, Equatable, Sendable {
    public var id: String
    public var method: String
    /// Absolute path of the project to act on. Nil means the project currently open in the host.
    public var project: String?
    public var params: JSONValue?
    /// Who is asking, for the shared history: `user`, `agent` or `cli`. Nil means `cli`.
    public var author: String?

    public init(id: String = UUID().uuidString, method: String, project: String? = nil, params: JSONValue? = nil,
                author: String? = nil) {
        self.id = id
        self.method = method
        self.project = project
        self.params = params
        self.author = author
    }
}

public struct IPCError: Codable, Error, Equatable, Sendable {
    public var code: String
    public var message: String
    public var hint: String?

    public init(code: String, message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var result: JSONValue?
    public var error: IPCError?

    public init(id: String, result: JSONValue) {
        self.id = id
        self.ok = true
        self.result = result
    }

    public init(id: String, error: IPCError) {
        self.id = id
        self.ok = false
        self.error = error
    }
}

public enum IPCPaths {
    /// `~/Library/Application Support/LaochenStudio`. `LAOCHEN_SUPPORT_DIR` overrides it (tests, sandboxes).
    public static var supportDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["LAOCHEN_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LaochenStudio", isDirectory: true)
    }

    public static var socketURL: URL { supportDirectory.appendingPathComponent("laochen.sock") }
    public static var hostLogURL: URL { supportDirectory.appendingPathComponent("host.log") }
}
