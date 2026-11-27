import Foundation

/// Per-conversation Work presentation state. Provider credentials never enter
/// this file; the selected model and execution policy are ordinary UI prefs.
enum AssistantWorkPresentationStore {
    static var fileURLOverride: URL?

    private struct Database: Codable {
        var conversations: [String: AssistantWorkConfiguration] = [:]
    }

    private static var fileURL: URL {
        if let fileURLOverride { return fileURLOverride }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Moppet", isDirectory: true)
        return directory.appendingPathComponent("work-presentations.json")
    }

    static func load(conversationID: String) -> AssistantWorkConfiguration? {
        guard let data = try? Data(contentsOf: fileURL),
              let database = try? JSONDecoder().decode(Database.self, from: data) else { return nil }
        return database.conversations[conversationID]
    }

    static func save(_ configuration: AssistantWorkConfiguration, conversationID: String) {
        guard !conversationID.isEmpty else { return }
        var database: Database
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Database.self, from: data) {
            database = decoded
        } else {
            database = Database()
        }
        database.conversations[conversationID] = configuration
        guard let data = try? JSONEncoder().encode(database) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
