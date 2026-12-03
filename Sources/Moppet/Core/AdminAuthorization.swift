import Foundation
import AppKit
import Darwin

/// One-time administrator authorization for Moppet's privileged maintenance
/// commands.
///
/// Why this exists: every admin task used to run through an AppleScript
/// `with administrator privileges` prompt, so flushing DNS, purging memory or
/// rebuilding Spotlight asked for the password again and again. The user asked
/// for a single guided grant in Settings → Data & Safety.
///
/// Design constraints (deliberate, not incidental):
/// - No SMJobBless / SMAppService helper. This app ships as an ad-hoc-signed
///   SwiftPM binary; a launchd helper needs a stable code identity and would
///   add signing/notarization complexity the project explicitly avoids.
/// - No stored password. The grant installs a root-owned wrapper under
///   /Library/PrivilegedHelperTools (not a user-writable prefix) plus a
///   user-specific sudoers rule with `NOPASSWD`, so `sudo -n` works after one
///   password prompt.
/// - The wrapper is NOT a general root shell. It accepts a closed operation
///   vocabulary; paths are canonicalized and confined to system locations, and
///   every argument is validated again on the root side. A future unknown
///   admin command falls back to the AppleScript prompt rather than silently
///   widening this privileged surface.
/// - Revocable: the Settings card removes both the wrapper and the sudoers
///   drop-in; the app never keeps a credential.
enum AdminAuthorization {

    // MARK: - Paths

    static let helperPath = "/Library/PrivilegedHelperTools/moppet-admin"
    static let sudoersPath = "/etc/sudoers.d/moppet-admin"
    private static let sudoPath = "/usr/bin/sudo"

    // MARK: - Public status

    enum Status: Equatable {
        /// Wrapper + working sudoers rule are both present.
        case installed
        /// Nothing installed (the normal first-run state).
        case notInstalled
        /// Wrapper exists but the sudoers rule is missing/broken, or the
        /// wrapper is no longer root-owned. Reinstall repairs it.
        case needsRepair
    }

    /// Root-owned and not group/world writable. This check matters: a
    /// user-replaceable file under a `NOPASSWD` sudo rule would turn the
    /// helper into a local privilege-escalation hole. If the ownership check
    /// fails we refuse to execute it and the caller falls back to AppleScript.
    static var isHelperInstalled: Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helperPath),
              let attrs = try? fm.attributesOfItem(atPath: helperPath),
              let owner = attrs[.ownerAccountID] as? NSNumber,
              owner.intValue == 0,
              let permissions = attrs[.posixPermissions] as? NSNumber,
              (permissions.intValue & 0o022) == 0 else { return false }
        return true
    }

    /// Authoritative check: a no-prompt `sudo -n … probe` proves the sudoers
    /// rule itself works, not merely that files exist. The rule file is
    /// root-owned and not readable by a normal user, so its contents cannot be
    /// validated without privilege — the probe is the only honest signal.
    static func probeStatus() async -> Status {
        let fm = FileManager.default
        let helperExists = fm.fileExists(atPath: helperPath)
        let ruleExists = fm.fileExists(atPath: sudoersPath)
        // Orphaned halves are repair cases: a helper without a rule still
        // needs removal, and a rule without a helper must not be left behind.
        if !helperExists && !ruleExists { return .notInstalled }
        if !helperExists || !ruleExists { return .needsRepair }
        // A present-but-not-root-owned file is a REPAIR case, not "absent":
        // the sudoers rule may still point at it, so the Revoke path must be
        // offered (and must prompt, because `sudo -n` is unsafe there).
        guard isHelperInstalled else { return .needsRepair }
        let result = try? await runProcess(
            sudoPath, ["-n", helperPath, "probe"], timeout: 5)
        return result?.status == 0 ? .installed : .needsRepair
    }

    // MARK: - Install / uninstall

    /// Installs the wrapper and sudoers rule behind ONE administrator prompt.
    /// The caller (Settings) should explain what will be installed first.
    static func install() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("moppet-admin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(
            at: workDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: workDir) }

        let helperURL = workDir.appendingPathComponent("moppet-admin")
        let installerURL = workDir.appendingPathComponent("install.sh")
        try Data(helperScript.utf8).write(to: helperURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)

        // The installer runs as root through AppleScript. It installs the
        // wrapper first, then writes/chmods/validates the sudoers drop-in. A
        // failed visudo check removes the rule instead of leaving a broken
        // sudoers file behind.
        let installScript = """
        #!/bin/sh
        set -eu
        helper_tmp=\(shellQuote(helperURL.path))
        work_dir=\(shellQuote(workDir.path))
        user_name=\(shellQuote(currentUserName))
        helper=/Library/PrivilegedHelperTools/moppet-admin
        sudoers=/etc/sudoers.d/moppet-admin
        /bin/mkdir -p /Library/PrivilegedHelperTools
        /usr/bin/install -o root -g wheel -m 0755 "$helper_tmp" "$helper"
        umask 077
        printf '%s ALL=(root) NOPASSWD: %s\\n' "$user_name" "$helper" > "$sudoers"
        /usr/sbin/chown root:wheel "$sudoers"
        /bin/chmod 0440 "$sudoers"
        if ! /usr/sbin/visudo -cf "$sudoers" >/dev/null; then
          /bin/rm -f "$sudoers"
          echo "moppet-admin: invalid sudoers rule" >&2
          exit 1
        fi
        /bin/rm -rf "$work_dir"
        """
        try Data(installScript.utf8).write(to: installerURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installerURL.path)

        _ = try await runAppleScriptAdmin("/bin/sh \(shellQuote(installerURL.path))")

        guard await probeStatus() == .installed else {
            throw Failure.installFailed(
                "the helper was written but `sudo -n` still fails; check \(sudoersPath)")
        }
    }

    /// Removes the grant. Prefers the already-authorized helper (no prompt at
    /// all); if the rule is broken or the helper is missing, one final
    /// administrator prompt cleans up the leftovers.
    static func uninstall() async throws {
        if isHelperInstalled {
            _ = try? await run(.uninstall)
        }
        let remaining = await probeStatus()
        if isHelperInstalled || remaining != .notInstalled {
            _ = try await runAppleScriptAdmin(
                "/bin/rm -f \(shellQuote(sudoersPath)) \(shellQuote(helperPath))")
        }
        let finalStatus = await probeStatus()
        guard !isHelperInstalled, finalStatus == .notInstalled else {
            throw Failure.uninstallFailed("the helper files are still present")
        }
    }

    // MARK: - Execution

    /// Runs a whitelisted operation through `sudo -n`. No prompt, no stored
    /// credential. Callers must treat `.notAuthorized` as "fall back to the
    /// AppleScript prompt" instead of showing it as a task failure.
    static func run(_ operation: Operation) async throws -> String {
        guard isHelperInstalled else { throw Failure.helperUnavailable }
        let result: (status: Int32, output: String)
        do {
            result = try await runProcess(
                sudoPath, ["-n", helperPath] + operation.arguments,
                timeout: operation.timeout)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
        guard result.status == 0 else {
            let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            // Every wrapper-side failure is prefixed with `moppet-admin:`.
            // Anything else is sudo refusing the rule (password required,
            // user not in sudoers, etc.) — the caller should prompt instead.
            if message.contains("moppet-admin:") {
                throw Failure.failed(message)
            }
            throw Failure.notAuthorized
        }
        return result.output
    }

    // MARK: - Failure surface

    enum Failure: LocalizedError {
        case notAuthorized
        case helperUnavailable
        case failed(String)
        case cancelled
        case installFailed(String)
        case uninstallFailed(String)

        var errorDescription: String? { userMessage }

        var userMessage: String {
            switch self {
            case .notAuthorized:
                return L("Administrator authorization was not granted — the task will ask for your password.")
            case .helperUnavailable:
                return L("The helper is not installed or was modified. Use Authorize Once in Data & Safety.")
            case .failed(let detail):
                return detail
            case .cancelled:
                return L("Authorization cancelled.")
            case .installFailed(let detail):
                return String(format: L("Could not install the helper: %@"), detail)
            case .uninstallFailed(let detail):
                return String(format: L("Could not remove the helper: %@"), detail)
            }
        }
    }
}

// MARK: - Closed operation vocabulary

extension AdminAuthorization {

    /// The only operations the root wrapper will perform. Keep this list in
    /// sync with `helperScript`; an operation not representable here can never
    /// reach the privileged side.
    enum Operation: Equatable, Sendable {
        case flushDNS
        case purgeMemory
        case rebuildSpotlight
        case setDNSServers(service: String, servers: [String])
        case setAutoProxy(service: String, enabled: Bool)
        case setMTU(device: String, mtu: Int)
        case setLaunchPlistDisabled(path: String, disabled: Bool)
        case launchctlSetEnabled(domain: String, label: String, enabled: Bool)
        case launchctlBootout(domain: String, path: String)
        case removeSystemPath(path: String)
        case uninstall

        var arguments: [String] {
            switch self {
            case .flushDNS: return ["flush-dns"]
            case .purgeMemory: return ["purge"]
            case .rebuildSpotlight: return ["spotlight"]
            case .setDNSServers(let service, let servers):
                return ["dns-set", service] + servers
            case .setAutoProxy(let service, let enabled):
                return ["pac", service, enabled ? "on" : "off"]
            case .setMTU(let device, let mtu):
                return ["mtu-set", device, String(mtu)]
            case .setLaunchPlistDisabled(let path, let disabled):
                return ["plist-disabled", path, disabled ? "true" : "false"]
            case .launchctlSetEnabled(let domain, let label, let enabled):
                return [enabled ? "launchctl-enable" : "launchctl-disable", domain, label]
            case .launchctlBootout(let domain, let path):
                return ["launchctl-bootout", domain, path]
            case .removeSystemPath(let path):
                return ["remove", path]
            case .uninstall:
                return ["uninstall"]
            }
        }

        var timeout: TimeInterval {
            switch self {
            case .purgeMemory: return 120
            case .removeSystemPath: return 300
            case .uninstall: return 30
            default: return 60
            }
        }

        /// Maps the exact command strings Moppet already feeds to
        /// `OptimizeEngine.shellWithAdmin`. Returning nil is intentional: an
        /// unrecognized command is NOT sent to the helper — it keeps the old
        /// per-task AppleScript prompt, so adding a command later cannot
        /// silently expand the root wrapper's surface.
        static func parse(command: String) -> Operation? {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "dscacheutil -flushcache; killall -HUP mDNSResponder" {
                return .flushDNS
            }
            guard let words = shellWords(trimmed), !words.isEmpty else { return nil }

            // Array patterns match exact lengths, so the variable-arity
            // shapes use explicit prefix checks instead of `case [...]`.
            if words == ["purge"] { return .purgeMemory }
            if words == ["mdutil", "-E", "/"] { return .rebuildSpotlight }

            if words.count >= 4, words[0] == "networksetup",
               words[1] == "-setdnsservers" {
                return .setDNSServers(
                    service: words[2], servers: Array(words.dropFirst(3)))
            }
            if words.count == 4, words[0] == "networksetup",
               words[1] == "-setautoproxystate",
               words[3] == "on" || words[3] == "off" {
                return .setAutoProxy(
                    service: words[2], enabled: words[3] == "on")
            }
            if words.count == 4, words[0] == "networksetup",
               words[1] == "-setMTU",
               let mtu = Int(words[3]), (1...1500).contains(mtu) {
                return .setMTU(device: words[2], mtu: mtu)
            }
            if words.count == 6, words[0] == "plutil",
               words[1] == "-replace", words[2] == "Disabled",
               words[3] == "-bool", words[4] == "true" || words[4] == "false",
               isAllowedLaunchPlistPath(words[5]) {
                return .setLaunchPlistDisabled(
                    path: words[5], disabled: words[4] == "true")
            }
            if words.count == 3, words[0] == "launchctl",
               words[1] == "enable" || words[1] == "disable" {
                guard let split = words[2].range(of: "/", options: .backwards) else {
                    return nil
                }
                let domain = String(words[2][..<split.lowerBound])
                let label = String(words[2][split.upperBound...])
                guard !domain.isEmpty, !label.isEmpty else { return nil }
                return .launchctlSetEnabled(
                    domain: domain, label: label, enabled: words[1] == "enable")
            }
            if words.count == 6, words[0] == "launchctl",
               words[1] == "bootout", words[4] == "||", words[5] == "true",
               isAllowedLaunchPlistPath(words[3]) {
                // The app appends `|| true` so an already-unloaded item is
                // not an error; accept it but never pass it to launchctl.
                return .launchctlBootout(domain: words[2], path: words[3])
            }
            if words.count == 3, words[0] == "rm", words[1] == "-rf",
               isAllowedRemovalPath(words[2]) {
                return .removeSystemPath(path: words[2])
            }
            return nil
        }

        /// Prefilter on the unprivileged side. The root wrapper canonicalizes
        /// and re-checks every path; this only keeps commands aimed at user
        /// folders (e.g. a `~/Applications` bundle) on the AppleScript prompt
        /// instead of sending them to a helper that will refuse them.
        private static func isAllowedRemovalPath(_ path: String) -> Bool {
            // Deliberately narrower than /Library: the uninstall engine only
            // ever removes these leftover classes (plus /Applications for the
            // permission-denied bundle fallback). Anything else keeps the
            // AppleScript prompt instead of gaining passwordless root deletes.
            let roots = [
                "/Library/Application Support/",
                "/Library/Caches/",
                "/Library/Preferences/",
                "/Library/LaunchAgents/",
                "/Library/LaunchDaemons/",
                "/private/var/db/receipts/",
                "/Applications/",
            ]
            return roots.contains { path.hasPrefix($0) }
        }

        private static func isAllowedLaunchPlistPath(_ path: String) -> Bool {
            path.hasPrefix("/Library/LaunchAgents/")
                || path.hasPrefix("/Library/LaunchDaemons/")
        }

        /// Minimal shell-word lexer for the app's own command strings
        /// (`"double quoted"` service names, `'single quoted'` paths with the
        /// standard `'\''` apostrophe escape). This is unprivileged parsing;
        /// a malformed string returns nil and the caller keeps the AppleScript
        /// path. The root wrapper re-validates every value independently.
        static func shellWords(_ command: String) -> [String]? {
            var words: [String] = []
            var current = ""
            var inSingle = false
            var inDouble = false
            var escaped = false

            for character in command {
                if escaped {
                    current.append(character)
                    escaped = false
                    continue
                }
                if inSingle {
                    if character == "'" { inSingle = false } else { current.append(character) }
                    continue
                }
                if inDouble {
                    if character == "\\" { escaped = true }
                    else if character == "\"" { inDouble = false }
                    else { current.append(character) }
                    continue
                }
                switch character {
                case "\\":
                    escaped = true
                case "'":
                    inSingle = true
                case "\"":
                    inDouble = true
                case " ", "\t", "\n":
                    if !current.isEmpty {
                        words.append(current)
                        current = ""
                    }
                default:
                    current.append(character)
                }
            }
            guard !escaped, !inSingle, !inDouble else { return nil }
            if !current.isEmpty { words.append(current) }
            return words
        }
    }
}

// MARK: - Process / AppleScript plumbing

private extension AdminAuthorization {

    static var currentUserName: String {
        NSUserName()
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptLiteral(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            + "\""
    }

    static func runProcess(_ executable: String, _ arguments: [String],
                           timeout: TimeInterval) async throws -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        // Force C locale for sudo's own diagnostics. We do not parse them for
        // control flow (a wrapper failure carries `moppet-admin:`), but fixed
        // English keeps error text readable if it reaches the UI.
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        process.environment = environment

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let reader = Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }

        let inTime: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let ok = exited.wait(timeout: .now() + timeout) == .success
                if !ok {
                    if process.isRunning { process.terminate() }
                    if exited.wait(timeout: .now() + 2) == .timedOut {
                        let pid = process.processIdentifier
                        if pid > 0 { kill(pid, SIGKILL) }
                    }
                }
                continuation.resume(returning: ok)
            }
        }
        let output = String(data: await reader.value, encoding: .utf8) ?? ""
        guard inTime else {
            throw Failure.failed("command timed out after \(Int(timeout))s")
        }
        return (process.terminationStatus, output)
    }

    @MainActor
    static func runAppleScriptAdmin(_ command: String) throws -> String {
        let source = "do shell script \(appleScriptLiteral(command)) with administrator privileges"
        var error: NSDictionary?
        let output = NSAppleScript(source: source)?
            .executeAndReturnError(&error).stringValue ?? ""
        if let error {
            let number = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            let message = error[NSAppleScript.errorMessage] as? String
                ?? "administrator authorization failed"
            if number == -128 { throw Failure.cancelled }
            throw Failure.failed(message)
        }
        return output
    }
}

// MARK: - The installed wrapper

extension AdminAuthorization {

    /// The root-owned script installed at `helperPath` and allowlisted by the
    /// sudoers drop-in. Every branch re-validates its inputs; `fail` prefixes
    /// `moppet-admin:` so the client can distinguish a real command failure
    /// from sudo refusing the rule.
    static let helperScript = #"""
    #!/bin/sh
    # moppet-admin — limited privileged helper installed by Moppet.
    # This is NOT a general root shell: only the operations below are accepted.
    set -eu
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH

    SELF=/Library/PrivilegedHelperTools/moppet-admin
    SUDOERS=/etc/sudoers.d/moppet-admin

    fail() {
      echo "moppet-admin: $*" >&2
      exit 1
    }

    need_arg() {
      [ -n "${1:-}" ] || fail "missing argument"
    }

    # Canonicalize the PARENT of the final component and keep the final
    # component as a name. This removes `..` and symlinked parents, while
    # leaving a final symlink itself as the deletion target (rm removes the
    # link, not what it points at).
    canonical_path() {
      raw=${1:-}
      need_arg "$raw"
      case "$raw" in
        /*) ;;
        *) fail "path must be absolute" ;;
      esac
      while [ "${raw%/}" != "$raw" ]; do raw=${raw%/}; done
      case "$raw" in
        ""|"/") fail "path resolves to root" ;;
      esac
      parent=$(/usr/bin/dirname "$raw") || fail "cannot read parent path"
      base=$(/usr/bin/basename "$raw") || fail "cannot read final path component"
      case "$base" in
        ""|"."|"..") fail "invalid final path component" ;;
      esac
      resolved=$(cd "$parent" 2>/dev/null && pwd -P) || fail "parent does not exist"
      case "$resolved" in
        "/") printf '/%s\n' "$base" ;;
        *) printf '%s/%s\n' "$resolved" "$base" ;;
      esac
    }

    require_under() {
      path=$(canonical_path "$1") || exit 1
      shift
      for prefix in "$@"; do
        case "$path" in
          "$prefix"/*) printf '%s\n' "$path"; return 0 ;;
        esac
      done
      fail "path outside allowed roots: $path"
    }

    valid_domain() {
      case "${1:-}" in
        system) return 0 ;;
        gui/[0-9]*) ;;
        *) return 1 ;;
      esac
      uid=${1#gui/}
      case "$uid" in
        ""|*[!0-9]*) return 1 ;;
      esac
      return 0
    }

    cmd=${1:-}
    [ -n "$cmd" ] || fail "missing operation"
    shift || true

    case "$cmd" in
      probe)
        exit 0
        ;;
      flush-dns)
        /usr/bin/dscacheutil -flushcache || fail "dscacheutil failed"
        /usr/bin/killall -HUP mDNSResponder || fail "killall mDNSResponder failed"
        ;;
      purge)
        /usr/sbin/purge || fail "purge failed"
        ;;
      spotlight)
        /usr/sbin/mdutil -E / || fail "mdutil failed"
        ;;
      dns-set)
        service=${1:-}
        need_arg "$service"
        shift || true
        [ "$#" -ge 1 ] || fail "dns-set needs at least one server"
        for server in "$@"; do
          printf '%s' "$server" | /usr/bin/grep -Eq '^([0-9A-Fa-f:.]+|Empty)$' \
            || fail "invalid DNS server: $server"
        done
        /usr/sbin/networksetup -setdnsservers "$service" "$@" || fail "networksetup DNS failed"
        ;;
      pac)
        service=${1:-}
        state=${2:-}
        need_arg "$service"
        case "$state" in
          on|off) ;;
          *) fail "pac state must be on or off" ;;
        esac
        /usr/sbin/networksetup -setautoproxystate "$service" "$state" \
          || fail "networksetup PAC failed"
        ;;
      mtu-set)
        device=${1:-}
        mtu=${2:-}
        need_arg "$device"
        need_arg "$mtu"
        case "$mtu" in
          *[!0-9]*) fail "MTU must be numeric" ;;
        esac
        [ "$mtu" -ge 1 ] && [ "$mtu" -le 1500 ] || fail "MTU out of range"
        /usr/sbin/networksetup -setMTU "$device" "$mtu" || fail "networksetup MTU failed"
        ;;
      plist-disabled)
        path=${1:-}
        state=${2:-}
        need_arg "$path"
        case "$state" in
          true|false) ;;
          *) fail "state must be true or false" ;;
        esac
        safe=$(require_under "$path" /Library/LaunchAgents /Library/LaunchDaemons) || exit 1
        /usr/bin/plutil -replace Disabled -bool "$state" "$safe" \
          || fail "plutil failed: $safe"
        ;;
      launchctl-enable|launchctl-disable)
        domain=${1:-}
        label=${2:-}
        need_arg "$domain"
        need_arg "$label"
        valid_domain "$domain" || fail "invalid launchd domain: $domain"
        case "$label" in
          ""|*[!A-Za-z0-9._-]*) fail "invalid launchd label: $label" ;;
        esac
        if [ "$cmd" = "launchctl-enable" ]; then
          /bin/launchctl enable "$domain/$label" || fail "launchctl enable failed"
        else
          /bin/launchctl disable "$domain/$label" || fail "launchctl disable failed"
        fi
        ;;
      launchctl-bootout)
        domain=${1:-}
        path=${2:-}
        need_arg "$domain"
        need_arg "$path"
        valid_domain "$domain" || fail "invalid launchd domain: $domain"
        safe=$(require_under "$path" /Library/LaunchAgents /Library/LaunchDaemons) || exit 1
        # `|| true` mirrors the app's original command: bootout legitimately
        # fails when the item is not currently loaded.
        /bin/launchctl bootout "$domain" "$safe" || true
        ;;
      remove)
        path=${1:-}
        need_arg "$path"
        safe=$(require_under "$path" \
          "/Library/Application Support" /Library/Caches /Library/Preferences \
          /Library/LaunchAgents /Library/LaunchDaemons \
          /private/var/db/receipts /Applications) || exit 1
        /bin/rm -rf "$safe" || fail "rm failed: $safe"
        ;;
      uninstall)
        /bin/rm -f "$SUDOERS" || fail "cannot remove sudoers rule"
        /bin/rm -f "$SELF" || fail "cannot remove helper"
        ;;
      *)
        fail "unknown operation: $cmd"
        ;;
    esac
    """#
}