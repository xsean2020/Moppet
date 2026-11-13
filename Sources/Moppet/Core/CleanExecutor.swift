import Foundation
import AppKit

/// Executes deletions for a batch of findings and records history.
///
/// Mirrors mole's `mole_delete` semantics: trash-routed items go through
/// NSWorkspace (recoverable), permanent items through FileManager, and every
/// path is re-validated by SafetyGuard immediately before removal
/// (post-scan, pre-delete — the TOCTOU guard mole also performs).
enum CleanExecutor {

    static func clean(findings: [Finding],
                      progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in })
        async -> [CleanOutcome] {
        var outcomes: [CleanOutcome] = []
        let modeByItem = itemModes()

        // Group trash items so NSWorkspace can recycle them in one batch.
        let trashTargets = findings.filter { modeByItem[$0.itemID] == .trash }
        let permanentTargets = findings.filter { modeByItem[$0.itemID] != .trash }

        var done = 0
        let total = findings.count

        // 1) Permanent removals, one by one, re-validated just before removal.
        for finding in permanentTargets {
            let outcome = remove(finding: finding)
            outcomes.append(outcome)
            done += 1
            progress(done, total)
        }

        // 2) Trash removals in a single recycle batch (async recycle) —
        // re-validated first, like the permanent branch (the whitelist must
        // apply no matter which route deletes).
        if !trashTargets.isEmpty {
            let allowed = trashTargets.filter { SafetyGuard.checkDeletable($0.url).allowed }
            for blocked in trashTargets where !allowed.contains(where: { $0.url == blocked.url }) {
                outcomes.append(CleanOutcome(
                    path: blocked.url.path, bytes: blocked.bytes, itemID: blocked.itemID,
                    mode: .trash, success: false, error: "blocked by safety guard"))
                done += 1
                progress(done, total)
            }
            let urls = allowed.map(\.url)
            _ = try? await NSWorkspace.shared.recycle(urls)
            for finding in allowed {
                // If the original path no longer exists, recycling succeeded.
                let ok = !FileManager.default.fileExists(atPath: finding.url.path)
                outcomes.append(
                    CleanOutcome(
                        path: finding.url.path,
                        bytes: finding.bytes,
                        itemID: finding.itemID,
                        mode: .trash,
                        success: ok,
                        error: ok ? nil : "could not move to Trash"
                    )
                )
                done += 1
                progress(done, total)
            }
        }

        return outcomes
    }

    private static func remove(finding: Finding) -> CleanOutcome {
        let fm = FileManager.default
        // Final re-validation right before the destructive call.
        guard SafetyGuard.checkDeletable(finding.url).allowed else {
            return CleanOutcome(path: finding.url.path, bytes: finding.bytes,
                                itemID: finding.itemID, mode: .permanent,
                                success: false, error: "blocked by safety guard")
        }
        do {
            try fm.removeItem(at: finding.url)
            return CleanOutcome(path: finding.url.path, bytes: finding.bytes,
                                itemID: finding.itemID, mode: .permanent,
                                success: true, error: nil)
        } catch {
            return CleanOutcome(path: finding.url.path, bytes: finding.bytes,
                                itemID: finding.itemID, mode: .permanent,
                                success: false, error: error.localizedDescription)
        }
    }

    private static func itemModes() -> [String: DeletionMode] {
        var map: [String: DeletionMode] = [:]
        for section in RuleLibrary.sections {
            for item in section.items { map[item.id] = item.mode }
        }
        return map
    }
}

// MARK: - History store (JSON, mole operations.log analogue)

enum HistoryStore {

    static var storageURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Moppet/history.json")
    }

    static func load() -> [CleanRecord] {
        guard let data = try? Data(contentsOf: storageURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([CleanRecord].self, from: data) {
            return decoded
        }
        // Undecodable history (schema drift from a newer build, corruption):
        // back it up instead of letting the next append overwrite the file —
        // the audit log is the only trace of what a clean removed. The name
        // comes from the file's own mtime, not the current clock: load()
        // runs on every dashboard/history refresh, and a clock-named copy
        // would pile up one new history-corrupt-*.json per refresh. With the
        // mtime, an unchanged corrupt file re-attempts the same destination,
        // which already exists — so the corrupted data is preserved exactly
        // ONCE per file state — while a re-corrupted file (new mtime) still
        // gets its own copy.
        let mtime = ((try? FileManager.default.attributesOfItem(
            atPath: storageURL.path))?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let backup = storageURL.deletingLastPathComponent()
            .appendingPathComponent("history-corrupt-\(Int(mtime)).json")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: storageURL, to: backup)
        }
        return []
    }

    /// Lifetime totals for the dashboard: how much has Moppet cleaned, how
    /// often, and how it was split between permanent removal and the Trash.
    struct Totals {
        var runs: Int = 0
        /// Successful deletions only (failed outcomes never freed bytes).
        var permanentBytes: Int64 = 0
        var trashBytes: Int64 = 0
        var itemCount: Int = 0
        var lastRun: Date?
        /// Freed bytes per run, oldest → newest (dashboard sparkline).
        var recentRuns: [(date: Date, bytes: Int64)] = []

        var totalBytes: Int64 { permanentBytes + trashBytes }
    }

    /// Computed from the audit log — the History page and the dashboard show
    /// the same numbers because both come from here.
    static func totals(limitRecent: Int = 10) -> Totals {
        // Sort by date: the dashboard sparkline must read chronologically
        // regardless of the order records happen to sit in the file.
        let records = load().sorted { $0.date < $1.date }
        var totals = Totals()
        totals.runs = records.count
        for record in records {
            totals.lastRun = max(totals.lastRun ?? .distantPast, record.date)
            var hasSuccessfulItem = false
            for item in record.items where item.success {
                hasSuccessfulItem = true
                totals.itemCount += 1
                switch item.mode {
                case .permanent: totals.permanentBytes += item.bytes
                case .trash: totals.trashBytes += item.bytes
                }
            }
            // Older records (pre-item-detail schemas) carry no items — their
            // freedBytes are the only trace of what was cleaned, so any
            // record without a successful item contributes its freedBytes.
            // Per record, not a whole-history gate: a mixed legacy+new
            // history must not drop the old records' bytes the moment one
            // newer record holds a successful item.
            if !hasSuccessfulItem {
                totals.permanentBytes += record.freedBytes
            }
        }
        totals.recentRuns = records.suffix(limitRecent).map { ($0.date, $0.freedBytes) }
        return totals
    }

    /// load→append→save is read-modify-write; the UI and the agent's
    /// cleaning tools call it from different threads and used to drop each
    /// other's audit records.
    private static let lock = NSLock()

    /// Companion lockfile for the cross-process advisory lock. The `lock`
    /// above only serializes threads inside ONE process, but history.json is
    /// written by separate OS processes — the GUI app, the --scheduled-clean
    /// LaunchAgent child (Scheduler.swift:212) and every standalone --mcp
    /// process (ToolRegistry) — and two overlapping load→save cycles made the
    /// last writer's whole-file save erase the records the other process had
    /// appended after its load. A BSD flock serializes the read-modify-write
    /// across all of them. The lock file is a companion (not history.json
    /// itself) because save() replaces the file atomically: a lock taken on
    /// the old inode would not cover the new one.
    private static var crossProcessLockPath: String {
        storageURL.deletingLastPathComponent()
            .appendingPathComponent("history.json.lock").path
    }

    /// Budget for retrying transient lock acquisition (open EMFILE/ENFILE,
    /// flock ENOLCK — both seen under heavy process churn when another
    /// --smoke suite runs concurrently) before degrading to an unlocked
    /// write. One degraded read-modify-write cycle is exactly the
    /// single-vanished-record signature this lock exists to prevent: its load
    /// predates the other writer's append and its save lands after, wiping
    /// that one record — so a transient failure must WAIT, not race.
    private static let crossProcessLockRetryBudget: TimeInterval = 2

    /// Runs `body` while holding an exclusive flock on the companion lock
    /// file — the critical section every process's load→save cycle must
    /// serialize through. Transient open/lock failures are retried within
    /// `crossProcessLockRetryBudget`; only a persistent failure degrades to
    /// running `body` unlocked (an unlocked write beats a dropped audit
    /// record, and the failure mode falls back to the pre-flock behavior
    /// instead of losing history outright). Unlock/close are sequenced AFTER
    /// `body()` in plain order — a scope-exit `defer` around the unlock fired
    /// at the end of its own block, i.e. BEFORE `body()`, leaving the RMW
    /// unlocked.
    private static func withCrossProcessLock(_ body: () -> Void) {
        try? FileManager.default.createDirectory(
            at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_CLOEXEC: a child spawned while this process holds the lock must
        // not inherit the locked fd — an inherited fd shares the same flock,
        // so the child's own append would sail through without waiting.
        let deadline = Date().addingTimeInterval(crossProcessLockRetryBudget)
        var fd: Int32 = -1
        while true {
            fd = open(crossProcessLockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            if fd >= 0 { break }
            if errno == EINTR { continue }
            if Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard fd >= 0 else { body(); return }
        var locked = false
        while true {
            if flock(fd, LOCK_EX) == 0 { locked = true; break }
            if errno == EINTR { continue }
            if Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        body()
        if locked { flock(fd, LOCK_UN) }
        close(fd)
    }

    static func append(_ record: CleanRecord) {
        lock.lock()
        defer { lock.unlock() }
        // NSLock guards the in-process read-modify-write; the flock guards it
        // across processes — without the latter, the last writer's save
        // erased the records the other process appended after its load.
        withCrossProcessLock {
            var all = load()
            all.append(record)
            if all.count > 200 { all = Array(all.suffix(200)) }
            save(all)
        }
    }

    static func save(_ records: [CleanRecord]) {
        let fm = FileManager.default
        let dir = storageURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    /// Same lock as `append`: the UI's "clear all history" races the agent
    /// path appending audit records between this removeItem and the next
    /// load→append→save.
    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        // Same cross-process serialization as append(): a concurrent process's
        // load→append→save must either land before this removeItem (and be
        // cleared with the rest) or after it (starting from an empty file) —
        // never save a stale snapshot back over the user's just-cleared
        // history.
        withCrossProcessLock {
            try? FileManager.default.removeItem(at: storageURL)
        }
    }

    // MARK: - Export (CSV / JSON)

    /// CSV: one row per audited path. Empty records produce a header-only
    /// sheet so a "no runs yet" export still opens cleanly in spreadsheets.
    static func csvExport(records: [CleanRecord]) -> String {
        let header = ["run_date", "run_source", "run_sections", "path", "bytes",
                      "mode", "success", "error"]
        var rows = [header.joined(separator: ",")]
        let formatter = ISO8601DateFormatter()
        for record in records {
            let date = formatter.string(from: record.date)
            let source = (record.source?.rawValue
                          ?? resolvedSource(record).rawValue)
            let sections = record.sectionTitles.joined(separator: " | ")
            let items = record.items.isEmpty
                ? [CleanRecordItem(path: "-", bytes: record.freedBytes,
                                   mode: .permanent, success: true, error: nil)]
                : record.items
            for item in items {
                let fields: [String] = [
                    date,
                    source,
                    sections,
                    item.path,
                    String(item.bytes),
                    item.mode.rawValue,
                    item.success ? "true" : "false",
                    item.error ?? "",
                ]
                rows.append(fields.map(csvField).joined(separator: ","))
            }
        }
        // UTF-8 BOM first: without it Excel reads the file with its legacy
        // ANSI/MacRoman code page and every CJK audit field renders as
        // mojibake. Numbers/Excel/pandas all strip the BOM on load.
        return "\u{FEFF}" + rows.joined(separator: "\n") + "\n"
    }

    /// RFC 4180 quoting: wrap when the field contains a quote, comma,
    /// newline, carriage return — or an escaped quote inside.
    private static func csvField(_ value: String) -> String {
        if value.contains("\"") || value.contains(",") || value.contains("\n")
            || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func jsonExport(records: [CleanRecord]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(records)) ?? Data("[]\n".utf8)
    }
}

// MARK: - Disk info

enum DiskInfo {
    struct Snapshot: Equatable {
        let volumeName: String
        let totalBytes: Int64
        let freeBytes: Int64
        var usedBytes: Int64 { totalBytes - freeBytes }
        var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
    }

    static func snapshot() -> Snapshot {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
        ]
        if let values = try? url.resourceValues(forKeys: keys) {
            let total = Int64(values.volumeTotalCapacity ?? 0)
            // Deliberately the "important usage" figure: it includes APFS
            // purgeable space, which is what Finder reports as Available.
            // The plain `.volumeAvailableCapacity` key under-reports against
            // Finder (it excludes snapshots/purgeable blocks).
            let free = Int64(values.volumeAvailableCapacityForImportantUsage ?? 0)
            return Snapshot(
                volumeName: values.volumeName ?? "Macintosh HD",
                totalBytes: total,
                freeBytes: free
            )
        }
        return Snapshot(volumeName: "Macintosh HD", totalBytes: 0, freeBytes: 0)
    }
}
