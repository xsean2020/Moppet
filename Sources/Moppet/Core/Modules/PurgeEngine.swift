import Foundation

/// Project artifact purger — SwiftUI cousin of `mo purge`:
/// finds regenerable build artifacts (node_modules, target/, build/, …)
/// under developer roots, reports sizes, removes selected.
enum PurgeEngine {

    struct Artifact: Identifiable {
        let id = UUID()
        let url: URL
        let kind: String
        let bytes: Int64
        let projectPath: String
    }

    /// Directory names that are always regenerable build output.
    static let artifactNames: Set<String> = [
        "node_modules", "target", "build", "dist", ".next", ".nuxt", ".output",
        ".turbo", ".parcel-cache", ".gradle", ".dart_tool", "Pods", "DerivedData",
        ".terraform", "vendor",  // PHP/Go vendor dirs regenerate from lock files
        "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
        "cmake-build-debug", "cmake-build-release",
    ]

    /// Default developer roots, checked for existence.
    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Projects", "Developer", "dev", "code", "work", "src", "repos"]
            .map { home.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The root list the Purge page last showed, persisted so the folders
    /// picked in the panel survive relaunch. `nil` means "never saved" —
    /// the page then seeds itself from `defaultRoots()`.
    enum RootsStore {
        private static let key = "purge.roots"
        static func load() -> [URL]? {
            guard let paths = UserDefaults.standard.stringArray(forKey: key) else { return nil }
            return paths.map { URL(fileURLWithPath: $0) }
        }
        static func save(_ roots: [URL]) {
            UserDefaults.standard.set(roots.map(\.path), forKey: key)
        }
    }

    /// Roots the MCP `find_project_artifacts` tool last scanned. The two
    /// tools advertise a find → purge pipeline ("Absolute artifact directory
    /// paths from find_project_artifacts"), and `purge_artifacts` has no
    /// roots parameter of its own — its member check must cover the roots
    /// the reported artifacts came from, so find persists them here and
    /// purge unions them with `defaultRoots()`. Deliberately NOT
    /// `RootsStore`: that is the Purge page's own saved selection, and tool
    /// traffic must never rewrite GUI state.
    enum ToolRootsStore {
        private static let key = "purge.toolScanRoots"
        static func load() -> [URL]? {
            guard let paths = UserDefaults.standard.stringArray(forKey: key) else { return nil }
            return paths.map { URL(fileURLWithPath: $0) }
        }
        static func save(_ roots: [URL]) {
            UserDefaults.standard.set(roots.map(\.path), forKey: key)
        }
    }

    /// Depth-limited parallel search for artifact directories.
    static func scan(roots: [URL], maxDepth: Int = 5,
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async -> [Artifact] {
        let fm = FileManager.default
        // Collect candidate paths serially (cheap dir listing), then size in parallel.
        var candidates: [(URL, String)] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for entry in entries {
                let url = dir.appendingPathComponent(entry)
                // Symlinks are neither candidates nor descent points — same
                // rule as BatchDeleter.expand: a link inside the scan root
                // must not pull the tree it points at (possibly outside the
                // declared roots) into the candidate list, where purge would
                // delete contents the user never scanned. resourceValues
                // reads the link itself, not the target it resolves to.
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
                if artifactNames.contains(entry) {
                    candidates.append((url, entry))
                } else if !entry.hasPrefix(".") && depth < maxDepth {
                    walk(url, depth: depth + 1)
                }
            }
        }
        for root in roots {
            progress(root.path)
            walk(root, depth: 1)
        }
        progress("\(candidates.count)")

        // Sliding window of 8 (same ceiling as parallelSize's fan-out):
        // `cachedSize` walks the tree synchronously, so one unbounded task
        // per candidate parked a cooperative thread per artifact on cold
        // caches. The final bytes sort makes collection order irrelevant.
        let sizeOne = { @Sendable (url: URL, kind: String) -> Artifact? in
            // A huge target/ can take tens of seconds to stat — report which
            // candidate is being measured so the caller's UI stays alive.
            progress(url.path)
            let summary = ScanEngine.cachedSize(of: url)
            guard summary.bytes > 0 else { return nil }
            return Artifact(
                url: url,
                kind: kind,
                bytes: summary.bytes,
                projectPath: url.deletingLastPathComponent().path
            )
        }
        var next = candidates.makeIterator()
        let sized = await withTaskGroup(of: Artifact?.self) { group in
            for _ in 0..<8 {
                guard let candidate = next.next() else { break }
                group.addTask { sizeOne(candidate.0, candidate.1) }
            }
            var out: [Artifact] = []
            for await artifact in group {
                if let artifact { out.append(artifact) }
                if let candidate = next.next() {
                    group.addTask { sizeOne(candidate.0, candidate.1) }
                }
            }
            return out
        }
        return sized.sorted { $0.bytes > $1.bytes }
    }

    /// Remove artifacts permanently (regenerable output).
    static func purge(_ artifacts: [Artifact]) -> [(Artifact, String?)] {
        var results: [(Artifact, String?)] = []
        for artifact in artifacts {
            guard SafetyGuard.checkDeletable(artifact.url).allowed else {
                results.append((artifact, "blocked by safety guard"))
                continue
            }
            do {
                try FileManager.default.removeItem(at: artifact.url)
                results.append((artifact, nil))
            } catch {
                results.append((artifact, error.localizedDescription))
            }
        }
        return results
    }
}

/// Large-file finder — the report-only `large files` section of `mo clean`,
/// now also the engine behind the Large Files page (P0 in the gap analysis).
enum LargeFilesEngine {

    struct LargeFile: Identifiable {
        let id = UUID()
        let url: URL
        let bytes: Int64
    }

    /// Where the UI (and the tool) look. `wholeHome` relies on Spotlight —
    /// the `find` fallback over an entire home measured >600s, so when
    /// mdfind comes back empty we TRUST the empty result instead of walking.
    /// The engine itself runs no control query — "indexing off" is
    /// disambiguated by ScanEngine.deepScan's plist control query and the
    /// Large Files page's spotlightWorks warning. `custom` has
    /// no fixed roots: the Large Files page passes the user's folders in.
    enum Scope: CaseIterable {
        case userFolders      // Downloads / Documents / Desktop
        case wholeHome        // ~ via Spotlight
        case containers       // Containers / Caches / Application Support
        case custom           // user-picked folders

        var roots: [String] {
            switch self {
            case .userFolders: return ["~/Downloads", "~/Documents", "~/Desktop"]
            case .wholeHome: return ["~"]
            case .containers: return ["~/Library/Containers", "~/Library/Caches",
                                      "~/Library/Application Support"]
            case .custom: return []
            }
        }
    }

    /// User-added scan folders (Large Files → 自定义目录), persisted so the
    /// selection survives relaunches. Paths are absolute; the page's folder
    /// picker owns writes, the engine only receives them as arguments.
    enum CustomRoots {
        private static let key = "largeFiles.customRoots"
        static var paths: [String] {
            UserDefaults.standard.stringArray(forKey: key) ?? []
        }
        static func save(_ paths: [String]) {
            UserDefaults.standard.set(paths, forKey: key)
        }
    }

    /// Spotlight-backed search for files above `minBytes`; falls back to
    /// a bounded `find` pass when mdfind yields nothing (except for
    /// `wholeHome`, where the fallback is prohibitively slow).
    static func find(minBytes: Int64, limit: Int = 50,
                     in paths: [String] = ["~/Downloads", "~/Library/Mobile Documents",
                                           "~/Library/Containers", "~/Documents"]) async -> [LargeFile] {
        let expanded = paths.map {
            $0.hasPrefix("~") ? FileManager.default.homeDirectoryForCurrentUser.path + $0.dropFirst() : $0
        }
        // EVERY configured root gets scanned — the old version silently
        // searched only the first (Downloads) while the tool description
        // promised Downloads/Documents/iCloud.
        var files: [LargeFile] = []
        for dir in expanded {
            let script = """
            mdfind -onlyin \(shellQuote(dir)) 'kMDItemFSSize > \(minBytes)' 2>/dev/null | head -\(limit * 2)
            """
            files += parseAndStat(await runShell(script), minBytes: minBytes, limit: limit)
            if files.count >= limit { break }
        }
        if files.isEmpty {
            // Byte form ("c" suffix): the "M" suffix scales 1024² bytes
            // with sizes rounded up, so a decimal-MB count used as "NM"
            // raised the effective threshold by up to ~4.9% and silently
            // dropped everything in that band; parseAndStat's
            // >= minBytes re-filter expects byte-exact input.
            let findScript = expanded.map { dir in
                "find \(shellQuote(dir)) -type f -size +\(minBytes)c \(cachesExcludeClause(for: dir))2>/dev/null | head -\(limit)"
            }.joined(separator: "; ")
            files = parseAndStat(await runShell(findScript, timeout: fallbackWalkTimeout), minBytes: minBytes, limit: limit)
        }
        // Dedupe (overlapping roots would report the same file twice) + sort,
        // then enforce `limit` across all roots — same cross-root pass as the
        // scope-aware find below; a no-op for the disjoint default roots.
        var seen = Set<String>()
        return Array(files
            .filter { seen.insert($0.url.path).inserted }
            .sorted { $0.bytes > $1.bytes }
            .prefix(limit))
    }

    /// Scope-aware search for the Large Files page. Whole-home scans trust
    /// Spotlight and never fall back to the slow walk. `progress` reports
    /// (steps done, steps total): one step per mdfind root, plus a final
    /// completion step whether or not the find fallback runs.
    /// `customRoots` is only read for `.custom`; missing / non-directory
    /// paths are dropped so a stale saved folder can't hang the scan.
    static func find(minBytes: Int64, limit: Int = 200, scope: Scope,
                     customRoots: [String] = [],
                     progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [LargeFile] {
        let expanded = (scope == .custom ? customRoots : scope.roots)
            .map {
                $0.hasPrefix("~") ? FileManager.default.homeDirectoryForCurrentUser.path + $0.dropFirst() : $0
            }
            .filter { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                    && isDir.boolValue
            }
        // Nothing to walk (first run, or every saved folder was deleted).
        guard !expanded.isEmpty else { return [] }
        var files: [LargeFile] = []
        let totalSteps = expanded.count + (scope == .wholeHome ? 0 : 1)
        for (index, dir) in expanded.enumerated() {
            let script = """
            mdfind -onlyin \(shellQuote(dir)) 'kMDItemFSSize > \(minBytes)' 2>/dev/null | head -\(limit * 2)
            """
            files += parseAndStat(await runShell(script), minBytes: minBytes, limit: limit)
            progress?(index + 1, totalSteps)
        }
        if files.isEmpty && scope != .wholeHome {
            // Byte form ("c" suffix) — same unit mismatch as the first
            // find fallback above: "NM" counts mebibytes rounded up, a
            // decimal minBytes/1_000_000 passed as N silently hid the
            // [minBytes, minMB·1048576) band whenever Spotlight was off.
            let findScript = expanded.map { dir in
                "find \(shellQuote(dir)) -type f -size +\(minBytes)c \(cachesExcludeClause(for: dir))2>/dev/null | head -\(limit)"
            }.joined(separator: "; ")
            files = parseAndStat(await runShell(findScript, timeout: fallbackWalkTimeout), minBytes: minBytes, limit: limit)
            progress?(totalSteps, totalSteps)
        } else {
            // mdfind has results (or wholeHome trusts Spotlight) — the find
            // fallback never runs, so report the final step here or the
            // page's progress ring stops one short of full.
            progress?(totalSteps, totalSteps)
        }
        // Dedupe (nested scopes can report the same file twice) + sort,
        // then enforce `limit` across all roots — the per-root `head` caps
        // (limit*2 for mdfind, limit for the find fallback) bound raw
        // output per root, not this final set.
        var seen = Set<String>()
        return Array(files
            .filter { seen.insert($0.url.path).inserted }
            .sorted { $0.bytes > $1.bytes }
            .prefix(limit))
    }

    /// Whether Spotlight indexing works in `dir` — a control query for
    /// plists disambiguates "no big files" from "indexing off". Plists are
    /// guaranteed home-wide but NOT under an arbitrary first scan root (the
    /// caller probes roots.first = ~/Downloads or a user-picked folder,
    /// either of which may legitimately hold zero plists), so an empty
    /// root-scoped answer is ambiguous — "no plists here" vs "indexing
    /// off" — and is re-probed against the home directory (the .wholeHome
    /// branch's own probe root) before reporting the index off; only an
    /// empty home-scoped control means Spotlight is actually broken.
    static func spotlightWorks(in dir: String) async -> Bool {
        func control(_ scope: String) async -> Bool {
            // Double-quoted shell word: the query contains single quotes,
            // which cannot nest inside a single-quoted arg, and the bytes
            // must reach mdfind's argv identical to ScanEngine's proven
            // control query — no shell-escape backslashes anywhere.
            let script = "mdfind -onlyin \(shellQuote(scope)) \"(kMDItemFSName == '*.plist'c)\" 2>/dev/null | head -1"
            let output = await runShell(script)
            return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if await control(dir) { return true }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard dir != home else { return false }
        return await control(home)
    }

    private static func parseAndStat(_ output: String, minBytes: Int64, limit: Int) -> [LargeFile] {
        output.split(separator: "\n").compactMap { line -> LargeFile? in
            let path = String(line).trimmingCharacters(in: .whitespaces)
            guard path.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: path)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? NSNumber, size.int64Value >= minBytes else { return nil }
            return LargeFile(url: url, bytes: size.int64Value)
        }
    }

    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The find fallback's cache-noise exclusion. Never applied to a root
    /// that IS ~/Library/Caches or under it — Scope.containers declares
    /// that root, every path inside it contains /Library/Caches/, and the
    /// predicate would self-exclude the entire root (coverage of the scope
    /// then depended on Spotlight being on, since the mdfind path has no
    /// such filter).
    private static func cachesExcludeClause(for root: String) -> String {
        let cachesRoot = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Caches"
        let insideCaches = root == cachesRoot || root.hasPrefix(cachesRoot + "/")
        return insideCaches ? "" : "-not -path '*/Library/Caches/*' "
    }

    /// Hard ceiling for the find fallback walk. A whole-home walk measured
    /// >600s (the reason `wholeHome` never falls back), and the containers
    /// roots alone take minutes, so Spotlight's 20s contract would truncate
    /// legitimate scans — the walk gets this documented figure instead.
    private static let fallbackWalkTimeout: TimeInterval = 600

    /// Runs a shell command, returns stdout (empty on failure).
    ///
    /// The pipe is drained on a background queue WHILE waiting, and the
    /// wait itself is bounded: awaiting terminationHandler before reading
    /// would deadlock on any child whose stdout exceeds the 64KB pipe
    /// buffer — it blocks in write() forever, so it never terminates and
    /// the await never resumes (the exact hazard ScanEngine.runShell
    /// guards against, ScanEngine.swift:261-291). Spotlight queries get
    /// the same 20s contract as ScanEngine; the find fallback walk is
    /// legitimately minutes-long, so it passes a wider ceiling.
    private static func runShell(_ command: String, timeout: TimeInterval = 20) async -> String {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return "" }

        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage = Data()
            var data: Data {
                lock.lock(); defer { lock.unlock() }
                return storage
            }
            func set(_ value: Data) {
                lock.lock(); storage = value; lock.unlock()
            }
        }
        let box = OutputBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            box.set(pipe.fileHandleForReading.readDataToEndOfFile())
            drained.leave()
        }

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            proc.terminationHandler = { _ in c.resume() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard proc.isRunning else { return }
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                    guard proc.isRunning else { return }
                    // A child that ignores SIGTERM would otherwise keep the
                    // read blocked forever; closing our read end forces it
                    // to return (EPIPE/EOF).
                    try? pipe.fileHandleForReading.close()
                }
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            drained.notify(queue: .global(qos: .utility)) { c.resume() }
        }
        return String(data: box.data, encoding: .utf8) ?? ""
    }
}
