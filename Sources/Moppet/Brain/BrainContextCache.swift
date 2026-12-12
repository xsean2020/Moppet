import Foundation
import CryptoKit

/// Optional request metadata. The rollout remains the source of conversation truth.
enum BrainContextCache {
    struct Entry: Codable, Equatable {
        let key: String
        let summary: String?
        let nativeContext: BrainNativeContext?
    }

    private struct File: Codable {
        var version = 1
        var entries: [Entry]
    }

    private static let lock = NSLock()
    private static var failedLoads: Set<String> = []

    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func key(history: [BrainResponseItem], indices: [Int], identity: String,
                    system: String, developer: String, specs: [BrainTools.Spec],
                    budget: BrainContextBudget) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data("context-v1\n\(identity)\n\(budget.windowTokens)\n\(system)\n\(developer)\n".utf8)
        data.append((try? encoder.encode(indices)) ?? Data())
        data.append((try? encoder.encode(history)) ?? Data())
        for spec in specs {
            data.append(Data((spec.name + "\n" + spec.description).utf8))
            data.append((try? JSONSerialization.data(withJSONObject: spec.parametersJSONSchema,
                                                      options: [.sortedKeys])) ?? Data())
        }
        return fingerprint(data)
    }

    private static func url(sessionID: String) -> URL {
        BrainRollout.directory.appendingPathComponent("context", isDirectory: true)
            .appendingPathComponent(fingerprint(Data(sessionID.utf8)) + ".json")
    }

    private static func load(_ url: URL) -> File? {
        guard !failedLoads.contains(url.path) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return File(entries: []) }
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
            guard file.version == 1 else { throw BrainError("Unsupported context cache version") }
            return file
        } catch {
            // Keep the corrupt file and disable writes for this path.
            failedLoads.insert(url.path)
            return nil
        }
    }

    static func entry(sessionID: String, key: String) -> Entry? {
        lock.withLock { load(url(sessionID: sessionID))?.entries.first { $0.key == key } }
    }

    @discardableResult
    static func save(_ entry: Entry, sessionID: String) -> Bool {
        lock.withLock {
            let target = url(sessionID: sessionID)
            guard var file = load(target) else { return false }
            file.entries.removeAll { $0.key == entry.key }
            file.entries.append(entry)
            file.entries = Array(file.entries.suffix(8))
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: target.path) {
                    try Data(contentsOf: target).write(to: target.appendingPathExtension("bak"), options: .atomic)
                }
                try JSONEncoder().encode(file).write(to: target, options: .atomic)
                return true
            } catch { return false }
        }
    }
}
