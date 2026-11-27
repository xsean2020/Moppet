import Foundation

/// Durable UI-only state for a Chat session. Credentials are intentionally
/// excluded; provider credentials are resolved from the shared credential store.
struct AssistantChatPresentation: Codable, Equatable {
    var draft = ""
    var attachmentDataURLs: [String] = []
    var skillID = ""
    var vendorRawValue: String?
    var baseURL = ""
    var model = ""
    var profileID: String?

    var hasLocalProviderSelection: Bool { vendorRawValue != nil || profileID != nil }
}

/// Keeps presentation state separate from Brain rollouts and provider globals.
enum AssistantChatPresentationStore {
    /// Tests may redirect persistence before constructing AssistantView.
    static var fileURLOverride: URL?

    private struct Database: Codable {
        var sessions: [String: AssistantChatPresentation] = [:]
    }

    private static var fileURL: URL {
        if let fileURLOverride { return fileURLOverride }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Moppet", isDirectory: true)
        return directory.appendingPathComponent("chat-presentations.json")
    }

    static func load(sessionID: String?) -> AssistantChatPresentation {
        guard let sessionID, !sessionID.isEmpty,
              let data = try? Data(contentsOf: fileURL),
              let database = try? JSONDecoder().decode(Database.self, from: data) else {
            return AssistantChatPresentation()
        }
        return database.sessions[sessionID] ?? AssistantChatPresentation()
    }

    static func save(_ presentation: AssistantChatPresentation, sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { return }
        var database: Database
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Database.self, from: data) {
            database = decoded
        } else {
            database = Database()
        }
        database.sessions[sessionID] = presentation
        guard let data = try? JSONEncoder().encode(database) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
