import Foundation
import AppKit

/// System maintenance tasks — SwiftUI cousin of `mo optimize`.
/// Tasks that need root run through an AppleScript administrator prompt
/// (the GUI equivalent of mole's per-operation sudo).
enum OptimizeEngine {

    struct OptimizeTask: Identifiable {
        let id: String
        let title: String
        let detail: String
        let category: String
        let requiresAdmin: Bool
        let run: () async throws -> String
    }

    /// Runs a shell command and requires exit 0 — a failing killall/defaults
    /// used to be reported as "✓ success" anyway. (The admin variant is
    /// shellWithAdmin; there is no admin parameter here.)
    ///
    /// `timeout` bounds the whole command: `tmutil listlocalsnapshots` was
    /// observed hanging FOREVER (TCC context) with no child exit and an
    /// open stdout pipe, which wedged the Space Hogs page and its MCP tool
    /// indefinitely. On timeout the child is terminated and an error thrown
    /// — callers degrade to "unavailable" instead of waiting forever. The
    /// pipe reader may stay blocked if a grandchild inherited stdout; that
    /// bounded leak is preferable to a wedged caller, so the throw path
    /// deliberately does NOT await it.
    @discardableResult
    static func shell(_ command: String, timeout: TimeInterval = 60) async throws -> String {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        proc.standardOutput = pipe
        proc.standardError = pipe
        // Install the handler BEFORE run(): an instant child (echo) can be
        // reaped before a post-run installation lands, which used to hang
        // the fast path until the timeout fired.
        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }
        try proc.run()
        // Drain concurrently: reading only after exit deadlocks once the
        // child fills the ~64KB pipe buffer.
        let reader = Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }

        // Bounded wait on a GCD thread — DispatchSemaphore.wait is
        // unavailable in async contexts (Swift 6 hard error).
        let exitedInTime: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async {
                let inTime = exited.wait(timeout: .now() + timeout) == .success
                if !inTime {
                    if proc.isRunning { proc.terminate() }
                    if exited.wait(timeout: .now() + 3) == .timedOut,
                       let pid = proc.processIdentifier as Int32?,
                       pid > 0 {
                        kill(pid, SIGKILL)
                    }
                }
                cont.resume(returning: inTime)
            }
        }
        guard exitedInTime else {
            throw NSError(domain: "shell", code: Int(Int32.max - 1),
                          userInfo: [NSLocalizedDescriptionKey:
                            "command timed out after \(Int(timeout))s: \(command.prefix(80))"])
        }
        let output = String(data: await reader.value, encoding: .utf8) ?? ""
        guard proc.terminationStatus == 0 else {
            throw NSError(domain: "shell", code: Int(proc.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey:
                            "exit \(proc.terminationStatus): \(output.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).prefix(200))"])
        }
        return output
    }

    /// NONISOLATED on purpose: `catalog` is a static let whose closures call
    /// this. When the function was @MainActor, every closure inherited that
    /// isolation, which made the static initializer main-actor-isolated
    /// ("main actor-isolated default value in a nonisolated context" — a
    /// warning in Swift 5 and a hard ERROR in Swift 6 language mode).
    /// NSAppleScript itself still runs on the main thread via MainActor.run.
    ///
    /// Free first, prompt only as a fallback: once the user grants the
    /// one-time helper in Settings → Data & Safety, known admin commands run
    /// through `AdminAuthorization` with `sudo -n` and never show a password
    /// dialog. If the helper is absent, broken, or the command is not in the
    /// closed operation vocabulary, this falls back to the original AppleScript
    /// prompt — so every existing call site keeps its exact behavior and a new
    /// command can never silently widen the privileged helper.
    static func shellWithAdmin(_ command: String) async throws -> String {
        if AdminAuthorization.isHelperInstalled,
           let operation = AdminAuthorization.Operation.parse(command: command) {
            do {
                return try await AdminAuthorization.run(operation)
            } catch let failure as AdminAuthorization.Failure {
                switch failure {
                case .notAuthorized, .helperUnavailable:
                    // Grant revoked / rule broken: ask once through the old
                    // path instead of turning a missing grant into a task
                    // failure.
                    break
                case .failed, .cancelled, .installFailed, .uninstallFailed:
                    throw failure
                }
            }
        }
        return try await appleScriptAdmin(command)
    }

    /// The original per-operation AppleScript elevation. Kept as the
    /// compatibility path for first-run/uninstalled users and for commands the
    /// limited helper deliberately does not cover.
    private static func appleScriptAdmin(_ command: String) async throws -> String {
        try await MainActor.run {
            let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let script = "do shell script \"\(escaped)\" with administrator privileges"
            var error: NSDictionary?
            let output = NSAppleScript(source: script)?.executeAndReturnError(&error)
                .stringValue ?? ""
            if let error {
                throw NSError(domain: "admin", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: error[NSAppleScript.errorMessage] as? String ?? "administrator authorization failed"])
            }
            return output
        }
    }

    static let catalog: [OptimizeTask] = [
        OptimizeTask(
            id: "finder-restart",
            title: L("Restart Finder"),
            detail: L("Clears Finder cache & fixes UI glitches"),
            category: L("Finder"), requiresAdmin: false
        ) {
            try await shell("killall Finder")
            return "Finder restarted"
        },
        OptimizeTask(
            id: "dock-restart",
            title: L("Restart Dock"),
            detail: L("Refreshes Dock cache"),
            category: L("Finder"), requiresAdmin: false
        ) {
            try await shell("killall Dock")
            return "Dock restarted"
        },
        OptimizeTask(
            id: "dns-flush",
            title: L("Flush DNS Cache"),
            detail: L("dscacheutil + killall -HUP mDNSResponder"),
            category: L("Network"), requiresAdmin: true
        ) {
            _ = try await shellWithAdmin("dscacheutil -flushcache; killall -HUP mDNSResponder")
            return "DNS cache flushed"
        },
        OptimizeTask(
            id: "spotlight-reindex",
            title: L("Rebuild Spotlight Index"),
            detail: L("Reindexes the boot volume"),
            category: L("Spotlight"), requiresAdmin: true
        ) {
            _ = try await shellWithAdmin("mdutil -E /")
            return "Spotlight reindex requested"
        },
        OptimizeTask(
            id: "purge-memory",
            title: L("Purge Disk Cache"),
            detail: L("Asks the kernel to drop clean pages (sudo purge)"),
            category: L("Memory"), requiresAdmin: true
        ) {
            _ = try await shellWithAdmin("purge")
            return "Purge completed"
        },
        OptimizeTask(
            id: "ds-store-network",
            title: L("Disable .DS_Store on Network Volumes"),
            detail: L("defaults write DesktopServices"),
            category: L("Finder"), requiresAdmin: false
        ) {
            try await shell("defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true")
            return "Setting enabled"
        },
        OptimizeTask(
            id: "saved-state-cleanup",
            title: L("Remove Stale Saved State (30d+)"),
            detail: L("Deletes app resume state older than 30 days"),
            category: L("Maintenance"), requiresAdmin: false
        ) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let root = home.appendingPathComponent("Library/Saved Application State")
            let fm = FileManager.default
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else {
                return "No saved state directory"
            }
            var removed = 0
            let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
            for entry in entries {
                let url = root.appendingPathComponent(entry)
                guard SafetyGuard.checkDeletable(url).allowed,
                      let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let modified = attrs[.modificationDate] as? Date,
                      modified < cutoff else { continue }
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
            return "Removed \(removed) stale saved-state folders"
        },
        OptimizeTask(
            id: "health-diagnostics",
            title: L("Health Report"),
            detail: L("Disk + memory + uptime summary"),
            category: L("Diagnostics"), requiresAdmin: false
        ) {
            let disk = DiskInfo.snapshot()
            let mem = SystemStatus.memory
            let uptime = SystemStatus.uptimeFormatted
            return """
            Uptime: \(uptime)
            Disk: \(disk.usedBytes.bytesFormatted) used / \(disk.totalBytes.bytesFormatted) (\(disk.freeBytes.bytesFormatted) free)
            Memory: \(mem.usedBytes.bytesFormatted) used of \(mem.totalBytes.bytesFormatted)
            """
        },
    ]

    /// NOT @MainActor on purpose: `Moppet --mcp` (stdio) blocks the main
    /// thread in readLinesHandler's semaphore until EOF, so a MainActor hop
    /// can never run and every run_optimize call would hang the whole
    /// connection — the same reason batchUninstall is nonisolated
    /// (UninstallEngine). The catalog closures only call nonisolated
    /// helpers; shellWithAdmin wraps its own MainActor.run around the
    /// NSAppleScript admin prompt.
    static func run(taskID: String) async throws -> String {
        guard let task = catalog.first(where: { $0.id == taskID }) else {
            throw NSError(domain: "optimize", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown task \(taskID)"])
        }
        PetBus.shared.setState(.cleaning)
        defer { PetBus.shared.settle() }
        return try await task.run()
    }
}
