import Foundation

/// Per-user LaunchAgent bootstrap/bootout, shared by the scheduler and the
/// network checkup agent.
enum Launchd {
    static func bootout(_ label: String) async {
        _ = try? await OptimizeEngine.shell(
            "launchctl bootout gui/\(getuid())/\(label) 2>/dev/null || true")
    }

    static func bootstrap(_ label: String, plistURL: URL) async throws {
        do {
            _ = try await OptimizeEngine.shell(
                "launchctl bootstrap gui/\(getuid()) '\(plistURL.path)'")
        } catch {
            // Name the operation on every failure path. A posix_spawn failure
            // (the --smoke probes force it with RLIMIT_NPROC=0; fork pressure
            // can produce it in production) surfaces as a bare errno error —
            // "The operation couldn't be completed. Resource temporarily
            // unavailable" — that neither names launchctl nor bootstrap, and a
            // launchctl exit-nonzero carries only "exit N: <output>". Callers
            // (Scheduler.install / NetworkCheckup.install catches and the
            // Settings UI) must be able to tell WHAT failed, so both shapes
            // reach them as bootstrap failures; the underlying text is kept
            // so no diagnostic is lost.
            throw NSError(domain: "Launchd", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                            "launchctl bootstrap \(label) failed: \(error.localizedDescription)"])
        }
    }

    static func xmlEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}