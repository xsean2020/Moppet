import Foundation

/// Durable UI-only state for a Chat session. Credentials are intentionally
/// excluded; provider credentials are resolved from the shared credential store.
struct AssistantChatPresentation: Codable, Equatable {
    var draft = ""
    var attachmentDataURLs: [String] = []
    var skillID = ""
    /// Chat 会话级能力开关：空集合表示全部启用；Optional 兼容旧文件。
    var disabledSkillIDs: [String]? = nil
    var disabledMCPServerIDs: [String]? = nil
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

    // PERF: `save` used to do a full read → JSON decode → encode → atomic
    // write → chmod on every keystroke (`.onChange(of: draft)`). Keep the
    // database in memory and coalesce writes with a trailing debounce: body
    // updates stay O(1), disk I/O happens at most once per `writeDebounce`.
    // `flush()` is called on session switch / window close so state is never
    // lost, and is the only path that writes synchronously.
    private static let lock = NSLock()
    private static let writeQueue = DispatchQueue(label: "com.moppet.chat-presentation.write",
                                                  qos: .utility)
    private static var cachedDatabase: Database?
    private static var cachedURL: URL?
    private static var pendingWrite: DispatchWorkItem?
    static var writeDebounce: TimeInterval = 0.5

    /// Cache is keyed by URL so `fileURLOverride` in previews/smoke tests
    /// never sees another session's database.
    private static func databaseLocked() -> Database {
        let url = fileURL
        if cachedURL == url, let cachedDatabase { return cachedDatabase }
        var database = Database()
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(Database.self, from: data) {
            database = decoded
        }
        cachedURL = url
        cachedDatabase = database
        return database
    }

    static func load(sessionID: String?) -> AssistantChatPresentation {
        guard let sessionID, !sessionID.isEmpty else { return AssistantChatPresentation() }
        lock.lock()
        let database = databaseLocked()
        let result = database.sessions[sessionID] ?? AssistantChatPresentation()
        lock.unlock()
        return result
    }

    static func save(_ presentation: AssistantChatPresentation, sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { return }
        lock.lock()
        var database = databaseLocked()
        database.sessions[sessionID] = presentation
        cachedDatabase = database
        pendingWrite?.cancel()
        let work = DispatchWorkItem {
            flush()
        }
        pendingWrite = work
        writeQueue.asyncAfter(deadline: .now() + writeDebounce, execute: work)
        lock.unlock()
    }

    /// Persist immediately (session switch, window close, app quit).
    static func flush() {
        lock.lock()
        pendingWrite?.cancel()
        pendingWrite = nil
        let database = cachedDatabase
        let url = cachedURL ?? fileURL
        lock.unlock()
        guard let database else { return }
        write(database, to: url)
    }

    private static func write(_ database: Database, to url: URL) {
        guard let data = try? JSONEncoder().encode(database) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
