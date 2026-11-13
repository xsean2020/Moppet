import Foundation

/// Result cache for heavy scans (directory sizing) — mole's 7-day TTL
/// directory-size cache, adapted. Entries invalidate on directory mtime
/// change or TTL expiry; stored as JSON under ~/.moppet/brain/.
final class SizeCache {

    struct Entry: Codable {
        var bytes: Int64
        var files: Int
        var dirMTime: Double
        var cachedAt: Date
    }

    static let shared = SizeCache()

    private var store: [String: Entry] = [:]
    private let lock = NSLock()
    private let ttl: TimeInterval = 3 * 24 * 3600
    private var lastPersist = Date.distantPast
    /// LRU cap — without one the store grew without bound. 5000, not 500:
    /// ONE Analyze pass over ~/Library at depth 2 stores hundreds of subtree
    /// entries; a 500 cap evicted the earlier ones DURING the scan, so the
    /// next visit was cold everywhere ("nothing changed but it re-measured").
    /// Entries are ~100B of JSON — 5000 ≈ 500KB on disk.
    static let maxEntries = 5000

    static var fileURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".moppet/brain")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("size-cache.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL) {
            if let decoded = Self.decode(data) {
                store = decoded
            } else {
                // Undecodable cache (schema change, corruption): drop the file
                // rather than re-writing over it forever.
                try? FileManager.default.removeItem(at: Self.fileURL)
                store = [:]
            }
        }
    }

    /// Disk decode shared by init and reloadFromDisk(). nil = undecodable.
    /// Must match persist()'s .iso8601 — the default decoder strategy made
    /// every reload fail silently, so the disk cache never worked.
    private static func decode(_ data: Data) -> [String: Entry]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([String: Entry].self, from: data)
    }

    /// Test seam for the smoke suite's size-cache.json swap-ins: after a
    /// defer restores the file bytes, re-seat those bytes in the singleton's
    /// in-memory store. Without this the memory stays empty (the only other
    /// disk load is init), and the next insert's throttled whole-store
    /// persist overwrites the just-restored file with fixture-only entries —
    /// exactly the warm-entry loss the swap-in blocks promise to prevent.
    /// Mirrors init's contract: no file → empty store; undecodable file →
    /// drop it and start empty.
    func reloadFromDisk() {
        lock.lock(); defer { lock.unlock() }
        if let data = try? Data(contentsOf: Self.fileURL) {
            if let decoded = Self.decode(data) {
                store = decoded
            } else {
                try? FileManager.default.removeItem(at: Self.fileURL)
                store = [:]
            }
        } else {
            store = [:]
        }
    }

    private func persist() {
        evictIfNeeded()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(store) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    /// Caller must hold `lock`.
    private func evictIfNeeded() {
        guard store.count > Self.maxEntries else { return }
        // Evict in BATCHES down to 90% of the cap. Trimming to exactly the
        // cap meant the very next insert pushed the store over again, so a
        // cold scan re-sorted all 5000 entries on every persist tick.
        // Sorted-prefix is O(n log n) on an already-small dictionary — the
        // win here is doing it 10× less often, not a fancier data structure.
        let target = Self.maxEntries - Self.maxEntries / 10
        let surplus = store.count - target
        guard surplus > 0 else { return }
        let oldest = store.sorted { $0.value.cachedAt < $1.value.cachedAt }.prefix(surplus)
        for (key, _) in oldest {
            store.removeValue(forKey: key)
        }
    }

    private func directoryMTime(_ url: URL) -> Double {
        // URL.resourceValues(.contentModificationDateKey) does NOT update for
        // directories when children are created/deleted (verified on macOS 26:
        // identical value across create+delete — the old guard compared a
        // constant, so cached sizes stuck until TTL no matter what changed).
        // FileManager.attributesOfItem(.modificationDate) is the real signal.
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate]
            as? Date)?.timeIntervalSince1970 ?? 0
    }

    /// Canonical cache key: symlink/firmlink-resolved path. `contentsOfDirectory`
    /// returns URLs under the RESOLVED path (/var → /private/var on macOS),
    /// while a caller-built URL keeps the unresolved form — keys must match
    /// or every enumerated child misses its own just-stored summary.
    /// Uses real `realpath` (ScanEngine.realFileSystemPath), NOT
    /// resolvingSymlinksInPath: that API leaves /var-class paths unresolved
    /// (the very mismatch this key exists to prevent), so a caller URL
    /// /tmp/x and an enumerated child /private/tmp/x produced two entries
    /// for one directory and remove()/invalidate() could miss the real key.
    private static func cacheKey(_ url: URL) -> String {
        ScanEngine.realFileSystemPath(url.path)
    }

    func lookup(_ url: URL) -> ScanEngine.SizeSummary? {
        // cacheKey's realpath is a pure filesystem read (no shared state) —
        // keep it OUTSIDE the critical section so parallel scan threads don't
        // serialize on it. Only the table access and the mtime comparison
        // below need the lock.
        let key = Self.cacheKey(url)
        lock.lock(); defer { lock.unlock() }
        guard let entry = store[key] else { return nil }
        guard Date().timeIntervalSince(entry.cachedAt) < ttl else {
            store.removeValue(forKey: key)
            return nil
        }
        guard entry.dirMTime == directoryMTime(url) else {
            // Stale — drop it instead of leaving it to TTL/eviction. Every
            // caller re-measures on this nil and store() overwrites the key.
            store.removeValue(forKey: key)
            return nil
        }
        return ScanEngine.SizeSummary(bytes: entry.bytes, files: entry.files)
    }

    /// Pre-measurement mtime baseline: callers sample this BEFORE walking the
    /// directory and pass it back to store(_:summary:mtimeBaseline:). The
    /// staleness contract compares the mtime the measurement STARTED from —
    /// sampling at commit time (after the walk) baked any change made during
    /// the measurement into the entry as "still valid".
    func measurementStartMTime(of url: URL) -> Double {
        // Pure filesystem read — no shared state, no lock needed.
        directoryMTime(url)
    }

    /// Commit a summary measured from `url`. `mtimeBaseline` must be sampled
    /// via measurementStartMTime(of:) BEFORE the walk: store() re-checks it
    /// against the directory's current mtime and refuses to cache when they
    /// differ. A change during the measurement means the summary already
    /// missed it — stamping the post-walk mtime would bake the change in as
    /// "still valid" until the next change or the 3-day TTL. Callers return
    /// the (best-available) summary either way; only the cache write is
    /// conditional.
    func store(_ url: URL, summary: ScanEngine.SizeSummary, mtimeBaseline: Double) {
        // realpath outside the lock — same rationale as lookup().
        let key = Self.cacheKey(url)
        lock.lock(); defer { lock.unlock() }
        guard mtimeBaseline == directoryMTime(url) else { return }
        insert(key, summary: summary, dirMTime: mtimeBaseline)
    }

    /// Two-argument form for callers that did not sample a pre-walk baseline.
    /// Without it the entry cannot be checked against mid-walk changes, so
    /// the only guard left is commit-clock sanity: a directory whose mtime is
    /// ahead of the commit clock changed after the summary was captured (a
    /// clock-stamped change postdates every moment the summary could have
    /// been measured), so the summary provably misses the directory's current
    /// state — refuse it rather than serve it. The 1s allowance tolerates
    /// timestamp-source jitter between the filesystem and the process clock;
    /// anything beyond that is a real post-capture change.
    func store(_ url: URL, summary: ScanEngine.SizeSummary) {
        // realpath outside the lock — same rationale as lookup(); only the
        // mtime read/compare stays inside.
        let key = Self.cacheKey(url)
        lock.lock(); defer { lock.unlock() }
        let mtime = directoryMTime(url)
        guard mtime <= Date().timeIntervalSince1970 + 1 else { return }
        insert(key, summary: summary, dirMTime: mtime)
    }

    /// Caller must hold `lock`. `key` is cacheKey(url), normalized OUTSIDE
    /// the critical section (see lookup()).
    private func insert(_ key: String, summary: ScanEngine.SizeSummary, dirMTime: Double) {
        store[key] = Entry(
            bytes: summary.bytes, files: summary.files,
            dirMTime: dirMTime, cachedAt: Date())
        // Throttle disk writes during big cold scans.
        if Date().timeIntervalSince(lastPersist) > 2 {
            lastPersist = Date()
            persist()
        }
    }

    /// Drop ONE entry — no ancestor walk. Analyze deletions refresh their
    /// ancestors' summaries from the in-memory tree instead of dropping them
    /// (see `FileNode.applyDeletion`); only the deleted path itself and the
    /// home root (not derivable from the tree) need a plain removal.
    func remove(_ url: URL) {
        // realpath outside the lock — same rationale as lookup().
        let key = Self.cacheKey(url)
        lock.lock(); defer { lock.unlock() }
        store.removeValue(forKey: key)
        // Same throttle as store(): a batch delete hits this per node and
        // each persist() re-encodes the whole store to disk. In-memory state
        // is already correct here, so the worst case is a flush ≤2s late —
        // batch callers end with persistNow() to close the window.
        if Date().timeIntervalSince(lastPersist) > 2 {
            lastPersist = Date()
            persist()
        }
    }

    /// Immediate flush of the throttled disk writes — call at the end of a
    /// bulk measuring pass so a quit right afterwards doesn't lose the
    /// just-measured subtree summaries (store() only persists every 2s).
    func persistNow() {
        lock.lock(); defer { lock.unlock() }
        persist()
    }

    /// Drop the cached summary for `url` AND every ancestor up to the home
    /// folder.
    ///
    /// Deleting a file bumps the mtime of its own parent directory only —
    /// directories further up keep their old mtime (verified: same value
    /// before and after a nested delete). Their cached `bytes` therefore
    /// looked "still valid" and the Analyze view kept showing the pre-delete
    /// size for every parent until the 3-day TTL. Callers that mutate a tree
    /// must drop the whole chain.
    func invalidate(_ url: URL) {
        // Same canonicalization as the STORE side (realpath): with the old
        // resolvingSymlinksInPath here, /var-class paths removed keys that
        // were never stored and left the real ones alive. Both realpath calls
        // are pure filesystem reads — keep them OUTSIDE the critical section
        // (same rationale as lookup()); only the ancestor-walk removals below
        // need the lock.
        var current = URL(fileURLWithPath: ScanEngine.realFileSystemPath(url.path))
        let home = URL(fileURLWithPath: ScanEngine.realFileSystemPath(
            FileManager.default.homeDirectoryForCurrentUser.path))
        lock.lock(); defer { lock.unlock() }
        while true {
            store.removeValue(forKey: current.path)
            if current.path == home.path || current.path == "/" { break }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        // Same throttle as store() — see remove().
        if Date().timeIntervalSince(lastPersist) > 2 {
            lastPersist = Date()
            persist()
        }
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return store.count
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        store.removeAll()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }
}
