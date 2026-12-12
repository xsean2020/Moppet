import Foundation
import AppKit

/// App uninstall engine — SwiftUI cousin of `mo uninstall`:
/// enumerate apps, resolve bundle IDs, locate related files, review, trash.
enum UninstallEngine {

    struct AppEntry: Identifiable {
        let id: String          // bundle identifier or path
        let name: String
        let url: URL
        let bundleID: String?
        let bytes: Int64
        var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
    }

    struct RelatedFile: Identifiable {
        let id = UUID()
        let url: URL
        let bytes: Int64
        let kind: String     // preferences / caches / containers / support…
        let deletable: Bool  // false → needs admin or is protected
    }

    // MARK: - List installed apps

    /// Fast metadata-only listing (bundle ids + names, no sizing) — sizing is
    /// a heavy recursive walk, so it is computed off-view in `sizeApps`.
    static func listApps() -> [AppEntry] {
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            // /System/Applications stays out: the SIP volume rejects recycle,
            // so every system app row was an uninstall that can only fail.
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
        var entries: [AppEntry] = []
        for root in roots {
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for child in children where child.pathExtension == "app" {
                let bundle = Bundle(url: child)
                let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? child.deletingPathExtension().lastPathComponent
                // id = path: the same bundleID installed in two roots made
                // both rows share selection state and kill each other's data.
                entries.append(
                    AppEntry(
                        id: child.path,
                        name: name,
                        url: child,
                        bundleID: bundle?.bundleIdentifier,
                        bytes: 0
                    )
                )
            }
        }
        return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Sizes apps in an 8-wide sliding window (off the view); returns id → bytes.
    static func sizeApps(_ apps: [AppEntry],
                         progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [String: Int64] {
        // Same ceiling as OrphanResidueEngine / ScanEngine: `parallelSize`
        // itself fans out 8 per level, so an unbounded group of app walks
        // multiplied that out. Results stay keyed by app.id, so the output
        // dictionary is unchanged from the unbounded version.
        let maxInFlight = 8
        var next = apps.makeIterator()
        var launched = 0
        return await withTaskGroup(of: (String, Int64).self) { group in
            for _ in 0..<maxInFlight {
                guard let app = next.next() else { break }
                let slot = launched
                launched += 1
                group.addTask {
                    let bytes = await ScanEngine.parallelSize(of: app.url).bytes
                    await MainActor.run { progress(slot + 1, apps.count) }
                    return (app.id, bytes)
                }
            }
            var sizes: [String: Int64] = [:]
            for await (id, bytes) in group {
                sizes[id] = bytes
                if let app = next.next() {
                    let slot = launched
                    launched += 1
                    group.addTask {
                        let bytes = await ScanEngine.parallelSize(of: app.url).bytes
                        await MainActor.run { progress(slot + 1, apps.count) }
                        return (app.id, bytes)
                    }
                }
            }
            return sizes
        }
    }

    // MARK: - Related files for a bundle ID

    static func relatedFiles(appName: String, bundleID: String?) -> [RelatedFile] {
        guard let bundleID, !bundleID.isEmpty else { return [] }
        // The bundle id is whatever the app's Info.plist declares — never
        // validated by macOS. Interpolated system candidates like
        // "/Library/Caches/\(bundleID)" raw-prefix /Library/ and pass the
        // fileExists gate below (the KERNEL resolves ".."), so a hostile id
        // "../../Users/<victim>" yields "system caches (admin)" rows whose
        // resolved path lives OUTSIDE /Library — exactly what
        // removeSystemLeftovers' root rm -rf must never see. Reject ids
        // carrying ".." up front (SafetyGuard.checkDeletable step 1); such a
        // string can never name a real bundle anyway.
        guard !bundleID.contains("..") else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default
        // User-level Library data, by bundle id AND by app name.
        var candidates: [(URL, String, Bool)] = [
            (home.appendingPathComponent("Library/Preferences/\(bundleID).plist"), "preferences", true),
            (home.appendingPathComponent("Library/Caches/\(bundleID)"), "caches", true),
            (home.appendingPathComponent("Library/Caches/\(appName)"), "caches (by name)", true),
            (home.appendingPathComponent("Library/Application Support/\(bundleID)"), "app support", true),
            (home.appendingPathComponent("Library/Application Support/\(appName)"), "app support", true),
            (home.appendingPathComponent("Library/Containers/\(bundleID)"), "container", true),
            (home.appendingPathComponent("Library/Saved Application State/\(bundleID).savedState"), "saved state", true),
            (home.appendingPathComponent("Library/HTTPStorages/\(bundleID)"), "http storage", true),
            (home.appendingPathComponent("Library/WebKit/\(bundleID)"), "webkit", true),
            (home.appendingPathComponent("Library/Logs/\(bundleID)"), "logs", true),
            (home.appendingPathComponent("Library/Logs/\(appName)"), "logs (by name)", true),
            (home.appendingPathComponent("Library/Application Support/CrashReporter/\(appName)"), "crash logs", true),
            (home.appendingPathComponent("Library/LaunchAgents/\(bundleID).plist"), "launch agent", true),
        ]
        candidates.append(contentsOf: UninstallHomeData.candidates(
            appName: appName, bundleID: bundleID, home: home
        ).map { ($0, "app data (home)", true) })
        // ~/Library/Preferences/ByHost/<bundleID>.*.plist
        let byHost = home.appendingPathComponent("Library/Preferences/ByHost")
        if let entries = try? fm.contentsOfDirectory(atPath: byHost.path) {
            for entry in entries where entry.hasPrefix(bundleID + ".") {
                candidates.append((byHost.appendingPathComponent(entry), "preferences (ByHost)", true))
            }
        }
        // System-level leftovers (need admin to remove).
        candidates.append(contentsOf: [
            (URL(fileURLWithPath: "/Library/Preferences/\(bundleID).plist"), "system preferences (admin)", false),
            (URL(fileURLWithPath: "/Library/Caches/\(bundleID)"), "system caches (admin)", false),
            (URL(fileURLWithPath: "/Library/Application Support/\(bundleID)"), "system app support (admin)", false),
            (URL(fileURLWithPath: "/Library/LaunchAgents/\(bundleID).plist"), "system launch agent (admin)", false),
            // NOTE: no by-appName candidates at system scope — the removal is
            // a root `rm -rf`, and name collisions with other products under
            // /Library would destroy their data. bundleID paths only.
            (URL(fileURLWithPath: "/private/var/db/receipts/\(bundleID).plist"), "pkg receipt (report)", false),
            (URL(fileURLWithPath: "/private/var/db/receipts/\(bundleID).bom"), "pkg bom (report)", false),
        ])
        var results: [RelatedFile] = []
        // Group containers partial match (report-only; group containers are protected).
        let groupRoot = home.appendingPathComponent("Library/Group Containers")
        if let groups = try? FileManager.default.contentsOfDirectory(atPath: groupRoot.path) {
            for g in groups where g.contains(bundleID) {
                let url = groupRoot.appendingPathComponent(g)
                results.append(RelatedFile(url: url, bytes: ScanEngine.cachedSize(of: url).bytes,
                                           kind: "group container", deletable: false))
            }
        }

        for (url, kind, userLevel) in candidates {
            guard fm.fileExists(atPath: url.path) else { continue }
            let bytes = ScanEngine.cachedSize(of: url).bytes
            // A bundle-scoped preference plist IS deletable even though
            // ~/Library/Preferences is a protected category as a whole —
            // without the exemption the most common uninstall leftover was
            // a dead locked row. The shared exemption refuses a whitelist
            // hit first, so "the whitelist never relaxes" holds here too.
            let allowed = SafetyGuard.checkDeletable(url).allowed
                || isBundlePreferenceExempt(url, bundleID: bundleID)
            results.append(RelatedFile(
                url: url, bytes: bytes, kind: kind,
                deletable: userLevel && allowed))
        }
        // The by-name LaunchAgent plist and the by-content scan hit the SAME
        // file → the second recycle always failed ("failures: 1").
        var seen = Set<String>()
        results = results.filter { seen.insert($0.url.path).inserted }
        // Launch agents/daemons that reference the bundle id BY CONTENT — both
        // user-level and system-level (the usual "zombie" startup items).
        let launchRoots = [
            (home.appendingPathComponent("Library/LaunchAgents"), true),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), false),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), false),
        ]
        for (root, userLevel) in launchRoots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for entry in entries {
                let p = root.appendingPathComponent(entry)
                // Same parse idiom as LaunchItemsEngine's scan: the plist is
                // read as Data and decoded with PropertyListSerialization, so
                // BINARY plists (the format launchd itself writes) are matched
                // too — the old UTF-8 text scan silently skipped them.
                guard let data = try? Data(contentsOf: p),
                      let plist = try? PropertyListSerialization.propertyList(
                          from: data, options: [], format: nil),
                      plistReferencesBundleID(plist, bundleID) else { continue }
                // Same file as a by-name candidate above → skip, or the second
                // removeItem during uninstall would fail again.
                guard seen.insert(p.path).inserted else { continue }
                let kind = userLevel
                    ? "launch agent (references app)"
                    : (root.path.contains("Daemons") ? "system launch daemon (admin)"
                                                     : "system launch agent (admin)")
                results.append(RelatedFile(
                    url: p, bytes: 0, kind: kind,
                    deletable: userLevel && SafetyGuard.checkDeletable(p).allowed))
            }
        }
        return results
    }

    /// True when the parsed launchd plist references the bundle id ANYWHERE —
    /// Label, program path, arguments, sockets — the same "contains" semantics
    /// the old raw-text scan applied, but over the parsed plist.
    private static func plistReferencesBundleID(_ plist: Any, _ bundleID: String) -> Bool {
        switch plist {
        case let dict as [String: Any]:
            return dict.values.contains { plistReferencesBundleID($0, bundleID) }
        case let array as [Any]:
            return array.contains { plistReferencesBundleID($0, bundleID) }
        case let text as String:
            return text.contains(bundleID)
        default:
            return false
        }
    }

    // MARK: - Permission error classification

    /// The raw localizedDescription for a refused bundle delete is a generic
    /// Cocoa "you don't have permission" — users reasonably answer "but I
    /// granted Full Disk Access!". FDA is read-only; on macOS 15+ the missing
    /// grant is App Management. Translate the errno into the actionable hint,
    /// but ONLY for /Applications paths (a home-scope EPERM has nothing to do
    /// with App Management and would send the user to the wrong settings pane).
    static func friendlyRemoveReason(_ url: URL, _ error: Error) -> String {
        let ns = error as NSError
        let denied = Self.isPermissionDenied(error)
        if denied, url.path.hasPrefix("/Applications/") {
            return L("Permission denied — macOS 15+ needs the App Management permission (Full Disk Access is not enough). System Settings → Privacy & Security → App Management")
        }
        return ns.localizedDescription
    }

    /// The permission-error class an app-bundle delete fails with when the
    /// App Management TCC decision blocks it (recorded deny, or silent deny
    /// for an ad-hoc signature that changes on every rebuild).
    static func isPermissionDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        return (ns.domain == NSCocoaErrorDomain && ns.code == 513)          // NSFileWriteNoPermissionError
            || (ns.domain == NSPOSIXErrorDomain && (ns.code == 1 || ns.code == 13)) // EPERM / EACCES
            || ns.localizedDescription.lowercased().contains("permission")
    }

    /// POSIX single-quote escape — same convention as removeSystemLeftovers.
    private static func shellEscaped(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Outcome of `deleteBundleWithAdminFallback` — a plain enum because
    /// `Result` demands an `Error`-conforming failure type and a String
    /// message is all the callers need.
    enum BundleDeleteFallbackOutcome {
        case deleted
        case failed(String)
    }

    /// Admin-elevation fallback for a permission-denied bundle delete.
    ///
    /// Why this exists (M1 report, 2026-10-29): a TCC App Management prompt
    /// BLOCKS the delete syscall until answered — on a healthy machine the
    /// first `removeItem` waits, the prompt shows, Allow completes the
    /// delete. But when the TCC decision is already recorded (a past
    /// "Don't Allow") or macOS silently denies (unstable ad-hoc signature),
    /// the delete fails FAST with EPERM and no prompt ever appears — the
    /// user saw "no permission dialog" on Apple Silicon while Intel was
    /// fine. Because a pending prompt blocks instead of failing, a fast
    /// failure proves no dialog is coming, so elevating now can never stack
    /// a second dialog on top of a live TCC prompt. The AppleScript admin
    /// route pops the native password dialog deterministically (Finder
    /// behaves the same way for apps you don't own) and runs as root, which
    /// also cures root-owned bundles.
    ///
    /// GUI callers pass `true`; headless callers (smoke, stdio MCP) must
    /// keep the default `false` — `shellWithAdmin` hops through MainActor
    /// and the headless modes block the main thread (HANDOFF §6.1).
    static func deleteBundleWithAdminFallback(
        _ url: URL, originalError: Error, fallback: Bool
    ) async -> BundleDeleteFallbackOutcome {
        // Whitelist always wins (SafetyGuard's "never touch" contract): the
        // root `rm -rf` below bypasses every user-land gate, so the callers'
        // refusal is repeated here — elevation must never become the way a
        // whitelisted bundle dies anyway. Whitelist only; the FULL
        // checkDeletable stays out (/Applications is one of its hard-denied
        // prefixes yet a legitimate uninstall target).
        if SafetyGuard.isWhitelisted(url) {
            return .failed("whitelisted by user")
        }
        if fallback, isPermissionDenied(originalError) {
            do {
                _ = try await OptimizeEngine.shellWithAdmin(
                    "rm -rf \(shellEscaped(url.path))")
                if !FileManager.default.fileExists(atPath: url.path) {
                    return .deleted
                }
                return .failed("could not delete")
            } catch {
                // Cancelled password dialog or wrong password: keep the
                // actionable App Management reason so the recovery card
                // pipeline still engages.
                return .failed(friendlyRemoveReason(url, originalError))
            }
        }
        return .failed(friendlyRemoveReason(url, originalError))
    }

    /// True when a failure reason came from `friendlyRemoveReason`'s
    /// App Management path — the view uses it to surface the grant card.
    static func isAppManagementHint(_ reason: String) -> Bool {
        reason.hasPrefix("Permission denied — macOS 15+ needs the App Management permission")
    }

    /// Removes SYSTEM-level leftovers with an administrator prompt
    /// (AppleScript privileges — the GUI counterpart of mole's sudo).
    @MainActor
    static func removeSystemLeftovers(_ files: [RelatedFile],
                                      progress: ((_ done: Int, _ total: Int, _ name: String) -> Void)? = nil)
        async -> [(String, String?)] {
        var results: [(String, String?)] = []
        let total = files.count
        for (index, file) in files.enumerated() {
            let path = file.url.path
            progress?(index, total, file.url.lastPathComponent)
            // Root `rm -rf` gate — normalize like checkDeletable steps 1+2
            // BEFORE the prefix test. The kernel resolves ".." (and the
            // resolved path is what gets deleted), so the old raw-string
            // prefix match let a hostile CFBundleIdentifier's
            // "/Library/…/../../Users/…" row delete outside /Library.
            guard SafetyGuard.isNormalizedPath(
                path, within: ["/Library/", "/private/var/db/receipts/"]) else {
                results.append((path, "not a system path"))
                progress?(index + 1, total, file.url.lastPathComponent)
                continue
            }
            do {
                _ = try await OptimizeEngine.shellWithAdmin(
                    "rm -rf '\(path.replacingOccurrences(of: "'", with: "'\\''"))'")
                results.append((path, nil))
            } catch {
                results.append((path, error.localizedDescription))
            }
            progress?(index + 1, total, file.url.lastPathComponent)
        }
        return results
    }

    // MARK: - Batch uninstall (multi-select)

    struct BatchOutcome {
        /// id = AppEntry.id (the app's path) — the view removes ONLY these
        /// rows; names alone couldn't disambiguate and failed uninstalls
        /// used to ghost their rows out of the list anyway.
        var trashed: [(id: String, name: String)] = []
        var failed: [(name: String, reason: String)] = []
        var freedBytes: Int64 = 0
        /// What the run REQUESTED: every selected app's size plus every
        /// attempted related file's, INCLUDING items that failed — the same
        /// selected-sum semantics the Clean/AI paths write into
        /// CleanRecord.requestedBytes, so a run that requested more than it
        /// freed keeps that gap in the audit field instead of the field
        /// collapsing onto freedBytes.
        var requestedBytes: Int64 = 0
        /// App-data sweep (withData): how many related files went away and
        /// how many bytes they held. Zero when the sweep was not requested.
        var relatedFiles: Int = 0
        var relatedBytes: Int64 = 0
    }

    /// The ONE bundle-scoped-preferences exemption all four uninstall-side
    /// gates share (`relatedFiles` rows, `isDeletableRelated`, `uninstall`
    /// and OrphanResidueEngine.deletable). ~/Library/Preferences is a
    /// protected category as a whole, but the app's own `<bundleid>.plist` /
    /// `<bundleid>.<host>.plist` is exactly the leftover users expect an
    /// uninstall to sweep. A whitelist hit rejects FIRST — SafetyGuard's
    /// "the whitelist never relaxes" contract — so the exemption can never
    /// resurrect a path the user put on the never-touch list.
    static func isBundlePreferenceExempt(_ url: URL, bundleID: String?) -> Bool {
        guard !SafetyGuard.isWhitelisted(url) else { return false }
        guard let bundleID, !bundleID.isEmpty else { return false }
        guard url.path.hasPrefix(SafetyGuard.home.path + "/Library/Preferences/")
        else { return false }
        let name = url.lastPathComponent
        return name == "\(bundleID).plist" || name.hasPrefix(bundleID + ".")
    }

    /// A related file is removable when SafetyGuard allows it, with the ONE
    /// shared exemption above. Both the single and batch paths must agree,
    /// or the batch leaves preferences behind in silence.
    static func isDeletableRelated(_ file: RelatedFile, bundleID: String?) -> Bool {
        guard file.deletable else { return false }
        if SafetyGuard.checkDeletable(file.url).allowed { return true }
        return isBundlePreferenceExempt(file.url, bundleID: bundleID)
    }

    /// Removes several apps permanently in one pass. Related user
    /// data is only removed when `withData` is enabled and files are found.
    /// NOT @MainActor on purpose: the batch is pure async file work, and the
    /// MainActor annotation deadlocked every headless caller (smoke blocks the
    /// main thread on a semaphore, so a MainActor hop can never run).
    /// `fallback: true` (GUI only) elevates via admin password when a bundle
    /// delete is TCC-denied; headless callers must keep the default `false`.
    static func batchUninstall(apps: [AppEntry], sizes: [String: Int64],
                               withData: Bool,
                               appendRecord: Bool = true,
                               fallback: Bool = false) async -> BatchOutcome {
        var outcome = BatchOutcome()
        // Fill in any app the caller hadn't sized yet (AppEntry.bytes is 0 and
        // the dict can be incomplete mid-sizing) BEFORE recycling — once the
        // bundle is in the Trash its size can't be measured reliably.
        var effectiveSizes = sizes
        for app in apps where (effectiveSizes[app.id] ?? 0) <= 0 {
            effectiveSizes[app.id] = await ScanEngine.parallelSize(of: app.url).bytes
        }
        // Permanent delete (the user opted out of Trash). Per-app so one
        // failure doesn't abort the rest; verify the path is really gone.
        for app in apps {
            // Whitelist always wins (SafetyGuard's "never touch" contract):
            // checkDeletable can't gate this face — /Applications is one of
            // its hard-denied prefixes yet a legitimate uninstall target —
            // so the bundle loop asks the whitelist directly, the same face
            // the related-data rows already honor via isBundlePreferenceExempt.
            if SafetyGuard.isWhitelisted(app.url) {
                outcome.failed.append((app.name, "whitelisted by user"))
                continue
            }
            do {
                try await Task.detached { try FileManager.default.removeItem(at: app.url) }.value
                if !FileManager.default.fileExists(atPath: app.url.path) {
                    outcome.trashed.append((app.id, app.name))
                    outcome.freedBytes += effectiveSizes[app.id] ?? 0
                } else {
                    outcome.failed.append((app.name, "could not delete"))
                }
            } catch {
                let elevated = await deleteBundleWithAdminFallback(
                    app.url, originalError: error, fallback: fallback)
                switch elevated {
                case .deleted:
                    outcome.trashed.append((app.id, app.name))
                    outcome.freedBytes += effectiveSizes[app.id] ?? 0
                case .failed(let reason):
                    outcome.failed.append((app.name, reason))
                }
            }
        }
        var relatedItems: [(path: String, bytes: Int64)] = []
        var relatedRequestedBytes: Int64 = 0
        if withData {
            for app in apps {
                let files = relatedFiles(
                    appName: app.name, bundleID: app.bundleID)
                for file in files where Self.isDeletableRelated(file, bundleID: app.bundleID) {
                    // Requested even when the removal below fails — the user
                    // asked for this file's bytes to go.
                    relatedRequestedBytes += file.bytes
                    do {
                        try await Task.detached { try FileManager.default.removeItem(at: file.url) }.value
                        relatedItems.append((file.url.path, file.bytes))
                        outcome.relatedFiles += 1
                        outcome.relatedBytes += file.bytes
                    } catch {
                        outcome.failed.append((file.url.lastPathComponent,
                                               error.localizedDescription))
                    }
                }
            }
        }
        let relatedBytes = relatedItems.reduce(0) { $0 + $1.bytes }
        // Record ONLY apps that actually trashed, each with its real size, so
        // History's per-path rows show numbers instead of "—" and failed apps
        // no longer masquerade as successful removals.
        let appItems = outcome.trashed.map { (path: $0.id, bytes: effectiveSizes[$0.id] ?? 0) }
        // requestedBytes = the selected sum INCLUDING failed apps and failed
        // related files — CleanRecord's "requested" semantics, the same
        // convention as the Clean/AI paths and clean_orphans. freedBytes
        // stays the actual removal, so a failed app's bytes keep the
        // requested > freed gap in the audit instead of vanishing from the
        // request field.
        outcome.requestedBytes = apps.reduce(Int64(0)) { $0 + (effectiveSizes[$1.id] ?? 0) }
            + relatedRequestedBytes
        let record = CleanRecord(
            date: Date(), sectionTitles: ["Uninstall (batch)"],
            requestedBytes: outcome.requestedBytes,
            freedBytes: outcome.freedBytes + relatedBytes,
            itemCount: appItems.count + relatedItems.count,
            items: appItems.map {
                CleanRecordItem(path: $0.path, bytes: $0.bytes, mode: .permanent, success: true, error: nil)
            } + relatedItems.map {
                CleanRecordItem(path: $0.path, bytes: $0.bytes, mode: .permanent, success: true, error: nil)
            }, source: .uninstallBatch)
        // Callers that run several single-app passes (the UI's sequential
        // progress loop) pass appendRecord:false and write ONE aggregated
        // record themselves — otherwise History got a row per app.
        if appendRecord { HistoryStore.append(record) }
        return outcome
    }

    // MARK: - Uninstall (app bundle + selected related files, permanent delete)

    struct UninstallResult {
        let appTrashed: Bool
        let removedFiles: [String]
        let failed: [(String, String)]
    }

    /// Uninstalls one app plus its related files.
    ///
    /// `progress` reports (done, total, current name) over the app bundle and
    /// every related file: an app with hundreds of leftovers takes long enough
    /// that a static page reads as a hang.
    /// `fallback: true` (GUI only) elevates via admin password when the bundle
    /// delete is TCC-denied; headless callers must keep the default `false`.
    /// NOT @MainActor on purpose: the body is pure async file work, and the
    /// annotation deadlocked every headless caller (smoke and `--mcp` block
    /// the main thread on a semaphore, so a MainActor hop can never run) —
    /// same reason batchUninstall is nonisolated.
    static func uninstall(app: AppEntry, files: [RelatedFile], removeData: Bool,
                          fallback: Bool = false,
                          progress: ((_ done: Int, _ total: Int, _ name: String) -> Void)? = nil)
        async -> UninstallResult {
        var removed: [String] = []
        var failed: [(String, String)] = []
        var appOK = false
        let dataFiles = removeData ? files.filter(\.deletable) : []
        let total = 1 + dataFiles.count
        var done = 0
        progress?(done, total, app.name)

        // App bundle removal (works for user-writable /Applications subfolders and ~/Applications).
        // removed/failed carry full paths so the history audit can show exactly what happened.
        // Whitelist always wins (SafetyGuard's "never touch" contract):
        // checkDeletable can't gate this face — /Applications is one of its
        // hard-denied prefixes yet a legitimate uninstall target — so the
        // bundle removal asks the whitelist directly. Related rows below keep
        // their own per-file gates (checkDeletable / isBundlePreferenceExempt).
        if SafetyGuard.isWhitelisted(app.url) {
            failed.append((app.url.path, "whitelisted by user"))
        } else {
            do {
                // Permanent delete (the user opted out of Trash): removeItem is
                // synchronous and recursive for bundles — run it off the main
                // actor so a multi-GB app doesn't freeze the UI.
                try await Task.detached { try FileManager.default.removeItem(at: app.url) }.value
                appOK = !FileManager.default.fileExists(atPath: app.url.path)
                if appOK { removed.append(app.url.path) }
            } catch {
                let elevated = await deleteBundleWithAdminFallback(
                    app.url, originalError: error, fallback: fallback)
                switch elevated {
                case .deleted:
                    appOK = true
                    removed.append(app.url.path)
                case .failed(let reason):
                    failed.append((app.url.path, reason))
                }
            }
        }
        done += 1
        progress?(done, total, app.name)

        for file in dataFiles {
            progress?(done, total, file.url.lastPathComponent)
            // Same bundle-scoped-preferences exemption as relatedFiles and
            // the batch path — otherwise the row is deletable in the UI but
            // blocked here. The exemption refuses whitelist hits first.
            guard SafetyGuard.checkDeletable(file.url).allowed
                || isBundlePreferenceExempt(file.url, bundleID: app.bundleID) else {
                failed.append((file.url.path, "blocked by safety guard"))
                done += 1
                progress?(done, total, file.url.lastPathComponent)
                continue
            }
            do {
                try await Task.detached { try FileManager.default.removeItem(at: file.url) }.value
                removed.append(file.url.path)
            } catch {
                failed.append((file.url.path, error.localizedDescription))
            }
            done += 1
            progress?(done, total, file.url.lastPathComponent)
        }
        return UninstallResult(appTrashed: appOK, removedFiles: removed, failed: failed)
    }
}
