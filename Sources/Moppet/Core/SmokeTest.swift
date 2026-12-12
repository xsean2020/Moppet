import Foundation
import AppKit
import SwiftUI
import Pet

/// Headless self-test invoked with `Moppet --smoke`.
/// Exercises the safety layer and scan engine against the real filesystem
/// without deleting anything.
enum SmokeTest {

    static func run() -> Never {
        var failures = 0

        func expect(_ name: String, _ condition: Bool, _ detail: String = "") {
            let mark = condition ? "✓" : "✗"
            print("\(mark) \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !condition { failures += 1 }
        }

        // Bug probes (bug-hunt round 2): a regression whose failure mode is
        // a runtime trap (Swift fatal error → SIGILL, exit 132) cannot be
        // asserted in-process — the trap would kill THIS smoke run before
        // the summary ever prints. When MOPPET_SMOKE_BUGPROBE is set, this
        // process IS the probe child: run the one crashing call and exit 0
        // only if it survived. The parent spawns itself with the variable
        // set and asserts a clean exit (see bugProbeSurvived / the bug_
        // regressions section below).
        if let probe = ProcessInfo.processInfo.environment["MOPPET_SMOKE_BUGPROBE"] {
            runBugProbe(probe)
        }

        let home = SafetyGuard.home

        // MARK: Localization table (duplicate-key trap canary)

        // A duplicate key in the zh dictionary literal traps on first init;
        // forcing it here fails the suite instead of crashing the GUI.
        expect("L10n zh table sane (no duplicate keys, known mappings)", L10n.selfCheck())

        // MARK: Theme contrast (WCAG AA on the chat bubble pairs)

        // The user bubble flips its fill and text together: light is white text
        // on primary600, dark is a deep blue on the light primary600. Both are
        // small-body text, so both must clear 4.5:1.
        expect("contrast: user bubble light — #FFFFFF on #2563EB ≥ 4.5",
               AiriContrast.passesAA("#FFFFFF", on: "#2563EB"),
               String(format: "%.2f:1",
                      AiriContrast.contrastRatio("#FFFFFF", on: "#2563EB") ?? 0))
        expect("contrast: user bubble dark — #1E3A8A on #93C5FD ≥ 4.5",
               AiriContrast.passesAA("#1E3A8A", on: "#93C5FD"),
               String(format: "%.2f:1",
                      AiriContrast.contrastRatio("#1E3A8A", on: "#93C5FD") ?? 0))
        expect("contrast: unparseable hex is rejected",
               AiriContrast.contrastRatio("#xyz", on: "#FFFFFF") == nil)

        // MARK: Pet-shot pixel analysis (synthetic, no window/permission)

        do {
            func canvas(_ rect: CGRect?) -> CGImage? {
                let size = 200
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(
                        data: nil, width: size, height: size,
                        bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                context.clear(CGRect(x: 0, y: 0, width: size, height: size))
                if let rect {
                    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
                    context.fill(rect)
                }
                return context.makeImage()
            }

            let centered = canvas(CGRect(x: 60, y: 40, width: 80, height: 120))
                .flatMap { PetShotAnalysis.analyze($0, edge: 4) }
            expect("pet-shot: a centered model has no opaque edge pixels",
                   centered?.edgeOpaquePixels == 0,
                   "\(centered?.edgeOpaquePixels ?? -1)")
            expect("pet-shot: a centered model's bbox fraction is plausible",
                   (centered?.bboxFraction ?? 0) > 0.10
                       && (centered?.bboxFraction ?? 0) < 0.90,
                   String(format: "%.3f", centered?.bboxFraction ?? 0))

            let fullBleed = canvas(CGRect(x: 0, y: 0, width: 200, height: 200))
                .flatMap { PetShotAnalysis.analyze($0, edge: 4) }
            expect("pet-shot: a full-bleed image trips the edge check",
                   (fullBleed?.edgeOpaquePixels ?? 0) > 0,
                   "\(fullBleed?.edgeOpaquePixels ?? -1)")
            expect("pet-shot: a full-bleed image reports all four sides",
                   (fullBleed?.edgeTop ?? 0) > 0
                       && (fullBleed?.edgeBottom ?? 0) > 0
                       && (fullBleed?.edgeLeft ?? 0) > 0
                       && (fullBleed?.edgeRight ?? 0) > 0)

            let topEdge = canvas(CGRect(x: 85, y: 180, width: 30, height: 20))
                .flatMap { PetShotAnalysis.analyze($0, edge: 4) }
            expect("pet-shot: a top-edge rect reports only the top side",
                   (topEdge?.edgeTop ?? 0) > 0
                       && (topEdge?.edgeBottom ?? 1) == 0
                       && (topEdge?.edgeLeft ?? 1) == 0
                       && (topEdge?.edgeRight ?? 1) == 0,
                   "T\(topEdge?.edgeTop ?? -1)/B\(topEdge?.edgeBottom ?? -1)"
                       + "/L\(topEdge?.edgeLeft ?? -1)/R\(topEdge?.edgeRight ?? -1)")

            let blank = canvas(nil).flatMap { PetShotAnalysis.analyze($0, edge: 4) }
            expect("pet-shot: a blank canvas is detected", blank?.isBlank == true)
        }

        // MARK: Chat bubble width (one token, no bare literals)

        do {
            let assistantSources = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()   // Core
                .deletingLastPathComponent()   // Sources/Moppet
                .appendingPathComponent("Views/Assistant")
            var literalFiles: [String] = []
            if let files = try? FileManager.default.contentsOfDirectory(
                at: assistantSources, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "swift" {
                    if let text = try? String(contentsOf: file, encoding: .utf8),
                       text.contains("maxWidth: 640") {
                        literalFiles.append(file.lastPathComponent)
                    }
                }
            }
            expect("bubble width: the shared token is 640pt", Airi.bubbleMaxWidth == 640,
                   "\(Airi.bubbleMaxWidth)")
            expect("bubble width: no bare `maxWidth: 640` literal remains",
                   literalFiles.isEmpty, literalFiles.joined(separator: ", "))
        }

        // MARK: Consecutive assistant messages (header suppression boundaries)

        do {
            let items: [BrainResponseItem] = [
                .message(role: "user", content: "q"),
                .message(role: "assistant", content: "a1"),
                .message(role: "assistant", content: "a2"),
                .functionCall(callID: "c1", name: "shell", arguments: "{}"),
                .message(role: "assistant", content: "a3"),
            ]
            expect("consecutive: index 0 has no predecessor",
                   !AssistantView.isConsecutiveAssistantMessage(at: 0, in: items))
            expect("consecutive: index == items.count is out of range",
                   !AssistantView.isConsecutiveAssistantMessage(at: items.count, in: items))
            expect("consecutive: a user message breaks the run",
                   !AssistantView.isConsecutiveAssistantMessage(at: 1, in: items))
            expect("consecutive: an assistant message continues the run",
                   AssistantView.isConsecutiveAssistantMessage(at: 2, in: items))
            expect("consecutive: an activity group breaks the run",
                   !AssistantView.isConsecutiveAssistantMessage(at: 4, in: items))
        }

        // MARK: Reasoning note anchors (delete a middle item, keep the position)

        do {
            // Note produced after a1, when the history was [u0, u1, a1].
            let a1 = BrainResponseItem.message(role: "assistant", content: "第一轮")
            let q2 = BrainResponseItem.message(role: "user", content: "第二问")
            let a2 = BrainResponseItem.message(role: "assistant", content: "第二轮")
            // Drop the middle u1: every index after it shifts down one.
            let afterDelete = [
                BrainResponseItem.message(role: "user", content: "开场"),
                a1, q2, a2,
            ]
            let anchor = AssistantTranscriptProjector.anchorHash(for: a1)
            let note = BrainReasoningNote(afterIndex: 3, text: "思考",
                                          anchorBefore: anchor)
            let resolved = BrainAgent.resolvedInsertIndex(for: note, in: afterDelete)
            let legacyIndex = min(max(note.afterIndex, 0), afterDelete.count)
            expect("reasoning anchor: resolves right after the anchored item", resolved == 2,
                   "\(resolved)")
            expect("reasoning anchor: control — old afterIndex drifts past q2",
                   legacyIndex == 3 && resolved != legacyIndex,
                   "old=\(legacyIndex) new=\(resolved)")

            let legacyNote = BrainReasoningNote(afterIndex: 3, text: "旧笔记")
            expect("reasoning anchor: notes without an anchor keep the old clamp",
                   BrainAgent.resolvedInsertIndex(for: legacyNote, in: afterDelete) == 3)
            let missing = BrainReasoningNote(afterIndex: 3, text: "锚点被删",
                                             anchorBefore: "0000000000000000")
            expect("reasoning anchor: a missing anchor falls back to the clamp",
                   BrainAgent.resolvedInsertIndex(for: missing, in: afterDelete) == 3)
        }

        // MARK: Bone ownership (spring bones vs procedural rotation writers)

        do {
            let procedural: [String: BoneOwnership] = [
                "Spine": .skeletal,
                "Wing_A1_l": .procedural(owner: "wingFold"),
                "Wing_A2_l": .procedural(owner: "wingFold"),
            ]
            let clean = [
                BoneOwnershipAudit.SpringGroup(name: "Hair",
                                               nodeNames: ["HairBack_A1", "HairBangs_A1"]),
                BoneOwnershipAudit.SpringGroup(name: "Skirt",
                                               nodeNames: ["Skirt_A1"]),
            ]
            expect("bone ownership: intended spring/procedural sets do not overlap",
                   BoneOwnershipAudit.overlaps(springGroups: clean, procedural: procedural).isEmpty)
            let leaked = [
                BoneOwnershipAudit.SpringGroup(name: "Skirt_Wing",
                                               nodeNames: ["Skirt_A1", "Wing_A1_l"]),
            ]
            expect("bone ownership: a wing left in a spring group is reported",
                   BoneOwnershipAudit.overlaps(springGroups: leaked,
                                               procedural: procedural) == ["Wing_A1_l"])
            expect("bone ownership: release fallback drops only the conflicting wings",
                   BoneOwnershipAudit.nonConflicting(
                       proceduralNames: ["Wing_A1_l", "Wing_A1_r", "Wing_A2_l", "Wing_A2_r"],
                       conflicts: ["Wing_A1_l", "Wing_A1_r"])
                       == ["Wing_A2_l", "Wing_A2_r"])

            // The fixture above proves the predicate; this reads the SHIPPED
            // asset through the same parser the engine uses, so a regression
            // (Wing back in a spring group) fails CI even when no GPU/model
            // load happens.
            let zome = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()   // Core
                .deletingLastPathComponent()   // Sources/Moppet
                .appendingPathComponent("Pet/Resources/Zome.vrm")
            do {
                let groups = try BoneOwnershipAudit.springGroups(at: zome)
                let springNames = Set(groups.flatMap(\.nodeNames))
                let wingNames: Set<String> = [
                    "Wing_A1_l", "Wing_A1_r", "Wing_A2_l", "Wing_A2_r",
                    "Wing_A3_l", "Wing_A3_r",
                ]
                expect("bone ownership: real Zome.vrm parses into spring groups",
                       !groups.isEmpty, "\(groups.count) groups")
                expect("bone ownership: real Zome.vrm keeps every Wing node out of spring groups",
                       wingNames.isDisjoint(with: springNames),
                       springNames.intersection(wingNames).sorted().joined(separator: ", "))
            } catch {
                expect("bone ownership: real Zome.vrm parses into spring groups",
                       false, "\(error)")
            }
        }

        // MARK: One-time administrator helper (closed command vocabulary)

        // The wrapper is a root-owned file under a NOPASSWD sudo rule, so the
        // app-side parser is the first gate: every command Moppet already
        // sends to shellWithAdmin must map to exactly one whitelisted
        // operation, and anything else must fall back to the AppleScript
        // prompt rather than reaching the privileged side.
        do {
            func parse(_ command: String) -> AdminAuthorization.Operation? {
                AdminAuthorization.Operation.parse(command: command)
            }

            expect("admin helper: flush DNS maps to one fixed operation",
                   parse("dscacheutil -flushcache; killall -HUP mDNSResponder") == .flushDNS)
            expect("admin helper: purge maps to purgeMemory",
                   parse("purge") == .purgeMemory)
            expect("admin helper: Spotlight maps to rebuildSpotlight",
                   parse("mdutil -E /") == .rebuildSpotlight)
            expect("admin helper: DNS servers keep the service and list",
                   parse("networksetup -setdnsservers \"Wi-Fi\" 1.1.1.1 8.8.8.8")
                       == .setDNSServers(service: "Wi-Fi", servers: ["1.1.1.1", "8.8.8.8"]))
            expect("admin helper: DNS restore to DHCP keeps Empty",
                   parse("networksetup -setdnsservers \"USB 10/100/1000 LAN\" Empty")
                       == .setDNSServers(service: "USB 10/100/1000 LAN", servers: ["Empty"]))
            expect("admin helper: PAC off keeps the service",
                   parse("networksetup -setautoproxystate \"Wi-Fi\" off")
                       == .setAutoProxy(service: "Wi-Fi", enabled: false))
            expect("admin helper: MTU keeps device and value",
                   parse("networksetup -setMTU en0 1400") == .setMTU(device: "en0", mtu: 1400))
            expect("admin helper: MTU outside 1…1500 is not sent to the helper",
                   parse("networksetup -setMTU en0 9000") == nil)

            let plistPath = "/Library/LaunchAgents/com.example.o'brien.plist"
            let quotedPlist = "'" + plistPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
            expect("admin helper: a quoted plist path with an apostrophe round-trips",
                   parse("plutil -replace Disabled -bool true \(quotedPlist)")
                       == .setLaunchPlistDisabled(path: plistPath, disabled: true))
            expect("admin helper: launchctl enable keeps the gui/uid domain",
                   parse("launchctl enable gui/501/com.example.agent")
                       == .launchctlSetEnabled(domain: "gui/501", label: "com.example.agent", enabled: true))
            expect("admin helper: launchctl bootout accepts the app's `|| true` suffix",
                   parse("launchctl bootout system '/Library/LaunchDaemons/com.example.daemon.plist' || true")
                       == .launchctlBootout(domain: "system", path: "/Library/LaunchDaemons/com.example.daemon.plist"))
            expect("admin helper: system-leftover removal is allowed",
                   parse("rm -rf '/Library/Application Support/com.example'")
                       == .removeSystemPath(path: "/Library/Application Support/com.example"))
            expect("admin helper: an app bundle under /Applications is allowed",
                   parse("rm -rf '/Applications/Example.app'")
                       == .removeSystemPath(path: "/Applications/Example.app"))
            expect("admin helper: a user-folder removal falls back to the password prompt",
                   parse("rm -rf '/Users/x/Applications/Example.app'") == nil)
            expect("admin helper: arbitrary shell is not accepted",
                   parse("defaults write com.example.key value") == nil)
            expect("admin helper: chained shell is not accepted",
                   parse("ls; rm -rf /") == nil)
        }

        // `sh -n` catches a syntax error in the installed wrapper without
        // running it or touching sudoers. The script is embedded in the app,
        // so a typo would otherwise only appear on the user's first grant.
        do {
            let scriptURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-admin-smoke-\(UUID().uuidString).sh")
            let wrote = (try? AdminAuthorization.helperScript.write(
                to: scriptURL, atomically: true, encoding: .utf8)) != nil
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n", scriptURL.path]
            process.standardOutput = pipe
            process.standardError = pipe
            let started = (try? process.run()) != nil
            if started { process.waitUntilExit() }
            let detail = String(
                data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            try? FileManager.default.removeItem(at: scriptURL)
            expect("admin helper: embedded wrapper is valid POSIX sh",
                   wrote && started && process.terminationStatus == 0,
                   detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // MARK: Pet bubble (never blank)

        // The bubble is the quick bar's only surface, so a blank message used
        // to render an EMPTY card (model returned nothing, error with no
        // detail). Every path must publish text or an explicit hint.
        do {
            let bus = PetBus()
            bus.beginStreamingTurn()
            expect("bubble: streaming turn opens with a placeholder",
                   !bus.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            bus.sayStreaming("   \n")
            expect("bubble: whitespace-only delta keeps the placeholder",
                   bus.message == PetBus.streamingPlaceholder)
            bus.endStreamingTurn(final: "  ")
            expect("bubble: empty final answer becomes a hint, not a celebration",
                   bus.message == PetBus.emptyAnswerHint && bus.state == .idle)
            bus.say("")
            expect("bubble: blank say() becomes a hint", bus.message == PetBus.emptyAnswerHint)
        }

        // MARK: Editable daily growth budget

        // The Growth tab edits this cap; the ledger gate must read the CURRENT
        // value on every call (a snapshot taken at launch would ignore it).
        do {
            let original = GrowthSettings.dailyTokens
            GrowthSettings.dailyTokens = 42_000
            expect("growth: the ledger budget follows the editable daily cap",
                   GrowthBudget.current.maxTokensPerDay == 42_000
                   && GrowthLedger.shared.canSpend(1, budget: .current))
            GrowthSettings.dailyTokens = original
        }

        // MARK: Scan scoping (selection must never silently widen)

        // CleanViewModel selection flows into the scan set (struct-copy
        // regression guard for the checkbox bindings).
        do {
            let vm = CleanViewModel()
            vm.sections.forEach { s in s.items.forEach { $0.selected = false } }
            let browsers = vm.sections.first { $0.section.id == "browsers" }
            browsers?.items.forEach { $0.selected = true }
            let picked = Set(vm.selectedItems.map(\.id))
            let expected = Set(browsers?.items.map(\.id) ?? [])
            expect("clean selection flows into scan set", picked == expected && !expected.isEmpty)

            // …and into the CLEAN set: selectedFindings must honor section
            // toggles, item toggles AND per-finding exclusions (this is the
            // "only the browser section was picked, everything was cleaned"
            // regression guard — executor only ever sees this list).
            func fakeResult(_ state: CleanViewModel.ItemState) -> ItemScanResult {
                ItemScanResult(item: state.item, findings: [
                    Finding(id: "f-\(state.id)-0", url: URL(fileURLWithPath: "/tmp/\(state.id)-0"),
                            bytes: 100, fileCount: 1, itemID: state.id),
                    Finding(id: "f-\(state.id)-1", url: URL(fileURLWithPath: "/tmp/\(state.id)-1"),
                            bytes: 100, fileCount: 1, itemID: state.id),
                ])
            }
            for section in vm.sections { section.items.forEach { $0.result = fakeResult($0) } }
            let browserIDs = Set(browsers?.items.map(\.id) ?? [])
            let allForBrowsers = vm.selectedFindings
            expect("clean set: only selected sections",
                   !allForBrowsers.isEmpty && allForBrowsers.allSatisfy { browserIDs.contains($0.itemID) })
            browsers?.items[0].selected = false
            let withoutItem0 = vm.selectedFindings
            expect("clean set: item toggle removes its findings",
                   withoutItem0.allSatisfy { $0.itemID != browsers?.items[0].id })
            browsers?.items[1].selected = true
            browsers?.items[1].excludedFindings.insert("f-\(browsers!.items[1].id)-0")
            let withExclusion = vm.selectedFindings
            expect("clean set: per-finding exclusion honored",
                   !withExclusion.contains { $0.id == "f-\(browsers!.items[1].id)-0" })
        }

        // scan_clean scope resolution: near-miss ids must match narrowly, not
        // fall through to a full scan ("I only selected the browser" bug).
        let browserCount = RuleLibrary.sections.first { $0.id == "browsers" }!.items.count
        let totalDefault = RuleLibrary.sections.flatMap(\.items).filter(\.defaultSelected).count
        expect("fuzzy section match 'browser'→browsers (narrow)",
               ToolRegistry.resolveItems(sections: ["browser"], items: nil).count == browserCount
               && browserCount < totalDefault)
        expect("fuzzy section match by title 'Browsers'",
               ToolRegistry.resolveItems(sections: ["Browsers"], items: nil).count == browserCount)
        expect("exact section id still works",
               ToolRegistry.resolveItems(sections: ["browsers"], items: nil).count == browserCount)
        expect("unknown section resolves empty (tool errors, never widens)",
               ToolRegistry.resolveItems(sections: ["nonexistent-xyz"], items: nil).isEmpty)
        // Contract CHANGED (2026-10-26): omitting sections/items scans exactly
        // what the user ticked on the Clean page — never more. Only a user who
        // never touched the checkboxes gets the rule defaults.
        if CleanSelectionStore.hasCustomSelection {
            expect("omitted args = the user's saved Clean selection (never widens)",
                   Set(ToolRegistry.resolveItems(sections: nil, items: nil).map(\.id))
                   == Set(CleanSelectionStore.selectedItems().map(\.id)))
        } else {
            expect("omitted args = rule defaults when the user never customized",
                   ToolRegistry.resolveItems(sections: nil, items: nil).count == totalDefault)
        }

        // MARK: Safety guard verdicts

        expect("deny filesystem root", !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/")).allowed)
        expect("deny /System", !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/System/Library")).allowed)
        expect("deny /usr subtree", !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/usr/local/foo")).allowed)
        expect("deny /Applications", !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/Applications/Xcode.app")).allowed)
        expect("deny home itself", !SafetyGuard.checkDeletable(home).allowed)
        expect("deny Keychains",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Keychains")).allowed)
        expect("deny Cookies",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Cookies")).allowed)
        expect("deny Messages attachments",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Messages/Attachments/x")).allowed)
        expect("deny iCloud Drive",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")).allowed)
        expect("deny Safari data (history/cookies)",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Safari/History.db")).allowed)
        expect("deny path with .. component",
               !SafetyGuard.checkDeletable(URL(fileURLWithPath: home.path + "/Library/../../etc")).allowed)
        expect("allow regular cache dir",
               SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Caches/com.example.app")).allowed)

        // MARK: Safety guard policy (pet = strict, userConfirmed = relaxed)
        // userConfirmed still refuses the never-relax tier: system locations,
        // the home root, outside home, malformed paths.
        expect("userConfirmed still denies filesystem root",
               !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/"), policy: .userConfirmed).allowed)
        expect("userConfirmed still denies /System",
               !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/System/Library"), policy: .userConfirmed).allowed)
        expect("userConfirmed still denies home itself",
               !SafetyGuard.checkDeletable(home, policy: .userConfirmed).allowed)
        expect("userConfirmed still denies outside home",
               !SafetyGuard.checkDeletable(URL(fileURLWithPath: "/opt/whatever"), policy: .userConfirmed).allowed)
        // …but relaxes the protected home categories.
        expect("userConfirmed allows Desktop",
               SafetyGuard.checkDeletable(home.appendingPathComponent("Desktop/BigFolder"), policy: .userConfirmed).allowed)
        expect("userConfirmed allows Documents",
               SafetyGuard.checkDeletable(home.appendingPathComponent("Documents/old stuff"), policy: .userConfirmed).allowed)
        expect("userConfirmed allows Safari data",
               SafetyGuard.checkDeletable(home.appendingPathComponent("Library/Safari/History.db"), policy: .userConfirmed).allowed)
        // …and the strict default is unchanged (no policy argument == pet).
        expect("default policy stays strict for Desktop",
               !SafetyGuard.checkDeletable(home.appendingPathComponent("Desktop/BigFolder")).allowed)

        // MARK: BatchDeleter — tiered parallel delete
        // Small seed → one direct recursive removeItem; big tree (hint over
        // the threshold) → expanded and unlinked in parallel; a symlink
        // inside the tree is unlinked, never followed.
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-bd-\(UUID().uuidString)")
            let smallDir = root.appendingPathComponent("small")
            try fm.createDirectory(at: smallDir, withIntermediateDirectories: true)
            for i in 0..<8 {
                try Data("x".utf8).write(to: smallDir.appendingPathComponent("f\(i)"))
            }
            let bigDir = root.appendingPathComponent("big")
            try fm.createDirectory(at: bigDir.appendingPathComponent("sub"),
                                   withIntermediateDirectories: true)
            let bigFileCount = 1300
            for i in 0..<bigFileCount {
                let parent = i.isMultiple(of: 2) ? bigDir : bigDir.appendingPathComponent("sub")
                try Data("x".utf8).write(to: parent.appendingPathComponent("f\(i)"))
            }
            let keepMe = root.appendingPathComponent("keepme.txt")
            try Data("keep".utf8).write(to: keepMe)
            try fm.createSymbolicLink(at: bigDir.appendingPathComponent("link"),
                                      withDestinationURL: keepMe)

            let outcome = awaitSync {
                await BatchDeleter.remove(
                    urls: [smallDir, bigDir],
                    fileCounts: [bigDir.path: bigFileCount + 2],
                    progress: nil)
            }
            expect("batch delete: small tree gone (direct tier)",
                   !fm.fileExists(atPath: smallDir.path))
            expect("batch delete: big tree gone (expanded tier)",
                   !fm.fileExists(atPath: bigDir.path))
            expect("batch delete: no failures", outcome.failures.isEmpty,
                   "\(outcome.failures.count) failed: \(outcome.failures.prefix(2))")
            expect("batch delete: symlink target untouched", fm.fileExists(atPath: keepMe.path))

            // Whitelist defense-in-depth: checkDeletable only judges the
            // SEED and its ancestors, so a whitelisted DESCENDANT would die
            // in the recursive remove unless BatchDeleter re-checks every
            // expanded path (and demotes the seed to the expand tier).
            // isWhitelisted has no URL injection point (SafetyGuard.swift:250
            // always reads the real whitelist file), so back up the user's
            // real whitelist file VERBATIM, point it at the fixture, and
            // restore in a defer — a patterns-only restore would drop
            // comments, and an error between the swap and the old restore
            // line left the test patterns in the real file.
            let originalWhitelist = try? String(contentsOf: SafetyGuard.whitelistURL, encoding: .utf8)
            defer {
                if let text = originalWhitelist {
                    try? text.write(to: SafetyGuard.whitelistURL, atomically: true, encoding: .utf8)
                    // Deterministic mtime bump: the parse cache is keyed by
                    // mtime and a same-second rewrite would legitimately hit.
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date().addingTimeInterval(5)],
                        ofItemAtPath: SafetyGuard.whitelistURL.path)
                    _ = SafetyGuard.loadWhitelistPatterns()
                } else {
                    try? FileManager.default.removeItem(at: SafetyGuard.whitelistURL)
                    _ = SafetyGuard.loadWhitelistPatterns()
                }
            }
            let guarded = root.appendingPathComponent("guarded")
            try fm.createDirectory(at: guarded, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: guarded.appendingPathComponent("loose.bin"))
            let protected = guarded.appendingPathComponent("inner", isDirectory: true)
            try fm.createDirectory(at: protected, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: protected.appendingPathComponent("f.bin"))
            try SafetyGuard.saveWhitelistPatterns([protected.path])
            do {
                let outcome2 = awaitSync {
                    await BatchDeleter.remove(
                        urls: [guarded], fileCounts: [guarded.path: 3], progress: nil)
                }
                expect("batch delete: whitelisted subtree survives",
                       fm.fileExists(atPath: protected.appendingPathComponent("f.bin").path))
                expect("batch delete: non-whitelisted sibling removed",
                       !fm.fileExists(atPath: guarded.appendingPathComponent("loose.bin").path))
                expect("batch delete: whitelist skips reported",
                       !outcome2.skippedWhitelist.isEmpty,
                       "\(outcome2.skippedWhitelist)")
            }
            try? fm.removeItem(at: root)
        } catch {
            expect("batch delete: fixture setup failed", false, "\(error)")
        }

        // MARK: Glob matching

        expect("glob * matches", SafetyGuard.glob("*.dmg", matches: "Installer.dmg"))
        expect("glob * rejects ext", !SafetyGuard.glob("*.dmg", matches: "Installer.pkg"))
        expect("glob prefix",
               SafetyGuard.glob(home.path + "/Library/Caches/*", matches: home.path + "/Library/Caches/org.example"))
        expect("glob literal", SafetyGuard.glob("foo/bar", matches: "foo/bar"))
        expect("glob ? single char", SafetyGuard.glob("a?c", matches: "abc"))
        expect("glob rejects longer", !SafetyGuard.glob("a?c", matches: "abbc"))

        // MARK: Pattern expansion (read-only, against real disk)

        let caches = ScanEngine.expand(pattern: "~/Library/Caches/*", excludedPrefixes: ["pnpm", "uv"])
        expect("expands user caches", !caches.isEmpty, "\(caches.count) entries")
        expect("excluded prefixes honored", !caches.contains { $0.lastPathComponent.hasPrefix("pnpm") })

        let homeDir = ScanEngine.expand(pattern: "~")
        expect("expands bare ~", homeDir.count == 1 && homeDir[0].path == home.path)

        let missing = ScanEngine.expand(pattern: "~/definitely-does-not-exist-xyz")
        expect("missing path yields no candidates", missing.isEmpty)

        let dmgs = ScanEngine.expand(pattern: "~/Downloads/*.dmg")
        print("  (info) \(dmgs.count) dmg files found in Downloads")

        // MARK: Sizing (read-only)

        if let target = caches.first {
            let summary = ScanEngine.size(of: target)
            expect("sizes a cache directory", summary.bytes >= 0, "\(summary.bytes) bytes, \(summary.files) files")
        }

        // MARK: Rule library sanity

        let allItems = RuleLibrary.sections.flatMap(\.items)
        expect("rule library non-empty", allItems.count >= 20, "\(allItems.count) items")
        expect("all patterns are home-relative (deep items use ~ + extensions)",
               allItems.allSatisfy { item in
                   item.pattern.hasPrefix("~/") || item.pattern == "~"
                       ? (item.deepExtensions != nil || item.pattern.hasPrefix("~/"))
                       : false
               })
        expect("trash-mode items exist (installers/archives)",
               allItems.contains { $0.mode == .trash })

        // MARK: History codec round-trip (encode/decode only, no disk writes)

        let record = CleanRecord(
            date: Date(),
            sectionTitles: ["Test"],
            requestedBytes: 200,
            freedBytes: 100,
            itemCount: 2,
            items: [
                CleanRecordItem(path: "/tmp/x", bytes: 100, mode: .permanent, success: true, error: nil),
                CleanRecordItem(path: "/tmp/y", bytes: 100, mode: .trash, success: false,
                                error: "blocked by safety guard"),
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let roundTrip = try? decoder.decode([CleanRecord].self, from: encoder.encode([record]))
        let failedItem = roundTrip?.first?.items.first { !$0.success }
        expect("history JSON round-trip",
               roundTrip?.count == 1 && roundTrip![0].freedBytes == 100
                   && failedItem?.error == "blocked by safety guard")

        // MARK: Disk info

        let disk = DiskInfo.snapshot()
        expect("disk snapshot has capacity", disk.totalBytes > 0,
              "\(disk.totalBytes.bytesFormatted) total, \(disk.freeBytes.bytesFormatted) free")

        // MARK: Tool registry (AI-callable built-in tools)

        let tools = ToolRegistry.tools
        expect("tool registry has 15+ tools", tools.count >= 15, "\(tools.count) tools")
        expect("destructive tools are marked",
               tools.contains { $0.destructive } && tools.contains { !$0.destructive })
        expect("every tool has a JSON schema",
               tools.allSatisfy { ($0.jsonSchema["type"] as? String) == "object" })
        let expectedTools = ["disk_status", "system_status", "scan_clean", "execute_clean",
                             "analyze_disk", "find_large_files", "find_project_artifacts",
                             "purge_artifacts", "list_apps", "uninstall_app",
                             "optimize_catalog", "clean_history", "whitelist_add", "safety_check"]
        expect("mole-command tools all present",
               expectedTools.allSatisfy { name in tools.contains { $0.name == name } })

        // Safe tool executes headless (disk_status).
        let diskStatus = executeSync("disk_status", args: [:])
        expect("disk_status tool returns text", diskStatus.contains("volume"))

        // Destructive tool refuses without confirmation (MCP contract).
        let refused = executeSync("purge_artifacts", args: ["paths": ["/tmp/whatever"]])
        expect("destructive tool gated without confirmed flag", refused.contains("confirmed"))

        // scan → execute token pipeline refuses bad token (confirmed passed, token invalid).
        let badToken = executeSync("execute_clean",
                                   args: ["confirmation_token": "not-a-token", "confirmed": true])
        expect("execute_clean rejects invalid token",
               badToken.contains("invalid") || badToken.contains("token"))

        // uninstall_app refuses /System/Applications: list_apps never returns
        // those apps (the SIP volume rejects recycle), so a system-app path is
        // never a legitimate target. Throws at the allowedRoots guard, before
        // any disk access.
        let systemApp = executeSync("uninstall_app",
                                    args: ["app_path": "/System/Applications/Fake.app",
                                           "confirmed": true])
        expect("uninstall_app refuses /System/Applications",
               systemApp.contains("must live under /Applications"),
               systemApp)

        // bug_uninstall-app-nested-bundle-prefix-gate: uninstall_app is the
        // only one of the three path-scoped destructive tools without the
        // HANDOFF §6.22 exact-match-against-scan discipline (slim_apps
        // ToolRegistry.swift:643-660, clean_orphans ToolRegistry.swift:825-840
        // both re-scan and error on unknown paths). Its gate is prefix-only
        // (ToolRegistry.swift:440-457), so a NESTED helper bundle like
        // Host.app/Contents/PlugIns/Helper.app passes every check — while
        // UninstallEngine.listApps (UninstallEngine.swift:29-59) only ever
        // enumerates TOP-LEVEL .app bundles, so the scan surface can never
        // produce that path. The engine's bundle face then only asks the
        // whitelist before the permanent removeItem (UninstallEngine.swift:
        // 547-554; checkDeletable can't gate it — /Applications is
        // hard-denied, SafetyGuard.swift:74-77). Fixture: a real nested .app
        // under the user-writable allowed root ~/Applications (created/
        // restore pattern of the batch case below); the buggy tool deletes
        // the fixture and reports success — after the fix the call must be
        // refused with an error instead.
        do {
            let fm = FileManager.default
            let homeApps = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
            let hostURL = homeApps.appendingPathComponent(
                "MoppetSmokeProbeHost.app", isDirectory: true)
            let helperURL = hostURL.appendingPathComponent(
                "Contents/PlugIns/MoppetSmokeProbeHelper.app", isDirectory: true)
            let createdHomeApps = !fm.fileExists(atPath: homeApps.path)
            try? fm.createDirectory(
                at: helperURL.appendingPathComponent("Contents/MacOS", isDirectory: true),
                withIntermediateDirectories: true)
            fm.createFile(atPath: helperURL.appendingPathComponent("Contents/MacOS/probe").path,
                          contents: Data(repeating: 1, count: 16))
            defer {
                try? fm.removeItem(at: hostURL)
                if createdHomeApps { try? fm.removeItem(at: homeApps) }
            }
            expect("bug_uninstall-app-nested-bundle-prefix-gate: fixture — nested helper .app exists under ~/Applications",
                   fm.fileExists(atPath: helperURL.path))
            let nested = executeSync("uninstall_app",
                                     args: ["app_path": helperURL.path,
                                            "confirmed": true])
            expect("bug_uninstall-app-nested-bundle-prefix-gate: a nested .app inside a host bundle is refused — the scan surface (list_apps) can never return it",
                   nested.contains("ERROR"), nested)
        }

        // MARK: System status engine

        let mem = SystemStatus.memory
        expect("memory sample plausible", mem.totalBytes > 1_000_000_000 && mem.usedBytes >= 0,
              "\(mem.usedBytes.bytesFormatted)/\(mem.totalBytes.bytesFormatted)")
        _ = SystemStatus.network
        let net2 = SystemStatus.network
        expect("network sample works", net2.bytesIn >= 0)
        // The ps invocation's column layout is load-bearing for the parser —
        // a drifted flag silently emptied the whole Status process card.
        let top = SystemStatus.topProcesses(limit: 5)
        expect("status: top processes parse", !top.isEmpty && top.allSatisfy { $0.pid > 0 && $0.cpu >= 0 },
               "\(top.count) rows")

        // MARK: Status gauge arc math (doc stage-5 verification: the four
        // arcs must be exact at 0/1/25/50/75/99/100% and everything between)

        func arcOK(_ progress: Double, _ expectedFraction: Double,
                   _ label: String) -> Bool {
            // Forward arc: lit length = progress × span, anchored at start.
            let span = GaugeArc.span(start: 0.2625, end: 0.4875,
                                     progress: progress, reversed: false)
            let forwardOK = abs((span.upper - span.lower) - 0.225 * expectedFraction) < 1e-9
            // Reversed arc: same length, anchored at the end.
            let rev = GaugeArc.span(start: 0.5125, end: 0.7375,
                                    progress: progress, reversed: true)
            let reversedOK = abs((rev.upper - rev.lower) - 0.225 * expectedFraction) < 1e-9
                && abs(rev.upper - 0.7375) < 1e-9
            return forwardOK && reversedOK
        }
        for (value, label) in [(0.0, "0%"), (0.01, "1%"), (0.257, "25.7%"),
                               (0.5, "50%"), (0.75, "75%"), (0.922, "92.2%"),
                               (0.99, "99%"), (1.0, "100%"), (1.5, ">100 clamps"),
                               (-0.1, "<0 clamps")] {
            let fraction = min(max(value, 0), 1)
            expect("gauge arc \(label) exact", arcOK(value, fraction, label))
        }

        // MARK: Status engine (providers, ring buffer, sampler state)

        var ring = RingBuffer<Int>(capacity: 3)
        for value in 1...5 { ring.append(value) }
        expect("ring buffer keeps fixed capacity",
               ring.count == 3 && ring.snapshot == [3, 4, 5],
               "\(ring.snapshot)")

        let mock = MockStatusProvider()
        let mockSample = mock.sample()
        expect("mock provider returns plausible sample",
               mockSample.cpu.usage >= 0 && mockSample.cpu.usage <= 1
                   && mockSample.memory.totalBytes > 0
                   && mockSample.battery.present,
               "cpu \(mockSample.cpu.usage)")
        expect("mock provider is deterministic at one instant",
               mock.sample().cpu.cores == mockSample.cpu.cores)

        let diskIO = SystemStatus.diskIOBytes()
        expect("disk I/O counters read", diskIO.read >= 0 && diskIO.write >= 0,
               "\(diskIO.read) read / \(diskIO.write) write bytes")

        // Battery semantics: charging implies plugged; the fields no longer
        // conflate the plug with the charge flow.
        let bat = SystemStatus.battery
        expect("battery fields coherent",
               !bat.present || (!bat.charging || bat.plugged),
               bat.present ? "charging=\(bat.charging) plugged=\(bat.plugged) full=\(bat.full)"
                           : "no battery")

        // MARK: MCP message handling

        if let mcpToolCount = mcpToolsListCount() {
            expect("MCP tools/list serves the registry", mcpToolCount == tools.count, "\(mcpToolCount)")
        } else {
            expect("MCP tools/list serves the registry", false, "serialization failed")
        }

        // MARK: Codex subscription PKCE login

        // auth.openai.com exact-matches the redirect URI against the codex
        // CLI registration; a drifted value is rejected server-side and the
        // browser login never calls back (silent-hang regression guard).
        if let authorize = CodexSubscription.buildAuthorizeURL(state: "smoke", challenge: "challenge"),
           let comps = URLComponents(url: authorize, resolvingAgainstBaseURL: false) {
            let query = { (name: String) in
                comps.queryItems?.first { $0.name == name }?.value
            }
            expect("codex authorize endpoint is /oauth/authorize", authorize.path == "/oauth/authorize")
            expect("codex redirect URI matches CLI registration exactly",
                   query("redirect_uri") == "http://127.0.0.1:1455/auth/callback",
                   query("redirect_uri") ?? "missing")
            expect("codex authorize keeps simplified-flow flag", query("codex_cli_simplified_flow") == "true")
            expect("codex authorize sends no audience param", query("audience") == nil)
            expect("codex PKCE uses S256 challenge",
                   query("code_challenge_method") == "S256" && query("code_challenge") != nil)
            expect("codex token exchange reuses the registered redirect",
                   CodexSubscription.pkceRedirectURI == "http://127.0.0.1:1455/auth/callback")
        } else {
            expect("codex authorize URL builds", false)
        }

        // Model catalog decoder: the backend shape isn't pinned by a public
        // contract — every wrapper/key variant the decoder accepts must parse.
        func catalogJSON(_ dict: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: dict)) ?? Data()
        }
        func catalogArrayJSON(_ items: [String]) -> Data {
            (try? JSONSerialization.data(withJSONObject: items)) ?? Data()
        }
        expect("model catalog parses {items:[{slug}]}",
               CodexSubscription.parseModelCatalog(catalogJSON(
                   ["items": [["slug": "gpt-5.3-codex"], ["slug": "gpt-5.2-codex"]]])) == ["gpt-5.3-codex", "gpt-5.2-codex"])
        expect("model catalog parses {models:[{id}]}",
               CodexSubscription.parseModelCatalog(catalogJSON(
                   ["models": [["id": "gpt-5.2-codex"], ["id": "gpt-5.2"]]])) == ["gpt-5.2-codex", "gpt-5.2"])
        expect("model catalog parses {data:[{model}]} / string arrays",
               CodexSubscription.parseModelCatalog(catalogJSON(
                   ["data": [["model": "gpt-5.2-codex"]]])) == ["gpt-5.2-codex"]
                   && CodexSubscription.parseModelCatalog(catalogArrayJSON(["gpt-5.2-codex"])) == ["gpt-5.2-codex"])
        expect("model catalog rejects unrecognized shapes",
               CodexSubscription.parseModelCatalog(catalogJSON(["error": ["message": "nope"]])) == nil)
        expect("codex picker falls back to bundled list when catalog empty",
               !CodexSubscription.bundledModels.isEmpty && CodexSubscription.bundledModels[0].contains("codex"))

        // Editable per-vendor catalog: add/remove/persist round-trip on the
        // .custom vendor (backed up + restored so the user's real catalog is
        // untouched), plus the per-provider /models response decoders.
        let customBackup = AIModelCatalog.models(for: .custom)
        AIModelCatalog.setModels(["keep-me"], for: .custom)
        AIModelCatalog.addModel("  new-model  ", for: .custom)
        AIModelCatalog.addModel("new-model", for: .custom)   // dedupe (also trims)
        expect("catalog add trims + dedupes + persists",
               AIModelCatalog.models(for: .custom) == ["keep-me", "new-model"])
        AIModelCatalog.removeModel("keep-me", for: .custom)
        expect("catalog remove persists",
               AIModelCatalog.models(for: .custom) == ["new-model"])
        AIModelCatalog.setModels(customBackup, for: .custom)
        expect("catalog restore returns to backup",
               AIModelCatalog.models(for: .custom) == customBackup)
        func catalogData(_ json: Any) -> Data { (try? JSONSerialization.data(withJSONObject: json)) ?? Data() }
        expect("openai-style {data:[{id}]} parses + filters embeddings",
               AIModelCatalog.parseModelIDs(catalogData(
                   ["data": [["id": "gpt-4o"], ["id": "text-embedding-3-small"], ["id": "gpt-4o-mini"]]]),
                   vendor: .openai) == ["gpt-4o", "gpt-4o-mini"])
        expect("gemini-style {models:[{name}]} strips prefix",
               AIModelCatalog.parseModelIDs(catalogData(
                   ["models": [["name": "models/gemini-2.0-flash"], ["name": "models/text-embedding-004"]]]),
                   vendor: .google) == ["gemini-2.0-flash"])
        expect("anthropic-style parses ids",
               AIModelCatalog.parseModelIDs(catalogData(
                   ["data": [["id": "claude-sonnet-4-5"], ["display_name": "x"]]]),
                   vendor: .anthropic) == ["claude-sonnet-4-5"])
        expect("ollama-style {models:[{name}]} parses",
               AIModelCatalog.parseModelIDs(catalogData(
                   ["models": [["name": "qwen2.5:7b"], ["name": "llama3"]]]),
                   vendor: .ollama) == ["qwen2.5:7b", "llama3"])
        expect("custom provider has no API refresh (user-curated)",
               !AIModelCatalog.supportsAPIRefresh(.custom) && AIModelCatalog.supportsAPIRefresh(.openai))

        // ---- Universal-binary slimming (mo slim) ----
        // Build a real universal binary with clang and parse its fat header.
        let slimScratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("smoke-slim-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: slimScratch, withIntermediateDirectories: true)
        let mainC = slimScratch.appendingPathComponent("main.c")
        let fatBin = slimScratch.appendingPathComponent("fat.bin")
        let thinBin = slimScratch.appendingPathComponent("thin.bin")
        try? "int main(void){return 0;}\n".write(to: mainC, atomically: true, encoding: .utf8)
        func clang(_ args: [String]) -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
            process.arguments = args
            process.currentDirectoryURL = slimScratch
            let _ = try? process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        let fatBuilt = clang(["-arch", "arm64", "-arch", "x86_64", "-o", fatBin.lastPathComponent, mainC.lastPathComponent]) == 0
        let thinBuilt = clang(["-o", thinBin.lastPathComponent, mainC.lastPathComponent]) == 0
        if fatBuilt {
            let slices = SlimEngine.fatSlices(at: fatBin) ?? []
            expect("slim: fat header parses both slices",
                   slices.contains { $0.cpuType == SlimEngine.cpuArm64 } &&
                   slices.contains { $0.cpuType == SlimEngine.cpuX86_64 },
                   "\(slices.map(\.cpuType))")
            expect("slim: slimmable + intel bytes counted",
                   SlimEngine.isSlimmable(slices) && SlimEngine.intelBytes(slices) > 0)
            expect("slim: arch names for lipo",
                   SlimEngine.archName(SlimEngine.cpuX86_64) == "x86_64" &&
                   SlimEngine.archName(SlimEngine.cpuArm64) == nil)
        } else {
            expect("slim: clang available to build fixture", false, "clang failed")
        }
        if thinBuilt {
            expect("slim: thin binary is not slimmable",
                   SlimEngine.fatSlices(at: thinBin) == nil)
        }
        expect("slim: protected apps are skipped",
               SlimEngine.isProtected(bundleID: "com.apple.Finder", hasMASReceipt: false, isRunning: false) &&
               SlimEngine.isProtected(bundleID: "com.tencent.xinWeChat", hasMASReceipt: true, isRunning: false) &&
               SlimEngine.isProtected(bundleID: nil, hasMASReceipt: false, isRunning: true) &&
               !SlimEngine.isProtected(bundleID: "com.example.app", hasMASReceipt: false, isRunning: false))
        expect("slim: scan_slim/slim_apps registered",
               ToolRegistry.tool(named: "scan_slim") != nil &&
               ToolRegistry.tool(named: "slim_apps")?.destructive == true)
        try? FileManager.default.removeItem(at: slimScratch)

        // ---- Launch items engine (parse/filter/match, no system mutation) ----
        // Real launchd plists are XML — fixture mirrors that exactly
        // (incl. KeepAlive-as-dictionary, which must count as kept alive).
        let launchPlistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>com.example.helper</string>
        <key>ProgramArguments</key><array>
        <string>/Applications/Example.app/Contents/MacOS/helper</string><string>--flag</string>
        </array>
        <key>RunAtLoad</key><true/>
        <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
        </dict></plist>
        """
        let parsed = LaunchItemsEngine.parsePlistData(Data(launchPlistXML.utf8))
        expect("launch items: parses label/args/flags",
               parsed?.label == "com.example.helper" &&
               parsed?.program == "/Applications/Example.app/Contents/MacOS/helper" &&
               parsed?.runAtLoad == true && parsed?.keepAlive == true)
        expect("launch items: no Disabled key → enabled",
               parsed?.disabled == false)
        let disabledPlistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Label</key><string>x</string>
        <key>Program</key><string>/bin/x</string>
        <key>Disabled</key><true/></dict></plist>
        """
        expect("launch items: Disabled=true parses",
               LaunchItemsEngine.parsePlistData(Data(disabledPlistXML.utf8))?.disabled == true)
        let jsonPlist = #"{"Label":"com.example.json","Program":"/bin/x"}"#
        expect("launch items: JSON rejected (launchd uses XML)",
               LaunchItemsEngine.parsePlistData(Data(jsonPlist.utf8)) == nil)
        expect("launch items: non-plist rejected",
               LaunchItemsEngine.parsePlistData(Data("garbage".utf8)) == nil)
        expect("launch items: apple items filtered",
               LaunchItemsEngine.isSystemItem("com.apple.sandboxd") &&
               !LaunchItemsEngine.isSystemItem("com.example.helper"))
        let fixtureItems = [
            LaunchItemsEngine.Item(label: "com.example.helper", path: "/Users/x/Library/LaunchAgents/helper.plist",
                                   scope: .userAgents, program: "/Applications/Example.app/MacOS/helper",
                                   runAtLoad: true, keepAlive: false, disabled: false, loaded: true),
            LaunchItemsEngine.Item(label: "com.vendor.daemon", path: "/Library/LaunchDaemons/vendor.plist",
                                   scope: .globalDaemons, program: "/usr/local/bin/vendor",
                                   runAtLoad: false, keepAlive: true, disabled: true, loaded: false),
        ]
        expect("launch items: match by label and path",
               LaunchItemsEngine.matchItem("com.example.helper", in: fixtureItems)?.scope == .userAgents &&
               LaunchItemsEngine.matchItem("/Library/LaunchDaemons/vendor.plist", in: fixtureItems)?.label == "com.vendor.daemon")
        expect("launch items: no fuzzy match",
               LaunchItemsEngine.matchItem("helper", in: fixtureItems) == nil &&
               LaunchItemsEngine.matchItem("nonexistent", in: fixtureItems) == nil)
        expect("launch items: tools registered",
               ToolRegistry.tool(named: "scan_launch_items") != nil &&
               ToolRegistry.tool(named: "set_launch_item_enabled")?.destructive == true)

        // ---- ZCode-style provider profiles ----
        // Registry round-trip against the REAL config file: back it up,
        // exercise, restore (the .custom-vendor backup pattern).
        let profilesBackup = FileManager.default.fileExists(atPath: AIProviderRegistry.fileURL.path)
            ? try? Data(contentsOf: AIProviderRegistry.fileURL)
            : nil
        try? FileManager.default.removeItem(at: AIProviderRegistry.fileURL)
        let profile = AIProviderProfile(
            id: AIProviderRegistry.slugify("My vLLM Server!"),
            name: "My vLLM", baseURL: "http://127.0.0.1:8000/v1", models: ["qwen3:32b", "glm-4.6"])
        _ = AIProviderRegistry.upsert(profile)
        expect("providers: slugified id", profile.id == "my-vllm-server", profile.id)
        expect("providers: registry round-trip",
               AIProviderRegistry.load() == [profile] &&
               AIProviderRegistry.profile(id: profile.id)?.models.first == "qwen3:32b")
        expect("providers: catalog reads profile models",
               AIModelCatalog.models(forProfile: profile.id) == ["qwen3:32b", "glm-4.6"])
        expect("providers: delete clears",
               { _ = AIProviderRegistry.delete(id: profile.id); return AIProviderRegistry.load().isEmpty }())
        expect("providers: option labels",
               AIProviderOption.builtin(.glm).label == AIVendor.glm.displayName)
        // API format (ZCode "API 格式" selector): legacy files decode as
        // openai, the field round-trips, and the factory routes by it.
        let legacyProfileJSON = #"{"id":"x","name":"X","baseURL":"http://h/v1","models":["m"]}"#
        let legacyProfile = try? JSONDecoder().decode(AIProviderProfile.self, from: Data(legacyProfileJSON.utf8))
        expect("providers: legacy profile format defaults chat-completions",
               legacyProfile?.effectiveFormat == .chatCompletions)
        let anthropicProfile = AIProviderProfile(
            id: "claude-gateway", name: "Claude GW",
            baseURL: "https://gw.example.com", models: ["claude-sonnet-4-5"],
            format: .anthropic)
        _ = AIProviderRegistry.upsert(anthropicProfile)
        expect("providers: anthropic format round-trips",
               AIProviderRegistry.profile(id: "claude-gateway")?.effectiveFormat == .anthropic)
        let responsesProfile = AIProviderProfile(
            id: "responses-gateway", name: "Responses GW",
            baseURL: "https://gw.example.com/v1", models: ["gpt-5.2"],
            format: .responses)
        _ = AIProviderRegistry.upsert(responsesProfile)
        expect("providers: responses format round-trips",
               AIProviderRegistry.profile(id: "responses-gateway")?.effectiveFormat == .responses)
        // Display-name uniqueness: the picker dimension users see.
        _ = AIProviderRegistry.upsert(AIProviderProfile(
            id: "dup-a", name: "Same Name", baseURL: "http://a/v1", models: ["m"]))
        expect("providers: duplicate name detected",
               AIProviderRegistry.nameExists("Same Name"))
        expect("providers: name check case/whitespace insensitive",
               AIProviderRegistry.nameExists("  same name  "))
        expect("providers: name check excludes self id",
               !AIProviderRegistry.nameExists("Same Name", excludingID: "dup-a"))
        _ = AIProviderRegistry.rename(id: "dup-a", to: "Renamed Provider")
        expect("providers: rename keeps stable id",
               AIProviderRegistry.profile(id: "dup-a")?.name == "Renamed Provider")
        _ = AIProviderRegistry.delete(id: "dup-a")
        var formatSettings = AISettings.load()
        formatSettings.activeProfileID = "claude-gateway"
        formatSettings.vendor = .custom
        formatSettings.baseURL = anthropicProfile.baseURL
        formatSettings.model = "claude-sonnet-4-5"
        formatSettings.apiKey = "test-key"
        let routed = try? AIModelFactory.makeModel(formatSettings)
        expect("providers: factory routes by api format", routed != nil)
        // Profile-active load() must pull the key from the PROFILE slot —
        // reading the builtin vendor slot (empty .custom) wiped it on every
        // load: the key set in Settings vanished by the next screen ("key
        // 没同步" regression).
        do {
            let defaults = UserDefaults.standard
            let settingsBackup = defaults.data(forKey: AISettings.storageKey)
            var syncSettings = AISettings.load()
            syncSettings.activeProfileID = "claude-gateway"
            syncSettings.vendor = .custom
            syncSettings.apiKey = "sk-sync-test"
            syncSettings.save()
            let reloaded = AISettings.load()
            expect("providers: profile key survives load()",
                   reloaded.activeProfileID == "claude-gateway" && reloaded.apiKey == "sk-sync-test",
                   reloaded.apiKey)
            if let settingsBackup {
                defaults.set(settingsBackup, forKey: AISettings.storageKey)
            } else {
                defaults.removeObject(forKey: AISettings.storageKey)
            }
            APIKeyStore.delete(slot: AIProviderProfileKey("claude-gateway"))
        }
        // Restore the user's real config byte-for-byte.
        if let profilesBackup {
            try? profilesBackup.write(to: AIProviderRegistry.fileURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: AIProviderRegistry.fileURL)
        }

        // ---- Credential store (0600 file, keychain-free) ----
        // Back up the real store, exercise slots, restore byte-for-byte.
        let keysBackup = FileManager.default.fileExists(atPath: APIKeyStore.fileURL.path)
            ? try? Data(contentsOf: APIKeyStore.fileURL) : nil
        try? FileManager.default.removeItem(at: APIKeyStore.fileURL)
        APIKeyStore.write("sk-test-openai", for: .openai)
        APIKeyStore.write("sk-profile-x", slot: "api-key.profile:x")
        expect("credentials: vendor slot round-trip",
               APIKeyStore.read(for: .openai) == "sk-test-openai")
        expect("credentials: profile slot round-trip",
               APIKeyStore.read(slot: "api-key.profile:x") == "sk-profile-x")
        expect("credentials: slots are isolated",
               APIKeyStore.read(slot: "api-key.profile:x") != APIKeyStore.read(for: .openai))
        let perms = (try? FileManager.default.attributesOfItem(
            atPath: APIKeyStore.fileURL.path)[.posixPermissions]) as? Int
        expect("credentials: file is 0600", perms == 0o600, "\(perms.map { String($0, radix: 8) } ?? "?")")
        APIKeyStore.delete(slot: "api-key.profile:x")
        expect("credentials: delete clears slot", APIKeyStore.read(slot: "api-key.profile:x") == nil)
        // JSON on disk contains the remaining secret (it must, plaintext by
        // design) — assert the DELETED one is gone from the file.
        let onDisk = (try? String(contentsOf: APIKeyStore.fileURL, encoding: .utf8)) ?? ""
        expect("credentials: deleted secret gone from disk", !onDisk.contains("sk-profile-x"))
        APIKeyStore.delete(for: .openai)
        if let keysBackup {
            try? keysBackup.write(to: APIKeyStore.fileURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: APIKeyStore.fileURL.path)
        } else {
            try? FileManager.default.removeItem(at: APIKeyStore.fileURL)
        }

        // Settings decode: a pre-profiles payload (no activeProfileID key)
        // still decodes with nil — old defaults never crash new code.
        let legacySettingsJSON = #"{"vendor":"glm","baseURL":"https://open.bigmodel.cn/api/paas/v4","model":"glm-4.6","apiKey":""}"#
        let legacySettings = try? JSONDecoder().decode(AISettings.self, from: Data(legacySettingsJSON.utf8))
        expect("providers: legacy settings decode", legacySettings?.activeProfileID == nil && legacySettings?.vendor == .glm)

        // bug_smoketest-sizecache-swapin-loses-real-cache (setup — judged at
        // the very END of the run): seed a distinctive canary entry and flush
        // it to disk. It stands in for the user's warm entries that the
        // SizeCache swap-in blocks below promise to preserve ("restore
        // byte-for-byte"; "the user's warm entries must survive"). The
        // swap-in defers restore the FILE only — SizeCache has no
        // reload-from-disk seam (the only disk load is the private init,
        // SizeCache.swift:35-50) — so after every restore the singleton's
        // in-memory store stays empty, and the next insert's throttled
        // whole-store persist (SizeCache.swift:175-178 → :52-60) overwrites
        // the just-restored bytes with fixture-only entries; each later
        // block then backs up the already-clobbered file. Live damage from
        // earlier runs: the real size-cache.json held smoke fixture keys
        // (moppet-smoke-purgebug-…, moppet-smoke-symbug-…,
        // moppet-batch-celebrate-…/Ghost.app) beside the user's real
        // entries.
        let sizeCacheCanaryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("moppet-sizecache-canary-\(UUID().uuidString)",
                                   isDirectory: true)
        try? FileManager.default.createDirectory(at: sizeCacheCanaryDir,
                                                 withIntermediateDirectories: true)
        let sizeCacheUserBackup = FileManager.default.fileExists(atPath: SizeCache.fileURL.path)
            ? try? Data(contentsOf: SizeCache.fileURL) : nil
        SizeCache.shared.clear()
        SizeCache.shared.store(sizeCacheCanaryDir,
                               summary: ScanEngine.SizeSummary(bytes: 2828, files: 28))
        SizeCache.shared.persistNow()

        // ---- Size cache: warm hits + mtime invalidation ----
        // The uninstall/analyze speedup contract: unchanged paths serve the
        // cached summary; a content change (dir mtime bump) invalidates just
        // that path and it re-measures. Back up the real cache, exercise a
        // temp fixture, restore byte-for-byte.
        do {
            let fm = FileManager.default
            let cacheBackup = fm.fileExists(atPath: SizeCache.fileURL.path)
                ? try? Data(contentsOf: SizeCache.fileURL) : nil
            SizeCache.shared.clear()
            defer {
                SizeCache.shared.clear()
                if let cacheBackup {
                    try? cacheBackup.write(to: SizeCache.fileURL, options: .atomic)
                }
                // Re-seat the restored bytes in the singleton's memory —
                // without this the next insert's throttled whole-store
                // persist writes fixture-only entries over the restore and
                // the backed-up warm entries are lost.
                SizeCache.shared.reloadFromDisk()
            }

            expect("size cache: LRU cap stays at 5000", SizeCache.maxEntries == 5000)

            // ---- audit round: regression guards for fixed bug classes ----

            // Trash must not be selected by default (permanent empty of real
            // user files behind the "System & User" master toggle).
            let trashItem = RuleLibrary.sections
                .flatMap(\.items).first { $0.id == "trash" }
            expect("clean: Trash is opt-in and warns",
                   trashItem?.defaultSelected == false && trashItem?.warning != nil)

            // User-data directories are protected by the last-line guard.
            for dir in ["Documents", "Desktop", "Pictures", "Music", "Movies"] {
                let verdict = SafetyGuard.checkDeletable(URL(
                    fileURLWithPath: NSHomeDirectory() + "/" + dir + "/x.txt"))
                expect("safety: \(dir) protected", !verdict.allowed)
            }
            expect("safety: iOS backups protected at the real path",
                   !SafetyGuard.checkDeletable(URL(fileURLWithPath: NSHomeDirectory()
                       + "/Library/Application Support/MobileSync/Backup/x")).allowed)

            // Whitelist glob is single-segment (no implicit deep match).
            let globPattern = NSHomeDirectory() + "/Library/*"
            expect("safety: glob '*' does not cross '/'",
                   SafetyGuard.glob(globPattern, matches: NSHomeDirectory() + "/Library/a")
                   && !SafetyGuard.glob(globPattern, matches: NSHomeDirectory() + "/Library/a/b"))
            expect("safety: whitelisted folder protects its whole subtree",
                   SafetyGuard.globMatchesPathOrAncestor(
                       NSHomeDirectory() + "/Library/Caches/Foo",
                       NSHomeDirectory() + "/Library/Caches/Foo/deep/nested/file"))

            // Whitelist parse cache: memoized by mtime, so an EDIT must
            // invalidate it. This is safety, not just speed — a stale cache
            // would let a path the user just protected be deleted. Driven
            // through a temp fixture so the real whitelist is untouched.
            let wlDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-wl-smoke-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: wlDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: wlDir) }
            let wlFile = wlDir.appendingPathComponent("whitelist")
            try? "~/KeepMe\n# comment\n\n".write(to: wlFile, atomically: true, encoding: .utf8)
            expect("whitelist: parses and drops comments/blanks",
                   SafetyGuard.loadWhitelistPatterns(from: wlFile) == ["~/KeepMe"])
            try? "~/AlsoKeep\n".write(to: wlFile, atomically: true, encoding: .utf8)
            // Deterministic mtime bump: two writes inside the same tick would
            // otherwise leave the cache legitimately valid.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: wlFile.path)
            expect("whitelist: edit invalidates the parse cache",
                   SafetyGuard.loadWhitelistPatterns(from: wlFile) == ["~/AlsoKeep"])

            // bug_safetyguard-whitelist-undecodable-fails-open: an EXISTING
            // whitelist whose bytes are not valid UTF-8 (e.g. TextEdit's
            // UTF-16 output, head bytes FF FE) makes
            // String(contentsOf:.utf8) return nil, and loadWhitelistPatterns
            // (SafetyGuard.swift:110-118) treats that exactly like a MISSING
            // file: patterns = [], cached under the file's own mtime
            // (:119-121). Every consumer then sees zero patterns —
            // checkDeletable step 6 (:217-222), isWhitelisted (:250-257),
            // BatchDeleter.swift:65/67, ToolRegistry.swift:546/561/575 — so
            // every whitelisted path becomes deletable with no signal, for
            // as long as the mtime stands still. The code explicitly
            // anticipates user edits ("the user's editor", :87-88) yet
            // cannot tell "file absent" (correctly []) from "file present
            // but undecodable" (must not fail open). Driven through a temp
            // fixture so the real whitelist is untouched; the unique path
            // also sidesteps the shared parse cache.
            do {
                let wlDir2 = FileManager.default.temporaryDirectory
                    .appendingPathComponent("moppet-wl-undecodable-\(UUID().uuidString)",
                                           isDirectory: true)
                try? FileManager.default.createDirectory(at: wlDir2, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: wlDir2) }
                let wlFile2 = wlDir2.appendingPathComponent("whitelist")
                // UTF-16LE with BOM — what TextEdit writes for "UTF-16":
                // not valid UTF-8, so the utf8 decode fails outright.
                var utf16LE: [UInt8] = [0xFF, 0xFE]
                for scalar in "~/KeepMe\n".utf16 {
                    utf16LE.append(UInt8(scalar & 0xFF))
                    utf16LE.append(UInt8(scalar >> 8))
                }
                try? Data(utf16LE).write(to: wlFile2)
                let undecodable = SafetyGuard.loadWhitelistPatterns(from: wlFile2)
                let absoluteCandidate = "/tmp/moppet-whitelist-probe/child"
                expect("bug_safetyguard-whitelist-undecodable-fails-open: an existing but undecodable whitelist file must not be silently treated as zero patterns",
                       undecodable == ["*"] && SafetyGuard.globMatchesPathOrAncestor(undecodable[0], absoluteCandidate),
                       "file exists on disk with UTF-16(BOM) bytes but its fail-closed sentinel did not match an absolute candidate")
            }

            // apply_patch guards: workspace root is never a valid target and
            // delete/move needs an anchored hunk / whitelist pass.
            let patchRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-patch-smoke-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: patchRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: patchRoot) }
            let rootDelete = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Delete File: .\n*** End Patch", workspaceRoot: patchRoot)
            expect("apply_patch: refuses to delete the workspace root", rootDelete == nil)
            let anchorless = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Update File: a.txt\n@@ hint\n+only-add\n*** End Patch",
                workspaceRoot: patchRoot)
            expect("apply_patch: add-only hunk without anchor is malformed", anchorless == nil)
            let addOnly = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Add File: b.txt\n+one\n*** End Patch", workspaceRoot: patchRoot)
            expect("apply_patch: plain add still works", addOnly?.added == ["b.txt"])
            expect("apply_patch: deletion targets reported for the approval gate",
                   ApplyPatch.deletionTargets(
                    in: "*** Begin Patch\n*** Delete File: z.txt\n*** End Patch") == ["z.txt"])

            // Compaction must not orphan a call/output pair (Responses API 400s
            // on every later turn of the session).
            let paired = BrainAgent.pairingSafe([
                .message(role: "user", content: "go"),
                .functionCall(callID: "c1", name: "shell", arguments: "{}"),
                .functionCallOutput(callID: "c1", output: "ok"),
                .functionCall(callID: "orphan", name: "shell", arguments: "{}"),
                .functionCallOutput(callID: "dangling", output: "x"),
                .message(role: "assistant", content: "done"),
            ])
            let callIDs = paired.compactMap { item -> String? in
                if case .functionCall(let id, _, _) = item { return id }
                return nil
            }
            let outputIDs = paired.compactMap { item -> String? in
                if case .functionCallOutput(let id, _) = item { return id }
                return nil
            }
            expect("brain: compaction drops orphan call/output pairs",
                   callIDs == ["c1"] && outputIDs == ["c1"])

            // Tool contract: whitelist edits are destructive (they were
            // classified non-destructive → zero gate on all three agent paths).
            let whitelistTools = ToolRegistry.tools.filter {
                $0.name == "whitelist_add" || $0.name == "whitelist_remove"
            }
            expect("tools: whitelist mutations require confirmation",
                   whitelistTools.count == 2 && whitelistTools.allSatisfy(\.destructive))

            // ---- Clean selection persistence: unchecked items must never be
            // scanned again (Clean re-entry, Quick Scan, AI no-arg scan).
            do {
                let backup = CleanSelectionStore.all()
                defer {
                    CleanSelectionStore.clear()
                    for (id, on) in backup { CleanSelectionStore.setSelected(id: id, on) }
                }
                CleanSelectionStore.clear()
                expect("clean selection: untouched items follow rule defaults",
                       CleanSelectionStore.selectedItems().map(\.id)
                       == RuleLibrary.sections.flatMap(\.items).filter(\.defaultSelected).map(\.id))
                // The user unticks user-logs (default ON) and ticks xcode-archives (default OFF).
                CleanSelectionStore.setSelected(id: "user-logs", false)
                CleanSelectionStore.setSelected(id: "xcode-archives", true)
                let picked = Set(CleanSelectionStore.selectedItems().map(\.id))
                expect("clean selection: unticks persist and are excluded",
                       !picked.contains("user-logs") && picked.contains("xcode-archives"))
                expect("clean selection: AI no-arg scan honors the saved selection",
                       Set(ToolRegistry.resolveItems(sections: nil, items: nil).map(\.id)) == picked)
                // Explicit scope still wins over the saved selection.
                let browserIDs = Set(RuleLibrary.sections
                    .first { $0.id == "browsers" }!.items.map(\.id))
                expect("clean selection: explicit sections still take precedence",
                       Set(ToolRegistry.resolveItems(sections: ["browsers"], items: nil).map(\.id))
                       == browserIDs)
                // A fresh view model (navigation away/back) keeps the user's choice.
                let vm = CleanViewModel()
                let state = vm.sections.flatMap(\.items).first { $0.id == "user-logs" }
                expect("clean selection: view model seeds from persisted selection",
                       state?.selected == false)
                expect("clean selection: hasCustomSelection flags explicit choices",
                       CleanSelectionStore.hasCustomSelection)
                // THE USER-REPORTED BUG (installers selected, browsers scanned):
                // the UI toggle writes ItemState.selected — persistence rides on
                // its didSet reaching the store. Verify the whole chain through
                // the view model, not the store alone.
                do {
                    let vm = CleanViewModel()
                    let dmg = vm.sections.flatMap(\.items).first { $0.id == "dmg" }
                    let chrome = vm.sections.flatMap(\.items).first { $0.id == "chrome-cache" }
                    dmg?.selected = true
                    chrome?.selected = false
                    expect("clean selection: VM toggle persists (didSet chain)",
                           CleanSelectionStore.isSelected(dmg!.item) == true
                           && CleanSelectionStore.isSelected(chrome!.item) == false)
                    let picked = Set(CleanSelectionStore.selectedItems().map(\.id))
                    expect("clean selection: quick scan follows the VM toggle",
                           picked.contains("dmg") && !picked.contains("chrome-cache"))
                    // restore the user's real selection from the backup —
                    // hardcoded values clobbered a live dmg=1 tick.
                    for (id, on) in backup {
                        CleanSelectionStore.setSelected(id: id, on)
                    }
                }
            }

            // Deep clean items (installers over the WHOLE home): the walk
            // must prune protected prefixes and match extensions
            // case-insensitively — verified on a synthetic tree, never the
            // real home.
            do {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("moppet-deep-\(UUID().uuidString)", isDirectory: true)
                let mk = { (rel: String) -> URL in
                    let url = root.appendingPathComponent(rel)
                    try? FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
                    return url
                }
                let hit = mk("projects/old/setup.DMG")           // case-insensitive hit
                let hit2 = mk("deep/nested/pkg.PKG")
                let miss = mk("projects/old/readme.txt")          // wrong extension
                let blocked = mk("Library/Mail/evil.pkg")         // pruned prefix
                defer { try? FileManager.default.removeItem(at: root) }
                let found = ScanEngine.deepScan(
                    root: root, extensions: ["dmg", "pkg"],
                    prunePrefixes: [root.resolvingSymlinksInPath().path + "/Library"])
                let foundPaths = found.map { $0.resolvingSymlinksInPath().path }
                expect("deep scan: finds nested matches case-insensitively",
                       foundPaths.contains(hit.resolvingSymlinksInPath().path)
                       && foundPaths.contains(hit2.resolvingSymlinksInPath().path))
                expect("deep scan: wrong extension skipped",
                       !foundPaths.contains(miss.resolvingSymlinksInPath().path))
                expect("deep scan: pruned prefix never yields a candidate",
                       !foundPaths.contains(blocked.resolvingSymlinksInPath().path))
            }

            // Batch uninstall must sweep app DATA too (the reported bug):
            // fake .app + fake Application Support payload in a temp tree.
            do {
                let fm = FileManager.default
                let root = fm.temporaryDirectory
                    .appendingPathComponent("moppet-batch-\(UUID().uuidString)", isDirectory: true)
                let appURL = root.appendingPathComponent("Fake.app", isDirectory: true)
                let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
                try? fm.createDirectory(at: contents, withIntermediateDirectories: true)
                let info: [String: Any] = ["CFBundleIdentifier": "com.moppet.smoketest",
                                           "CFBundleName": "Fake"]
                (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
                let payload = contents.appendingPathComponent("MacOS/Fake")
                try? fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: payload.path, contents: Data(repeating: 1, count: 4096))
                defer { try? fm.removeItem(at: root) }

                let entry = UninstallEngine.AppEntry(
                    id: appURL.path, name: "Fake", url: appURL,
                    bundleID: "com.moppet.smoketest", bytes: 0)
                // Plan only: the engine's data sweep targets the REAL home
                // (Application Support/com.moppet.smoketest). Create that
                // payload so the assertion is about behaviour, then clean up.
                let homeData = fm.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/com.moppet.smoketest",
                                            isDirectory: true)
                let createdHomeData = !fm.fileExists(atPath: homeData.path)
                if createdHomeData {
                    try? fm.createDirectory(at: homeData, withIntermediateDirectories: true)
                    fm.createFile(atPath: homeData.appendingPathComponent("state.db").path,
                                  contents: Data(repeating: 2, count: 2048))
                }
                defer { if createdHomeData { try? fm.removeItem(at: homeData) } }

                let outcome = awaitSync {
                    await UninstallEngine.batchUninstall(
                        apps: [entry], sizes: [entry.id: 4096],
                        withData: true, appendRecord: false)
                }
                expect("uninstall batch: app bundle was removed",
                       !fm.fileExists(atPath: appURL.path) && outcome.trashed.count == 1)
                if createdHomeData {
                    expect("uninstall batch: app DATA is swept with the app",
                           !fm.fileExists(atPath: homeData.path) && outcome.relatedFiles > 0)
                }
                expect("uninstall batch: data bytes counted in the outcome",
                       outcome.relatedBytes > 0 || !createdHomeData)
            }

            // History records name their SOURCE menu (old files without the
            // field must still decode), and the uninstall deletability rule
            // must accept a bundle-scoped preference plist.
            do {
                let record = CleanRecord(date: Date(), sectionTitles: ["Browsers"],
                                         requestedBytes: 10, freedBytes: 10,
                                         itemCount: 1, items: [], source: .clean)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let data = try? encoder.encode(record),
                   let back = try? decoder.decode(CleanRecord.self, from: data) {
                    expect("history: source survives the JSON round-trip", back.source == .clean)
                } else {
                    expect("history: source survives the JSON round-trip", false, "encode/decode failed")
                }
                // Legacy record: no "source" key at all.
                let legacyJSON = #"{"id":"11111111-1111-1111-1111-111111111111","date":"2026-01-01T00:00:00Z","sectionTitles":["Analyze"],"requestedBytes":5,"freedBytes":5,"itemCount":1,"items":[]}"#
                let legacy = try? decoder.decode(CleanRecord.self, from: Data(legacyJSON.utf8))
                expect("history: legacy record without source still decodes",
                       legacy != nil && legacy?.source == nil)
                // Inference used by the History row for such records.
                expect("history: legacy record source is inferred from its section title",
                       legacy.map { resolvedSource($0) == .analyze } == true)

                // Bundle-scoped preferences are removable; the category as a
                // whole is not (batch uninstall used to skip them entirely).
                let home = FileManager.default.homeDirectoryForCurrentUser
                let prefFile = home.appendingPathComponent("Library/Preferences/com.example.app.plist")
                let rel = UninstallEngine.RelatedFile(url: prefFile, bytes: 1,
                                                      kind: "preferences", deletable: true)
                expect("uninstall: bundle-scoped preference plist is removable",
                       UninstallEngine.isDeletableRelated(rel, bundleID: "com.example.app"))
                expect("uninstall: another app's preference plist is not",
                       !UninstallEngine.isDeletableRelated(rel, bundleID: "com.other.app"))
                let prefDir = home.appendingPathComponent("Library/Preferences")
                let dirRel = UninstallEngine.RelatedFile(url: prefDir, bytes: 1,
                                                         kind: "preferences", deletable: true)
                expect("uninstall: the Preferences CATEGORY itself stays protected",
                       !UninstallEngine.isDeletableRelated(dirRel, bundleID: "com.example.app"))
            }

            // Dashboard lifetime totals come from the audit log: only
            // SUCCESSFUL items count, split by deletion mode, and failures
            // never inflate the number.
            do {
                let backup = HistoryStore.load()
                let date = Date()
                HistoryStore.save([
                    CleanRecord(date: date, sectionTitles: ["Test"], requestedBytes: 300,
                                freedBytes: 300, itemCount: 3, items: [
                        CleanRecordItem(path: "/tmp/a", bytes: 100, mode: .permanent,
                                        success: true, error: nil),
                        CleanRecordItem(path: "/tmp/b", bytes: 200, mode: .trash,
                                        success: true, error: nil),
                        CleanRecordItem(path: "/tmp/c", bytes: 900, mode: .permanent,
                                        success: false, error: "boom"),
                    ]),
                    CleanRecord(date: date.addingTimeInterval(-3600), sectionTitles: ["Test"],
                                requestedBytes: 50, freedBytes: 50, itemCount: 1, items: [
                        CleanRecordItem(path: "/tmp/d", bytes: 50, mode: .permanent,
                                        success: true, error: nil),
                    ]),
                ])
                let totals = HistoryStore.totals()
                expect("dashboard totals: runs counted",
                       totals.runs == 2)
                expect("dashboard totals: successful items only, split by mode",
                       totals.permanentBytes == 150 && totals.trashBytes == 200)
                expect("dashboard totals: total excludes failed outcomes",
                       totals.totalBytes == 350 && totals.itemCount == 3)
                expect("dashboard totals: last run is the newest record",
                       totals.lastRun.map { abs($0.timeIntervalSince(date)) < 1 } == true)
                expect("dashboard totals: recent runs oldest→newest",
                       totals.recentRuns.count == 2
                       && totals.recentRuns.first?.bytes == 50
                       && totals.recentRuns.last?.bytes == 300)
                HistoryStore.save(backup)
            }

            // bug_historystore-totals-mixed-legacy-undercount: a pre-item-
            // detail record carries no "items" key — it decodes with
            // items == [] and keeps its freedBytes (Models.swift:168). totals()
            // only applies the legacy freedBytes fallback when the WHOLE
            // history's totalBytes == 0 (CleanExecutor.swift:156-158), so mix
            // one legacy record with any newer record holding a successful
            // item and the gate is skipped: the old record's freedBytes
            // silently vanish from the lifetime "Cleaned so far". The
            // fallback must be per record — no successful items → its
            // freedBytes count.
            do {
                let backup = HistoryStore.load()
                defer { HistoryStore.save(backup) }
                let iso = ISO8601DateFormatter()
                let now = Date()
                let legacyJSON = """
                [{"date": "\(iso.string(from: now.addingTimeInterval(-3600)))", "sectionTitles": ["Legacy"],
                  "requestedBytes": 120, "freedBytes": 120, "itemCount": 2},
                 {"date": "\(iso.string(from: now))", "sectionTitles": ["New"],
                  "requestedBytes": 500, "freedBytes": 500, "itemCount": 1,
                  "items": [{"path": "/tmp/new", "bytes": 500, "mode": "permanent",
                             "success": true}]}]
                """
                try? Data(legacyJSON.utf8).write(to: HistoryStore.storageURL, options: .atomic)
                let records = HistoryStore.load()
                // Fixture control: the legacy record decodes with NO items
                // but its freedBytes intact — the exact shape a mixed old/new
                // history.json holds on disk.
                expect("bug_historystore-totals-mixed-legacy-undercount: fixture — the legacy record decodes items=[] with freedBytes kept",
                       records.count == 2
                       && records.contains { $0.items.isEmpty && $0.freedBytes == 120 })
                let totals = HistoryStore.totals()
                expect("bug_historystore-totals-mixed-legacy-undercount: mixed legacy+new history keeps the legacy record's freedBytes in lifetime totals",
                       totals.permanentBytes == 620,
                       "mixed history reports \(totals.permanentBytes) bytes — the legacy record's 120 freed bytes are dropped; only the new record's 500 count")
                // Control (passes today, must keep passing): a PURE legacy
                // history still falls back to summing freedBytes.
                let pureLegacyJSON = """
                [{"date": "\(iso.string(from: now.addingTimeInterval(-7200)))",
                  "sectionTitles": ["Old"], "requestedBytes": 70, "freedBytes": 70,
                  "itemCount": 1}]
                """
                try? Data(pureLegacyJSON.utf8).write(to: HistoryStore.storageURL, options: .atomic)
                let legacyTotals = HistoryStore.totals()
                expect("bug_historystore-totals-mixed-legacy-undercount: control — a pure legacy history still totals freedBytes",
                       legacyTotals.permanentBytes == 70,
                       "pure legacy history reports \(legacyTotals.permanentBytes) bytes")
            }

            // Bubble geometry: the measured card must fit the width it is
            // given at every size scale (a hardcoded 232pt cap once
            // overflowed the 200pt panel and clipped the text).
            do {
                let longLine = String(repeating: "汉", count: 80)   // far wider than any panel
                for panelWidth in [200.0, 250.0, 312.0] as [CGFloat] {
                    let width = PetView.bubbleWidth(for: longLine, maxWidth: panelWidth - 24)
                    expect("pet: bubble fits a \(Int(panelWidth))pt panel",
                           width <= panelWidth - 24 + 0.5)
                }
                let short = "OK"
                expect("pet: short messages keep a compact bubble",
                       PetView.bubbleWidth(for: short, maxWidth: 176) < 96)
                // The badge replaces the raw "✗" prefix; only a PREFIX marks
                // a failed turn, so an answer that merely mentions ✗ stays
                // neutral prose.
                expect("pet: error bubbles keep their badge tone",
                       PetBubbleTone(message: "✗ context overflow") == .error
                       && PetBubbleTone(message: "  ✗ trimmed") == .error
                       && PetBubbleTone(message: "the ✗ mark means no") == .neutral
                       && PetBubbleTone(message: "普通回答") == .neutral)
                // The badge consumes 28pt before the prose starts; a short
                // error must still get a card wide enough to avoid a skinny
                // one-word-per-line column.
                expect("pet: short errors reserve the badge gutter",
                       PetView.bubbleWidth(for: "✗ no", maxWidth: 460)
                       >= PetView.bubbleWidth(for: "no", maxWidth: 460) + 28)
                // Height estimate drives the panel's vertical growth; if it
                // under-reports, a long answer swallows the mole's strip (the
                // "pet disappeared" regression) — it must scale with content.
                let longAnswer = String(repeating: "很长的回答内容。", count: 60)
                expect("pet: height estimate scales with the answer",
                       PetView.bubbleHeight(for: short, width: 300) < 60
                       && PetView.bubbleHeight(for: longAnswer, width: 300) > 300)
                // The scroll fallback must be a CONCRETE height (a greedy
                // ScrollView stretched two-line bubbles to 190pt — measured).
                // Mirrored here so the constant cannot drift silently.
                expect("pet: bubble viewport is a bounded, non-zero cap",
                       PetView.bubbleHeightCap(panelHeight: 320) > 0
                       && PetView.bubbleHeightCap(panelHeight: 320) < 320)
            }

            // Bubble persistence: answers must NOT auto-hide (hideAfter 0 =
            // keep until the next say replaces it). This is the contract the
            // quick bar and the chat turn rely on.
            do {
                PetBus.shared.say("ANSWER-TEXT", state: .talking, hideAfter: 0)
                expect("pet: hideAfter 0 keeps the bubble up",
                       PetBus.shared.messageHideInterval == 0)
                expect("pet: the bubble carries the whole answer text",
                       PetBus.shared.message == "ANSWER-TEXT")
                PetBus.shared.say("PROGRESS", state: .scanning)
                expect("pet: announcements still auto-hide by default",
                       (PetBus.shared.messageHideInterval ?? PetBus.shared.autoHideInterval) > 0)
                PetBus.shared.settle()
            }

            // Pet states: every PetState must map to a bundled sticker
            // (sad/angry were dead code — errors showed no emotion), and
            // the sad pose must auto-settle via PetBus.
            for state in [PetState.idle, .thinking, .talking, .scanning,
                          .cleaning, .celebrating, .sleeping, .sad] {
                expect("pet: sticker exists for \(state)",
                       Stickers.image(for: state) != nil)
            }
            expect("pet: PetState has 8 cases",
                   [PetState.idle, .thinking, .talking, .scanning,
                    .cleaning, .celebrating, .sleeping, .sad].count == 8)

            // Model-controlled numeric params must be clamped, not trapped.
            let clampedHistory = executeSync("clean_history", args: ["limit": -1])
            expect("tools: negative limit does not crash", !clampedHistory.isEmpty)


            let fixture = fm.temporaryDirectory
                .appendingPathComponent("smoke-sizecache-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: fixture, withIntermediateDirectories: true)
            try? Data(repeating: 0, count: 65_536).write(to: fixture.appendingPathComponent("a.bin"))
            let first = ScanEngine.cachedSize(of: fixture)
            expect("size cache: first call measures and stores",
                   first.bytes > 0 && SizeCache.shared.lookup(fixture) != nil)
            let warm = ScanEngine.cachedSize(of: fixture)
            expect("size cache: unchanged path serves the cached summary",
                   warm == first, "\(warm.bytes) vs \(first.bytes)")

            // Content change bumps the directory mtime → entry invalidates
            // and only THIS path re-measures.
            try? Data(repeating: 0, count: 65_536).write(to: fixture.appendingPathComponent("b.bin"))
            expect("size cache: dir mtime change invalidates",
                   SizeCache.shared.lookup(fixture) == nil)
            let remeasured = ScanEngine.cachedSize(of: fixture)
            expect("size cache: changed path re-measures bigger",
                   remeasured.bytes > first.bytes, "\(remeasured.bytes) vs \(first.bytes)")

            // Deleting a file bumps the mtime of its OWN parent only —
            // directories further up keep their old mtime, so their cached
            // bytes looked "still valid" and Analyze kept showing the
            // pre-delete size for every ancestor until the 3-day TTL.
            // invalidate() must drop the whole chain, not just one entry.
            do {
                let kid = fixture.appendingPathComponent("kid", isDirectory: true)
                try? fm.createDirectory(at: kid, withIntermediateDirectories: true)
                try? Data(repeating: 0, count: 2_048)
                    .write(to: kid.appendingPathComponent("gone.bin"))
                _ = ScanEngine.cachedSize(of: kid)
                _ = ScanEngine.cachedSize(of: fixture)
                let bystander = fm.temporaryDirectory
                    .appendingPathComponent("smoke-bystander-\(UUID().uuidString)", isDirectory: true)
                try? fm.createDirectory(at: bystander, withIntermediateDirectories: true)
                // Empty dirs are never cached (cachedSize skips 0/0 summaries),
                // so the bystander needs real content to have an entry at all.
                try? Data(repeating: 0, count: 1_024)
                    .write(to: bystander.appendingPathComponent("keep.bin"))
                _ = ScanEngine.cachedSize(of: bystander)

                SizeCache.shared.invalidate(kid.appendingPathComponent("gone.bin"))
                expect("size cache: invalidate drops the deleted path's ancestor chain",
                       SizeCache.shared.lookup(kid) == nil
                       && SizeCache.shared.lookup(fixture) == nil)
                expect("size cache: invalidate leaves unrelated subtrees alone",
                       SizeCache.shared.lookup(bystander) != nil)
            }

            // Analyze delete must shrink every ancestor row IN MEMORY, not
            // just drop the deleted child: the user reported parent sizes
            // staying at their old value after a delete.
            do {
                let dir = fm.temporaryDirectory
                    .appendingPathComponent("smoke-analyze-\(UUID().uuidString)", isDirectory: true)
                let sub = dir.appendingPathComponent("sub", isDirectory: true)
                let deep = sub.appendingPathComponent("deep", isDirectory: true)
                try? fm.createDirectory(at: deep, withIntermediateDirectories: true)
                let target = deep.appendingPathComponent("victim.bin")
                try? Data(repeating: 0, count: 4_096).write(to: target)

                let victim = FileNode(url: target, bytes: 4_096, isDirectory: false, fileCount: 1)
                let deepNode = FileNode(url: deep, bytes: 4_096, isDirectory: true, fileCount: 1)
                deepNode.children = [victim]
                let subNode = FileNode(url: sub, bytes: 8_192, isDirectory: true, fileCount: 3)
                subNode.children = [deepNode]
                let rootNode = FileNode(url: dir, bytes: 12_288, isDirectory: true, fileCount: 5)
                rootNode.children = [subNode]
                var tree = [rootNode]

                expect("analyze: deletion is found in a nested layer",
                       FileNode.applyDeletion(id: victim.id, in: &tree))
                expect("analyze: deleted node leaves the tree",
                       deepNode.children.isEmpty)
                expect("analyze: direct parent shrinks by the deleted bytes",
                       deepNode.bytes == 0 && deepNode.fileCount == 0,
                       "\(deepNode.bytes)/\(deepNode.fileCount)")
                expect("analyze: grandparent and root shrink too",
                       subNode.bytes == 4_096 && rootNode.bytes == 8_192
                       && subNode.fileCount == 2 && rootNode.fileCount == 4,
                       "sub=\(subNode.bytes)/\(subNode.fileCount) root=\(rootNode.bytes)/\(rootNode.fileCount)")
                expect("analyze: deleting an unknown id is a no-op",
                       FileNode.applyDeletion(id: "nope", in: &tree) == false
                       && tree.count == 1)
                // The delete ring must never be pre-seeded outside the probe —
                // a permanently visible modal would block the whole page.
                expect("analyze: delete ring is not seeded without the debug flag",
                       AnalyzeView.debugSeed == nil)
            }

            // cachedTopChildren (Analyze fast-path): after a real pass every
            // child has a valid summary → snapshot with 0 misses; entries
            // measured but since-invalidated count as misses (partial
            // snapshots must NOT be served — they would hide folders).
            do {
                let layer = fm.temporaryDirectory
                    .appendingPathComponent("smoke-topchildren-\(UUID().uuidString)", isDirectory: true)
                try? fm.createDirectory(at: layer, withIntermediateDirectories: true)
                for name in ["kid1", "kid2"] {
                    let kid = layer.appendingPathComponent(name, isDirectory: true)
                    try? fm.createDirectory(at: kid, withIntermediateDirectories: true)
                    try? Data(repeating: 0, count: 2_048).write(to: kid.appendingPathComponent("data.bin"))
                }
                for kid in ["kid1", "kid2"] {
                    _ = ScanEngine.cachedSize(of: layer.appendingPathComponent(kid, isDirectory: true))
                }
                let snapshot = ScanEngine.cachedTopChildren(of: layer, limit: 10)
                expect("cachedTopChildren: full hit after a real pass",
                       snapshot.missed == 0 && snapshot.entries.count == 2,
                       "missed=\(snapshot.missed) entries=\(snapshot.entries.count)")
                // Invalidate one kid → the snapshot must refuse to serve
                // (missed > 0) instead of hiding that folder.
                try? Data(repeating: 0, count: 1_024).write(
                    to: layer.appendingPathComponent("kid1").appendingPathComponent("extra.bin"))
                let afterChange = ScanEngine.cachedTopChildren(of: layer, limit: 10)
                expect("cachedTopChildren: invalidation counts as miss (no partial serve)",
                       afterChange.missed > 0)
            }
        }

        // ---- Gap-analysis P0 engines (snapshots / Docker / Homebrew / orphans /
        // scheduler / export) — parsers exercised on fixtures, never on the
        // live system, and never executing destructive tools. ----
        do {
            // Snapshot list parsing: full mount names AND bare tokens,
            // deduped, newest first.
            let snapOutput = """
            Snapshot dates for /:
            com.apple.TimeMachine.2026-10-27-123456.local
            com.apple.TimeMachine.2026-10-26-020101.local
            2026-10-25-101112
            not-a-snapshot-line
            com.apple.TimeMachine.2026-10-27-123456.local
            """
            let snaps = SnapshotEngine.parseListOutput(snapOutput)
            expect("snapshots: parses 3 unique, newest first",
                   snaps.count == 3 && snaps[0].id == "2026-10-27-123456"
                   && snaps[2].id == "2026-10-25-101112")
            expect("snapshots: token extraction strict",
                   SnapshotEngine.extractSnapshotToken("com.apple.TimeMachine.2026-01-01-000000.local") == "2026-01-01-000000"
                   && SnapshotEngine.extractSnapshotToken("2026-01-01-000000") == "2026-01-01-000000"
                   && SnapshotEngine.extractSnapshotToken("garbage") == nil)
            expect("snapshots: date parses from token",
                   SnapshotEngine.date(from: "2026-10-27-123456") != nil
                   && SnapshotEngine.date(from: "nope") == nil)
            // One malformed token must never pass the delete guard.
            expect("snapshots: delete rejects non-tokens",
                   // can't call the throwing shell path in smoke; the guard
                   // is the same extractSnapshotToken check — assert its verdict.
                   SnapshotEngine.extractSnapshotToken("2026-13-99-999999") == nil)

            // Docker df NDJSON: the REAL Docker Desktop shape (Capitalized
            // types, string counts, human-size strings) plus legacy numeric
            // and lowercase variants — captured verbatim from the machine.
            let dockerJSON = """
            {"Active":"2","Reclaimable":"2.323GB (59%)","Size":"3.918GB","TotalCount":"3","Type":"Images"}
            {"Active":"0","Reclaimable":"131.1kB (100%)","Size":"131.1kB","TotalCount":"2","Type":"Containers"}
            {"Active":"1","Reclaimable":"0B (0%)","Size":"830.8kB","TotalCount":"1","Type":"Local Volumes"}
            {"Active":"0","Reclaimable":"408.4MB","Size":"1.018GB","TotalCount":"34","Type":"Build Cache"}
            """
            let usage = DockerEngine.parseDFJSONL(dockerJSON)
            expect("docker: real df shape parses (Capitalized types, string counts, human sizes)",
                   usage.imagesCount == 3 && usage.imagesBytes == 3_918_000_000
                   && usage.containersCount == 2 && usage.containersBytes == 131_100
                   && usage.volumesCount == 1 && usage.volumesBytes == 830_800
                   && usage.cacheCount == 34 && usage.cacheBytes == 1_018_000_000,
                   "\(usage.totalBytes)")
            expect("docker: totals sum",
                   usage.totalBytes == 3_918_000_000 + 131_100 + 830_800 + 1_018_000_000)
            // Legacy/variant shapes must keep parsing.
            let legacyDockerJSON = """
            {"Type":"images","Images":4,"Size":3200000000}
            {"Type":"containers","Containers":7,"Size":"1024000000"}
            {"Type":"local Volumes","Volumes":2,"Size":512000000}
            {"Type":"build-cache","BuildCache":11,"Size":"2048000000"}
            """
            let legacyUsage = DockerEngine.parseDFJSONL(legacyDockerJSON)
            expect("docker: legacy lowercase/numeric variant parses",
                   legacyUsage.imagesCount == 4 && legacyUsage.imagesBytes == 3_200_000_000
                   && legacyUsage.cacheCount == 11 && legacyUsage.cacheBytes == 2_048_000_000)
            expect("docker: human-size parser handles units and suffixes",
                   DockerEngine.parseHumanBytes("0B") == 0
                   && DockerEngine.parseHumanBytes("131.1kB") == 131_100
                   && DockerEngine.parseHumanBytes("2.243GB") == 2_243_000_000
                   && DockerEngine.parseHumanBytes("1,024 MB") == 1_024_000_000
                   && DockerEngine.parseHumanBytes("990.2MB (44%)") == 990_200_000
                   && DockerEngine.parseHumanBytes("garbage") == 0)

            // Homebrew preview: "Would remove:" block + human-size parser.
            let brewOutput = """
            Warning: some tap warning line
            Would remove:
            /opt/homebrew/Cellar/foo/1.0 (12 files, 3.5MB)
            /opt/homebrew/Cellar/bar/2.0 (1,004 files, 75.5MB)
            /opt/homebrew/Cellar/baz/3.0 (2 files, 900KB)
            ==> Nothing else
            """
            let brew = HomebrewEngine.parseCleanupPreview(brewOutput)
            expect("homebrew: preview parses 3 lines",
                   brew.lines.count == 3 && brew.lines[0].contains("foo/1.0"))
            expect("homebrew: sizes sum (3.5MB + 75.5MB + 900KB)",
                   brew.totalBytes == 3_500_000 + 75_500_000 + 900_000,
                   "\(brew.totalBytes)")
            expect("homebrew: size parser handles GB/B",
                   HomebrewEngine.parseHumanSize(in: "(1.25GB)") == 1_250_000_000
                   && HomebrewEngine.parseHumanSize(in: "(512B)") == 512
                   && HomebrewEngine.parseHumanSize(in: "no size here") == 0)

            // Modern Homebrew (4+/7+) prints "Would remove: <path> (<size>)"
            // on ONE line — the old parser only understood the legacy
            // header-then-paths layout and returned empty for this.
            let modern = """
            Warning: Skipping foo: most recent version not installed
            Would remove: /opt/homebrew/Cellar/pcre2/10.47_1 (244 files, 7.3MB)
            Would remove (empty directory): /opt/homebrew/share/Library/Caches/Yarn
            Would remove: /Users/x/Library/Caches/Homebrew/opencode--2.1.2 (88.5MB)
            """
            let modernPreview = HomebrewEngine.parseCleanupPreview(modern)
            expect("homebrew: modern one-line format parses",
                   modernPreview.lines.count == 3
                   && modernPreview.totalBytes == 7_300_000 + 88_500_000,
                   "\(modernPreview.lines.count) lines / \(modernPreview.totalBytes) B")

            // Orphan residue classification (pure rules — no disk walk).
            expect("orphans: bundle id extraction",
                   OrphanResidueEngine.bundleID(fromEntryName: "com.example.app") == "com.example.app"
                   && OrphanResidueEngine.bundleID(fromEntryName: "com.example.app.plist") == "com.example.app"
                   && OrphanResidueEngine.bundleID(fromEntryName: "com.example.app.savedState") == "com.example.app")
            expect("orphans: ByHost plist collapses to the bundle id",
                   OrphanResidueEngine.bundleID(fromEntryName: "com.example.app.A1B2C3D4.plist") == "com.example.app")
            expect("orphans: non-reverse-DNS names rejected",
                   OrphanResidueEngine.bundleID(fromEntryName: "notabundle") == nil
                   && OrphanResidueEngine.bundleID(fromEntryName: "readme.txt") == nil)
            expect("orphans: vendor helpers of installed apps are kept",
                   OrphanResidueEngine.belongsToInstalledApp("com.google.Keystone",
                       installedIDs: ["com.google.Chrome"])
                   && OrphanResidueEngine.belongsToInstalledApp("com.example.app.helper",
                       installedIDs: ["com.example.app"]))
            expect("orphans: unrelated ids are NOT kept",
                   !OrphanResidueEngine.belongsToInstalledApp("com.unknown.thing",
                       installedIDs: ["com.google.Chrome"]))
            expect("orphans: Apple-owned never reported",
                   OrphanResidueEngine.isSystemOwned("com.apple.sandboxd")
                   && !OrphanResidueEngine.isSystemOwned("com.example.app"))
            expect("orphans: updater ids protected by default",
                   OrphanResidueEngine.builtinProtectedIDs.contains("com.google.Keystone"))
            // Preferences deletability: bundle-scoped plist exempt, the
            // category and unrelated plists are not.
            let orphanPref = SafetyGuard.home
                .appendingPathComponent("Library/Preferences/com.deadapp.example.plist")
            expect("orphans: bundle-scoped preference plist deletable",
                   OrphanResidueEngine.deletable(orphanPref, bundleID: "com.deadapp.example"))
            expect("orphans: unrelated preference plist NOT deletable",
                   !OrphanResidueEngine.deletable(orphanPref, bundleID: "com.other.app"))

            // Scheduler: generated plists are VALID launchd XML (launchd
            // rejects JSON), carry the headless flag, and clamp bad values.
            let dailyPlist = Scheduler.plistXML(
                settings: Scheduler.Settings(enabled: true, frequency: .daily, weekday: 1, hour: 3),
                executablePath: "/usr/local/bin/Moppet")
            let dailyObj = try? PropertyListSerialization.propertyList(
                from: Data(dailyPlist.utf8), options: [], format: nil) as? [String: Any]
            let dailyArgs = (dailyObj?["ProgramArguments"] as? [String]) ?? []
            expect("scheduler: daily plist is valid XML with the headless flag",
                   dailyObj?["Label"] as? String == "com.moppet.schedule"
                   && dailyArgs.count == 2 && dailyArgs[1] == "--scheduled-clean"
                   && dailyArgs[0] == "/usr/local/bin/Moppet")
            let dailyCal = dailyObj?["StartCalendarInterval"] as? [String: Any]
            expect("scheduler: daily has Hour but no Weekday",
                   (dailyCal?["Hour"] as? Int) == 3 && dailyCal?["Weekday"] == nil)
            let weeklyPlist = Scheduler.plistXML(
                settings: Scheduler.Settings(enabled: true, frequency: .weekly, weekday: 2, hour: 23),
                executablePath: "/usr/local/bin/Moppet")
            let weeklyCal = ((try? PropertyListSerialization.propertyList(
                from: Data(weeklyPlist.utf8), options: [], format: nil)) as? [String: Any])?["StartCalendarInterval"] as? [String: Any]
            expect("scheduler: weekly carries Weekday (translated to launchd) and clamps Hour",
                   (weeklyCal?["Weekday"] as? Int) == 1 && (weeklyCal?["Hour"] as? Int) == 23)
            let bogusPlist = Scheduler.plistXML(
                settings: Scheduler.Settings(enabled: true, frequency: .weekly, weekday: 9, hour: 77),
                executablePath: "/usr/local/bin/Moppet")
            let bogusCal = ((try? PropertyListSerialization.propertyList(
                from: Data(bogusPlist.utf8), options: [], format: nil)) as? [String: Any])?["StartCalendarInterval"] as? [String: Any]
            expect("scheduler: hour/weekday clamped into launchd range",
                   (bogusCal?["Hour"] as? Int) == 23 && (bogusCal?["Weekday"] as? Int) == 6)
            // bug_scheduler-weekday-launchd-off-by-one: the app's weekday
            // convention is 1=Sunday…7=Saturday (SettingsView.swift weekdayName
            // builds its picker from that array), but launchd's
            // StartCalendarInterval.Weekday counts 0 AND 7 as Sunday,
            // 1=Monday…6=Saturday (man launchd.plist: "0 and 7 are Sunday").
            // plistXML must TRANSLATE app→launchd, not pass the value through:
            // as written, the user's Sunday fires on Monday and their Saturday
            // fires on Sunday — every weekly clean lands one day late.
            let launchdWeekdays = (1...7).map { day -> Int in
                let xml = Scheduler.plistXML(
                    settings: Scheduler.Settings(enabled: true, frequency: .weekly, weekday: day, hour: 3),
                    executablePath: "/usr/local/bin/Moppet")
                let obj = (try? PropertyListSerialization.propertyList(
                    from: Data(xml.utf8), options: [], format: nil)) as? [String: Any]
                return ((obj?["StartCalendarInterval"] as? [String: Any])?["Weekday"] as? Int) ?? -99
            }
            expect("bug_scheduler-weekday-launchd-off-by-one: app weekdays 1=Sun…7=Sat are translated into launchd's 0/7=Sunday convention",
                   launchdWeekdays == [0, 1, 2, 3, 4, 5, 6],
                   "plist carries \(launchdWeekdays) — identity passthrough fires one day late")
            // bug_scheduler-weekday-hour-describe-plist-diverge: corrupt /
            // externally-written settings reach BOTH plistXML and describe
            // unvalidated (Settings.load() decodes any persisted Int — pinned
            // by the scheduler-describe-weekday-index-crash probe), but each
            // site applies its own guard: plistXML clamps hour and weekday
            // into launchd's range (Scheduler.swift:73/:79) while describe
            // shows the raw hour (Scheduler.swift:145) and falls weekday back
            // to the default Sunday (Scheduler.swift:153). One corrupt input,
            // two different meanings: the Settings row advertises "Every
            // Sunday at 25:00" while launchd actually fires Saturday 23:00.
            // describe must display what the plist schedules — the same
            // max(0, min(weekday-1, 6)) day and max(0, min(hour, 23)) hour.
            do {
                func scheduledCalendar(_ settings: Scheduler.Settings) -> [String: Any] {
                    (((try? PropertyListSerialization.propertyList(
                        from: Data(Scheduler.plistXML(
                            settings: settings, executablePath: "/usr/local/bin/Moppet").utf8),
                        options: [], format: nil)) as? [String: Any])?["StartCalendarInterval"]
                        as? [String: Any]) ?? [:]
                }
                let weekdayNames = [L("Sunday"), L("Monday"), L("Tuesday"), L("Wednesday"),
                                    L("Thursday"), L("Friday"), L("Saturday")]
                let corruptWeekday = Scheduler.Settings(
                    enabled: true, frequency: .weekly, weekday: 9, hour: 3)
                let launchdDay = (scheduledCalendar(corruptWeekday)["Weekday"] as? Int) ?? -99
                // Control pinning the plist side (Scheduler.swift:79, also
                // asserted by the bogus-plist expect above); the day-name
                // expect below compares against whatever launchd Weekday the
                // plist actually carries, not a failed lookup.
                expect("bug_scheduler-weekday-hour-describe-plist-diverge: precondition — weekday 9 is scheduled as launchd Weekday 6 (Saturday)",
                       launchdDay == 6, "plist carries Weekday \(launchdDay)")
                let firedDay = (0...6).contains(launchdDay)
                    ? weekdayNames[launchdDay] : "Weekday \(launchdDay)"
                expect("bug_scheduler-weekday-hour-describe-plist-diverge: weekly weekday 9 — describe names the day launchd fires (Saturday), not the fallback Sunday",
                       Scheduler.describe(corruptWeekday)
                           == String(format: L("Every %@ at %@"),
                                     firedDay, String(format: "%02d:00", 3)),
                       "describe shows \(Scheduler.describe(corruptWeekday)); launchd fires \(firedDay) at 03:00")
                for bad in [25, -3] {
                    let corruptHour = Scheduler.Settings(
                        enabled: true, frequency: .daily, weekday: 1, hour: bad)
                    let launchdHour = (scheduledCalendar(corruptHour)["Hour"] as? Int) ?? -99
                    expect("bug_scheduler-weekday-hour-describe-plist-diverge: daily hour \(bad) — describe shows the hour launchd fires (\(String(format: "%02d:00", launchdHour))), not the raw value",
                           Scheduler.describe(corruptHour)
                               == String(format: L("Every day at %@"),
                                         String(format: "%02d:00", launchdHour)),
                           "describe shows \(Scheduler.describe(corruptHour)); launchd fires \(String(format: "%02d:00", launchdHour))")
                }
            }

            // The safe set is permanent-only, non-deep, never the Trash.
            let safeItems = Scheduler.safeCleanItems()
            expect("scheduler: safe set is permanent/non-deep/no-trash",
                   !safeItems.isEmpty
                   && safeItems.allSatisfy { $0.mode == .permanent && $0.deepExtensions == nil && $0.id != "trash" })

            // History export: CSV round shape + JSON round-trip.
            let exportRecord = CleanRecord(
                date: Date(timeIntervalSince1970: 1_770_000_000),
                sectionTitles: ["Clean", "Big, \"quoted\" section"],
                requestedBytes: 300, freedBytes: 200, itemCount: 2,
                items: [
                    CleanRecordItem(path: "/tmp/a,b.csv", bytes: 100, mode: .permanent,
                                    success: true, error: nil),
                    CleanRecordItem(path: "/tmp/b", bytes: 200, mode: .trash,
                                    success: false, error: "said \"no\""),
                ], source: .hogs)
            let csv = HistoryStore.csvExport(records: [exportRecord])
            expect("export: CSV has header and rows",
                   csv.hasPrefix("\u{FEFF}run_date,run_source,run_sections,path,bytes,mode,success,error\n")
                   && csv.contains("hogs"))
            expect("export: CSV quotes commas and quotes",
                   csv.contains("\"/tmp/a,b.csv\"")
                   && csv.contains("\"said \"\"no\"\"\""))
            // RFC 4180: a lone CR inside a field must also trigger quoting —
            // an unquoted CR breaks the row shape for CR-aware readers.
            let crRecord = CleanRecord(
                date: Date(timeIntervalSince1970: 1_770_000_000),
                sectionTitles: ["CR\rsection"],
                requestedBytes: 10, freedBytes: 10, itemCount: 1,
                items: [CleanRecordItem(path: "/tmp/cr", bytes: 10, mode: .permanent,
                                        success: false, error: "failed\rbad")],
                source: .hogs)
            let crCSV = HistoryStore.csvExport(records: [crRecord])
            expect("export: CSV quotes fields containing CR",
                   crCSV.contains("\"CR\rsection\"")
                   && crCSV.contains("\"failed\rbad\""))
            let csvRows = csv.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")
            expect("export: CSV one row per item", csvRows.count == 3)
            let jsonDecoder = JSONDecoder()
            jsonDecoder.dateDecodingStrategy = .iso8601
            let jsonBack = try? jsonDecoder.decode(
                [CleanRecord].self, from: HistoryStore.jsonExport(records: [exportRecord]))
            expect("export: JSON round-trips",
                   jsonBack?.count == 1 && jsonBack?[0].items.count == 2
                   && jsonBack?[0].source == .hogs)
            // PDF report: readable text with run + path rows (marks included).
            let pdfReport = HistoryView.buildPDFReport([exportRecord])
            expect("export: PDF report carries runs, paths and failure marks",
                   pdfReport.contains("hogs")
                   && pdfReport.contains("/tmp/a,b.csv")
                   && pdfReport.contains("✗ [") && pdfReport.contains("✓ ["))

            // bug_export-csv-no-bom-excel-mojibake: the CSV export is
            // BOM-less UTF-8 (CleanExecutor.swift:209-238 builds bare rows,
            // HistoryView.swift:253-254 writes plain .utf8), but the audited
            // fields are routinely CJK — localized section titles, user
            // paths, error strings — and Excel reads BOM-less UTF-8 CSV as
            // its legacy ANSI/MacRoman code page, so every non-ASCII field
            // in the exported audit log renders as mojibake. Contract under
            // test: the string csvExport RETURNS starts with U+FEFF
            // (Numbers/Excel/pandas all strip it), leaving the write call
            // untouched. Literal CJK fields keep the fixture independent of
            // the run environment's locale.
            let bomRecord = CleanRecord(
                date: Date(timeIntervalSince1970: 1_770_000_000),
                sectionTitles: ["大文件", "清理报告"],
                requestedBytes: 10, freedBytes: 10, itemCount: 1,
                items: [CleanRecordItem(path: "/Users/测试/文档/大文件.bin", bytes: 10,
                                        mode: .trash, success: false, error: "文件被占用")],
                source: .largeFiles)
            let bomCSV = HistoryStore.csvExport(records: [bomRecord])
            expect("bug_export-csv-no-bom-excel-mojibake: csvExport starts with a UTF-8 BOM (U+FEFF) so Excel detects UTF-8 for CJK audit fields",
                   bomCSV.hasPrefix("\u{FEFF}run_date,"),
                   "csvExport's first char is U+\(String((bomCSV.first?.unicodeScalars.first?.value ?? 0), radix: 16).uppercased()) — BOM-less UTF-8 sends Excel to its legacy ANSI/MacRoman code page")

            // New tool registrations + destructive flags.
            expect("tools: hogs/orphan tools registered",
                   ToolRegistry.tool(named: "scan_space_hogs") != nil
                   && ToolRegistry.tool(named: "scan_orphans") != nil)
            expect("tools: hog mutations are destructive",
                   ToolRegistry.tool(named: "delete_local_snapshots")?.destructive == true
                   && ToolRegistry.tool(named: "docker_prune")?.destructive == true
                   && ToolRegistry.tool(named: "brew_cleanup")?.destructive == true
                   && ToolRegistry.tool(named: "clean_orphans")?.destructive == true)
            // New record sources render a badge (icon + localized title).
            for source in [RecordSource.largeFiles, .orphans, .hogs, .scheduled] {
                expect("history: source badge for \(source.rawValue)",
                       !source.icon.isEmpty && !source.title.isEmpty)
            }

            // Shell timeout guard: a hung child (tmutil did, for real) must
            // throw instead of wedging the caller forever.
            do {
                let slowStart = Date()
                let timedOut: String? = awaitSync {
                    try? await OptimizeEngine.shell("sleep 30", timeout: 1)
                }
                let elapsed = Date().timeIntervalSince(slowStart)
                expect("shell: timeout fires around 1s",
                       timedOut == nil && elapsed < 6 && elapsed >= 0.9,
                       String(format: "%.1fs", elapsed))
            }
            let fast: String = awaitSync {
                do {
                    let out = try await OptimizeEngine.shell("echo ok", timeout: 10)
                    return "OK: \(out.trimmingCharacters(in: .whitespacesAndNewlines))"
                } catch {
                    return "ERR: \((error as NSError).code) \(error.localizedDescription)"
                }
            }
            expect("shell: fast command unaffected", fast == "OK: ok", fast)
            let failing: String? = awaitSync { try? await OptimizeEngine.shell("exit 3", timeout: 10) }
            expect("shell: non-zero exit still throws", failing == nil)

            // Permissions probe runs and answers a Bool (the TCC read may
            // succeed or fail on this machine — both are valid).
            let fda = Permissions.hasFullDiskAccess
            expect("permissions: FDA probe returns a stable Bool",
                   fda == Permissions.hasFullDiskAccess)

            // MARK: Network measurement statistics (pure — no sockets)
            //
            // The probe's conclusions are only as good as these aggregates: a
            // median that silently takes the wrong element, or a MAD that
            // measures spread around the mean, would make every "improved by
            // 12%" claim a fiction. Pinned here so the maths cannot drift.

            expect("net: median odd count",
                   NetworkEngine.median([1, 2, 30]) == 2,
                   "\(NetworkEngine.median([1, 2, 30]))")
            expect("net: median even count averages the middle pair",
                   NetworkEngine.median([10, 20, 30, 40]) == 25,
                   "\(NetworkEngine.median([10, 20, 30, 40]))")
            // 4 of 5 samples at 10ms, one outlier at 1000ms: the median must
            // ignore the outlier — that is the entire reason it is used
            // instead of the mean.
            expect("net: median resists a single outlier",
                   NetworkEngine.median([10, 10, 10, 10, 1000]) == 10,
                   "\(NetworkEngine.median([10, 10, 10, 10, 1000]))")

            let stats = NetworkEngine.Stats.of([10, 10, 10, 20, 100])
            expect("net: stats carry n", stats?.n == 5, "\(stats?.n ?? -1)")
            expect("net: stats median", stats?.median == 10, "\(stats?.median ?? -1)")
            // Deviations are 0,0,0,10,90 → median deviation 0.
            expect("net: stats MAD around the median", stats?.mad == 0,
                   "\(stats?.mad ?? -1)")
            expect("net: stats p95 lands on the upper tail",
                   stats?.p95 == 100, "\(stats?.p95 ?? -1)")
            expect("net: empty sample set yields no stats", NetworkEngine.Stats.of([]) == nil)
            expect("net: negative readings are dropped",
                   NetworkEngine.Stats.of([-5, 10])?.n == 1)
            // A failed measurement that leaks in as NaN/inf must never reach
            // the aggregates: one NaN turns median, MAD and the whole verdict
            // into NaN, and `NaN > mdd` is false — the verdict would silently
            // read "unchanged" forever.
            expect("net: NaN readings are dropped",
                   NetworkEngine.Stats.of([.nan, 10])?.n == 1,
                   "\(NetworkEngine.Stats.of([.nan, 10])?.n ?? -1)")
            expect("net: all-NaN input yields no stats",
                   NetworkEngine.Stats.of([.nan, .nan]) == nil)
            expect("net: infinity is dropped too",
                   NetworkEngine.Stats.of([.infinity, 12])?.n == 1)
            // Empty input must be safe, not crash: median/percentile index into
            // the array.
            expect("net: median of empty input is safe",
                   NetworkEngine.median([]) == 0 && NetworkEngine.percentile([], 0.95) == 0)

            // Amplification is TLS ÷ TCP; a zero/absent TCP must not divide by
            // zero into infinity and then render as "inf×" in the report.
            let sample = NetworkEngine.PhaseSample(dns: 1, tcp: 0, tls: 900, ttfb: 5,
                                                   total: 900, httpVersion: "h1.1")
            expect("net: amplification guards a zero TCP",
                   sample.handshakeAmplification == nil)
            let amplified = NetworkEngine.PhaseSample(dns: 1, tcp: 2, tls: 2000, ttfb: 5,
                                                      total: 2002, httpVersion: "h1.1")
            expect("net: amplification is TLS over TCP",
                   amplified.handshakeAmplification == 1000,
                   "\(amplified.handshakeAmplification ?? -1)")

            // MARK: Network reference frame (the part that decides "did it work")
            //
            // These are the assertions that keep the product honest. A pipeline
            // that answers "unchanged" to everything is useless; one that
            // answers "improved" to noise is a lie. Both failure modes are
            // pinned below with synthetic numbers, so the decision logic is
            // proven without touching a socket.

            // 1. Clear signal, low noise → improved.
            expect("net ref: clear improvement is detected",
                   NetworkReference.verdict(delta: -200, sigma: 5, n: 10, baseline: 500) == .improved)
            // 2. Same magnitude, wrong direction → regressed.
            expect("net ref: regression is detected",
                   NetworkReference.verdict(delta: 200, sigma: 5, n: 10, baseline: 500) == .regressed)
            // 3. Delta inside the noise band → unchanged.
            expect("net ref: change inside the noise band is unchanged",
                   NetworkReference.verdict(delta: -2, sigma: 10, n: 10, baseline: 500) == .unchanged)
            // 4. Not enough samples → inconclusive, never a guess.
            expect("net ref: four samples cannot conclude",
                   NetworkReference.verdict(delta: -200, sigma: 1, n: 4, baseline: 500) == .inconclusive)
            // 5. Statistically real but practically meaningless: 1ms off a
            //    1000ms baseline is under the 3% floor.
            expect("net ref: sub-3% change is not reported as improvement",
                   NetworkReference.verdict(delta: -1, sigma: 0.05, n: 20, baseline: 1000) == .unchanged)

            // 6. Paired test with a real, uniform improvement.
            let improvedPair = NetworkReference.paired(before: [500, 510, 495, 505, 500],
                                          after: [300, 305, 295, 302, 298],
                                          metric: "ttfb")
            expect("net ref: paired run reports improvement",
                   improvedPair?.verdict == .improved,
                   "\(improvedPair?.verdict.rawValue ?? "nil")")

            // 7. The important one: the *control* moved by the same amount, so
            //    the improvement belongs to the network, not to the change.
            //    Without this subtraction every "optimisation" tested on a
            //    quiet evening would look brilliant.
            let absorbed = NetworkReference.paired(before: [500, 500, 500, 500, 500],
                                      after: [300, 300, 300, 300, 300],
                                      controlBefore: [20, 20, 20, 20, 20],
                                      controlAfter: [-180, -180, -180, -180, -180],
                                      metric: "ttfb")
            expect("net ref: control drift is subtracted from the result",
                   absorbed?.verdict == .unchanged,
                   "\(absorbed?.verdict.rawValue ?? "nil") delta=\(absorbed?.delta ?? -1)")

            // 8. Robust sigma ignores a single stall.
            expect("net ref: one outlier does not inflate sigma",
                   NetworkReference.robustSigma([10, 10, 10, 10, 10, 5000]) < 1,
                   "\(NetworkReference.robustSigma([10, 10, 10, 10, 10, 5000]))")

            // 9. Unpaired path (config changes cannot be flipped back and forth).
            let unpaired = NetworkReference.unpaired(before: [500, 505, 495, 510, 500],
                                        after: [300, 305, 295, 302, 298],
                                        metric: "ttfb")
            expect("net ref: unpaired run reports improvement",
                   unpaired?.verdict == .improved,
                   "\(unpaired?.verdict.rawValue ?? "nil")")

            // 10. SYN retransmission detection must be relative to the link's
            //     own baseline. The absolute 1s±25% version called a normal
            //     900ms connect a retry — pinned here so it cannot come back.
            expect("net: SYN retry detected against a fast baseline",
                   NetworkEngine.synRetryCount([4.1, 4.3, 1004, 4.2, 3004]) == 2,
                   "\(NetworkEngine.synRetryCount([4.1, 4.3, 1004, 4.2, 3004]))")
            expect("net: a slow link is not a SYN retry",
                   NetworkEngine.synRetryCount([900, 905, 895, 910, 900]) == 0,
                   "\(NetworkEngine.synRetryCount([900, 905, 895, 910, 900]))")
            expect("net: two samples cannot claim a retry",
                   NetworkEngine.synRetryCount([4, 1004]) == 0)

            // 11. `route(8)` output parsing: the MTU lives in a table column,
            //     not a key, and the parser must find it by header name.
            let routeSample = """
               route to: default
            destination: default
                   mask: default
                gateway: 192.168.0.1
              interface: en11
                  flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
             recvpipe  sendpipe  ssthresh  rtt,msec    rttvar  hopcount      mtu     expire
                   0         0         0         0         0         0      1500         0
            """
            let parsedRoute = NetworkProbeCLI.parseRoute(routeSample)
            expect("net: route parser reads interface/gateway",
                   parsedRoute.interface == "en11" && parsedRoute.gateway == "192.168.0.1",
                   "\(parsedRoute.interface ?? "nil")/\(parsedRoute.gateway ?? "nil")")
            expect("net: route parser reads MTU from the column, not a key",
                   parsedRoute.mtu == 1500, "\(parsedRoute.mtu ?? -1)")

            // 12. Storage round-trip: a sample written now must read back with
            //     the same numbers, or history silently drifts.
            let stamp = Date(timeIntervalSince1970: 1_700_000_000)
            let sampleRecord = NetworkReference.StoredSample(at: stamp, interface: "selftest",
                                                ssid: nil, hour: 3, host: "selftest.invalid",
                                                dns: 1, tcp: 2, tls: 3, ttfb: 4)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let roundTripped = (try? encoder.encode(sampleRecord))
                .flatMap { try? decoder.decode(NetworkReference.StoredSample.self, from: $0) }
            expect("net ref: stored sample round-trips",
                   roundTripped?.ttfb == 4 && roundTripped?.hour == 3)

            // 13. Optimizer parsers and plans (pure): the write path refuses
            //     to run unless these build the exact command strings, so
            //     they are pinned the same way the probe's parsers are. The
            //     rollback is the dangerous half — a wrong restore edits the
            //     user's DNS twice — hence the exact-string assertions.
            let servicesSample = """
               (1) Ethernet
               (Hardware Port: Ethernet, Device: en0)

               (2) Wi-Fi
               (Hardware Port: Wi-Fi, Device: en11)

               (*) USB 10/100/1000 LAN
               (Hardware Port: USB 10/100/1000 LAN, Device: en5)
               """
            let parsedServices = NetworkOptimizer.parseServices(servicesSample)
            expect("net fix: service parser reads names, devices and the (*) disabled mark",
                   parsedServices.count == 3
                   && parsedServices[1].name == "Wi-Fi" && parsedServices[1].device == "en11"
                   && !parsedServices[1].disabled
                   && parsedServices[2].name == "USB 10/100/1000 LAN" && parsedServices[2].disabled,
                   "\(parsedServices.map { "\($0.name)/\($0.device)/\($0.disabled)" })")
            expect("net fix: DNS parser reads a configured list",
                   NetworkOptimizer.parseDNS("1.1.1.1\n8.8.8.8") == ["1.1.1.1", "8.8.8.8"])
            // "There aren't any DNS Servers" means DHCP — a distinct state that
            // the rollback must restore verbatim, so it decodes to empty.
            expect("net fix: DNS parser maps 'no servers set' to DHCP-empty",
                   NetworkOptimizer.parseDNS("There aren't any DNS Servers set on Wi-Fi.").isEmpty)
            expect("net fix: PAC parser reads URL + enabled",
                   NetworkOptimizer.parsePAC(
                       "URL: http://127.0.0.1:1089/proxy.pac\nEnabled: Yes")
                       == (url: "http://127.0.0.1:1089/proxy.pac", enabled: true))
            expect("net fix: PAC parser reads the disabled state",
                   NetworkOptimizer.parsePAC("URL: (null)\nEnabled: No").enabled == false)
            expect("net fix: address validator accepts v4/v6, rejects junk and injection",
                   NetworkOptimizer.isValidAddress("1.1.1.1")
                   && NetworkOptimizer.isValidAddress("2606:4700:4700::1111")
                   && !NetworkOptimizer.isValidAddress("999.1.1.1")
                   && !NetworkOptimizer.isValidAddress("example.com")
                   && !NetworkOptimizer.isValidAddress("1.1.1.1; rm -rf /"))
            expect("net fix: service-name validator rejects quoting and empties",
                   NetworkOptimizer.isSafeServiceName("Wi-Fi")
                   && !NetworkOptimizer.isSafeServiceName("Wi\"Fi")
                   && !NetworkOptimizer.isSafeServiceName("Wi\\Fi")
                   && !NetworkOptimizer.isSafeServiceName(""))

            let wifi = NetworkOptimizer.Service(name: "Wi-Fi", device: "en11", disabled: false)
            let dhcpPlan = NetworkOptimizer.plan(action: .dnsSwitch, service: wifi,
                                                 device: "en11", target: ["8.8.8.8"],
                                                 currentDNS: [])
            expect("net fix: dns plan applies the target servers",
                   dhcpPlan.applyCommands == ["networksetup -setdnsservers \"Wi-Fi\" 8.8.8.8"],
                   "\(dhcpPlan.applyCommands)")
            expect("net fix: dns rollback restores Empty when state was DHCP",
                   dhcpPlan.rollbackCommands == ["networksetup -setdnsservers \"Wi-Fi\" Empty"],
                   "\(dhcpPlan.rollbackCommands)")
            let staticPlan = NetworkOptimizer.plan(action: .dnsSwitch, service: wifi,
                                                   device: "en11", target: ["8.8.8.8"],
                                                   currentDNS: ["1.1.1.1"])
            expect("net fix: dns rollback restores the previous servers, not Empty",
                   staticPlan.rollbackCommands == ["networksetup -setdnsservers \"Wi-Fi\" 1.1.1.1"],
                   "\(staticPlan.rollbackCommands)")
            expect("net fix: dns plan warns when already at the target",
                   !NetworkOptimizer.plan(action: .dnsSwitch, service: wifi, device: "en11",
                                          target: ["1.1.1.1"],
                                          currentDNS: ["1.1.1.1"]).warnings.isEmpty)
            expect("net fix: dns plan rejects non-IP targets",
                   !NetworkOptimizer.plan(action: .dnsSwitch, service: wifi, device: "en11",
                                          target: ["example.com"],
                                          currentDNS: []).warnings.isEmpty)
            let proxyPlan = NetworkOptimizer.plan(action: .proxyOff, service: wifi,
                                                  device: "en11", target: [], currentDNS: [],
                                                  currentPAC: (url: "http://127.0.0.1:1089/proxy.pac",
                                                               enabled: true))
            expect("net fix: proxy plan turns PAC off and back on (URL survives)",
                   proxyPlan.applyCommands == ["networksetup -setautoproxystate \"Wi-Fi\" off"]
                   && proxyPlan.rollbackCommands == ["networksetup -setautoproxystate \"Wi-Fi\" on"],
                   "\(proxyPlan.applyCommands) / \(proxyPlan.rollbackCommands)")
            expect("net fix: proxy plan warns when PAC is already off",
                   !NetworkOptimizer.plan(action: .proxyOff, service: wifi, device: "en11",
                                          target: [], currentDNS: []).warnings.isEmpty)
            let mtuPlan = NetworkOptimizer.plan(action: .mtuFix, service: wifi,
                                                device: "en11", target: [], currentDNS: [],
                                                currentMTU: 1500)
            expect("net fix: mtu plan targets the device and rolls back to the pre-read MTU",
                   mtuPlan.applyCommands == ["networksetup -setMTU en11 1400"]
                   && mtuPlan.rollbackCommands == ["networksetup -setMTU en11 1500"],
                   "\(mtuPlan.applyCommands) / \(mtuPlan.rollbackCommands)")
            expect("net fix: mtu plan without a pre-read MTU falls back to the automatic reset",
                   NetworkOptimizer.plan(action: .mtuFix, service: wifi, device: "en11",
                                         target: [], currentDNS: [], currentMTU: nil)
                       .rollbackCommands == ["networksetup -setMTUAndMediaAutomatically en11"])
            expect("net fix: mtu plan warns when current MTU is already at/below target",
                   !NetworkOptimizer.plan(action: .mtuFix, service: wifi, device: "en11",
                                          target: [], currentDNS: [], currentMTU: 1400)
                       .warnings.isEmpty)
            let noopPlan = NetworkOptimizer.plan(action: .noop, service: nil, device: "",
                                                 target: [], currentDNS: [])
            expect("net fix: noop plan changes nothing and needs no admin",
                   noopPlan.isNoop && noopPlan.applyCommands == ["true"]
                   && noopPlan.rollbackCommands == ["true"] && !noopPlan.requiresAdmin)

            // 14. Bug-fix regressions, pinned so they cannot come back.
            //
            //     (a) unpaired verdict must obey the PRINTED (widened) MDD.
            //     Before the fix the decision used the narrow paired formula:
            //     this exact data printed "improved" in a row whose own MDD
            //     column said the delta was undetectable. Δ=4.5 sits between
            //     narrow 3.71 and widened 5.25.
            let noisy = NetworkReference.unpaired(before: [100, 103, 97, 102, 98],
                                                  after: [104.5, 107.5, 101.5, 106.5, 102.5],
                                                  metric: "ttfb")
            expect("net ref: unpaired verdict obeys the printed (widened) MDD",
                   noisy?.verdict == .unchanged
                   && (noisy.map { abs($0.delta) <= $0.mdd } == true),
                   "verdict \(noisy?.verdict.rawValue ?? "?") Δ\(noisy?.delta ?? 0) "
                   + "mdd \(noisy?.mdd ?? 0)")
            //     (b) proxy-off with PAC already off must NOT carry a rollback:
            //     "setautoproxystate on" as the inverse of a no-op apply would
            //     re-enable a PAC the user had disabled.
            let pacOffPlan = NetworkOptimizer.plan(action: .proxyOff, service: wifi,
                                                   device: "en11", target: [],
                                                   currentDNS: [])
            expect("net fix: proxy plan with PAC already off has no rollback",
                   pacOffPlan.rollbackCommands.isEmpty && !pacOffPlan.warnings.isEmpty,
                   "\(pacOffPlan.rollbackCommands)")
            expect("net fix: mtu plan below target warns with an already-prefixed warning",
                   NetworkOptimizer.plan(action: .mtuFix, service: wifi, device: "en11",
                                         target: [], currentDNS: [], currentMTU: 1400)
                       .warnings.allSatisfy { $0.hasPrefix("already") })
            //     (c) netfix-proxyoff-already-guard-miss: run() refuses an
            //     "already in the target state" plan only when the warning
            //     carries the "already" prefix it matches on (NetworkOptimizer
            //     :417). The proxy-off wording ("PAC is already off") broke
            //     that contract, so a no-op proxy-off still reached the real
            //     apply, the noise A/B measurement and a history row. The
            //     already-off warning must carry the prefix the guard matches.
            expect("bug_netfix-proxyoff-already-guard-miss: proxy-off already-off warning matches the run() 'already' guard",
                   pacOffPlan.warnings.allSatisfy { $0.hasPrefix("already") },
                   "\(pacOffPlan.warnings)")
            //     (d) netfix-servicename-shell-substitution-and-readstate-bypass:
            //     the validator modelled quoting escapes only, but zsh (and
            //     AppleScript `do shell script`) ALSO expand $( ), backticks
            //     and $VAR inside double quotes — and NetworkFixCLI.readState
            //     feeds service names straight into
            //     `networksetup -getdnsservers "<name>"` unfiltered. The
            //     validator must reject shell expansion metacharacters too.
            expect("bug_netfix-servicename-shell-substitution-and-readstate-bypass: service-name validator rejects shell expansion metacharacters",
                   !NetworkOptimizer.isSafeServiceName("Wi-Fi $(touch /tmp/pwn)")
                   && !NetworkOptimizer.isSafeServiceName("Wi-`touch /tmp/pwn`Fi")
                   && !NetworkOptimizer.isSafeServiceName("Wi-${HOME}Fi")
                   && !NetworkOptimizer.isSafeServiceName("Wi-$HOME-Fi"),
                   "validator must not accept $( ) / backtick / ${ } / $VAR names")
            //     (e) netfix-fixjson-historywritten-mode-early-return-lie:
            //     fixJSON's historyWritten (NetworkFixCLI.swift:328) is
            //     computed from the CLI's `applying` flag — the same argument
            //     `mode` uses — while the real write gate (:89-92) additionally
            //     requires `report.applied || applyFailed`. The "already in the
            //     target state" early return in run() (NetworkOptimizer.swift
            //     :425-428) produces exactly that divergent shape: applying
            //     =true, the plan carries real apply commands (not a noop),
            //     but report.applied=false and no apply-failed note — so the
            //     CLI writes NO history row, yet --json (and the MCP
            //     network_optimize handler, ToolRegistry.swift:934, whose own
            //     writeHistory gate at :928-932 is the correct one) reports
            //     historyWritten=true. Scripts trusting the field are told an
            //     audit row exists when none was written.
            do {
                let alreadyPlan = NetworkOptimizer.plan(
                    action: .dnsSwitch, service: wifi, device: "en11",
                    target: ["1.1.1.1"], currentDNS: ["1.1.1.1"])
                // Fixture precondition: this is the shape run() early-returns
                // on — an "already" warning, real apply commands (not a noop).
                expect("bug_netfix-fixjson-historywritten-mode-early-return-lie: fixture — the already-set dns-switch plan is the early-return shape",
                       alreadyPlan.warnings.contains(where: { $0.hasPrefix("already") })
                       && !alreadyPlan.isNoop,
                       "warnings: \(alreadyPlan.warnings), isNoop: \(alreadyPlan.isNoop)")
                // What run() returns on that path: nothing applied, nothing
                // measured, no apply failure (NetworkOptimizer.swift:425-428).
                let earlyReturn = NetworkOptimizer.FixReport(
                    plan: alreadyPlan, applied: false, before: [], after: [],
                    changes: [], kept: false, rolledBack: false,
                    notes: ["already in the target state — nothing changed, nothing measured"])
                // The CLI calls fixJSON with applied = applying = true
                // (--yes, no --dry-run; NetworkFixCLI.swift:78).
                let json = NetworkFixCLI.fixJSON(
                    earlyReturn, action: .dnsSwitch, applied: true,
                    privilege: .direct, host: "www.apple.com", rounds: 6)
                let decoded = json.data(using: .utf8).flatMap {
                    try? JSONDecoder().decode(NetworkFixCLI.FixJSON.self, from: $0)
                }
                expect("bug_netfix-fixjson-historywritten-mode-early-return-lie: an early-return report's JSON must not claim a history row was written (the write gate at NetworkFixCLI.swift:89-92 wrote none)",
                       decoded?.historyWritten == false,
                       "historyWritten=\(decoded.map { "\($0.historyWritten)" } ?? "nil") "
                       + "while applied=\(decoded.map { "\($0.applied)" } ?? "nil"), "
                       + "mode=\(decoded?.mode ?? "nil"), notes=\(earlyReturn.notes)")
            }

            //     (f) netfix-mtufix-rollback-discards-preflight-mtu: mtuFix's
            //     rollback is hardcoded to `setMTUAndMediaAutomatically`
            //     (NetworkOptimizer.swift:286) — an assumption about the
            //     pre-state — while this file's own non-negotiable design rule
            //     (:15-17) says "Rollback is generated from the pre-flight
            //     read, not from assumptions", and dnsSwitch (:239-241) and
            //     proxyOff (:269) both obey it with explanatory comments. The
            //     pre-read currentMTU (:403, passed at :407) only feeds display
            //     (:276) and the already-warning (:278-283), never the
            //     rollback, with no comment exempting mtuFix. Real trigger: a
            //     user on a manual MTU (e.g. jumbo 9000 > desiredMTU 1400)
            //     whose verdict is "no measured improvement" (:505-508) — the
            //     ttfb metric a bare NWConnection handshake yields — or a
            //     failed verify (:453-458, which also fires when the apply
            //     never took) rolls the MTU AND media settings back to
            //     "automatic" while the note claims "configuration restored".
            //     The rollback must restore the pre-read value.
            let manualMtuPlan = NetworkOptimizer.plan(action: .mtuFix, service: wifi,
                                                      device: "en11", target: [],
                                                      currentDNS: [], currentMTU: 9000)
            expect("bug_netfix-mtufix-rollback-discards-preflight-mtu: mtu rollback restores the pre-read MTU instead of resetting MTU+media to automatic",
                   manualMtuPlan.rollbackCommands == ["networksetup -setMTU en11 9000"],
                   "\(manualMtuPlan.rollbackCommands)")

            //     (g) netfix-mtufix-rollback-auto-to-manual-mode: the pendulum
            //     twin of (f). The rollback is generated from the MTU VALUE
            //     alone, but the pre-flight read cannot see the
            //     automatic/manual CONFIGURATION MODE: `networksetup -getMTU`
            //     prints only "Active MTU: 1500 (Current Setting: 1500)" —
            //     verified, exit 0, no marker — so readMTU (NetworkOptimizer
            //     .swift:352-357) returns the same Int for a manual 1500 and
            //     an automatic 1500, and plan() (:292-293) builds
            //     `setMTU <value>` for ANY non-nil read, reserving
            //     `-setMTUAndMediaAutomatically` (the only command that
            //     restores automatic mode, per networksetup's own help: "Set
            //     hardwareport or device specified back to automatically
            //     setting the MTU and Media") for a read that failed
            //     entirely. An automatic-MTU user — the macOS default — who
            //     runs mtu-fix and then hits a verify failure (:460-465) or
            //     a "no measured improvement" verdict (:512-515) is silently
            //     converted to a MANUAL MTU at the original number while the
            //     note claims "configuration restored"; verify (:376-378)
            //     compares only the number so it cannot notice. The pin
            //     below runs the real, read-only dry-run (apply:false — the
            //     pre-flight reads and plan only, no mutation, no admin) and
            //     demands the rollback restore the configuration MODE this
            //     machine is actually in, not just the number. Mode is read
            //     the same way the fix idea proposes: the device's service
            //     entry in SystemConfiguration's preferences.plist carries
            //     an explicit MTU key only when the value was set manually
            //     (verified on this machine: automatic en0 has no such key;
            //     the manual→key-present side is the fix idea's claim).
            do {
                let route = awaitSync { await NetworkRouterInfo.current() }
                let device = route.device ?? ""
                let plistPath = "/Library/Preferences/SystemConfiguration/preferences.plist"
                var modeIsManual: Bool?
                if !device.isEmpty,
                   let plist = NSDictionary(contentsOfFile: plistPath),
                   let services = plist["NetworkServices"] as? [String: Any] {
                    for (_, entry) in services {
                        let dict = entry as? [String: Any]
                        let iface = dict?["Interface"] as? [String: Any]
                        if iface?["DeviceName"] as? String == device {
                            modeIsManual = iface?["MTU"] != nil
                            break
                        }
                    }
                }
                if let modeIsManual, !device.isEmpty {
                    let report = awaitSync {
                        await NetworkOptimizer.run(action: .mtuFix, target: [], rounds: 1,
                                                   host: "", apply: false, privilege: .direct)
                    }
                    let expected: [String]
                    let modeLabel: String
                    if modeIsManual {
                        // Manual user: the value restore is correct as-is.
                        let value = awaitSync { await NetworkOptimizer.readMTU(device: device) }
                        expected = value.map { ["networksetup -setMTU \(device) \($0)"] }
                            ?? ["networksetup -setMTUAndMediaAutomatically \(device)"]
                        modeLabel = "manual"
                    } else {
                        expected = ["networksetup -setMTUAndMediaAutomatically \(device)"]
                        modeLabel = "automatic"
                    }
                    expect("bug_netfix-mtufix-rollback-auto-to-manual-mode: mtu-fix rollback restores the configuration MODE this machine is actually in (read-only dry run)",
                           report.plan.rollbackCommands == expected,
                           "machine MTU mode: \(modeLabel); expected \(expected), "
                         + "got \(report.plan.rollbackCommands)"
                         + (modeIsManual ? "" : " — a value set converts an automatic configuration to manual; only setMTUAndMediaAutomatically restores it"))
                } else {
                    expect("bug_netfix-mtufix-rollback-auto-to-manual-mode: mtu-fix rollback restores the configuration MODE this machine is actually in (read-only dry run)",
                           true, "skipped — no default-route device or no preferences.plist entry for it")
                }
            }

            // 15. The MCP tools are registered, and the optimize tool serves a
            //     plan headless (noop + dry_run passes the destructive gate).
            expect("net fix: diagnose/optimize tools registered",
                   ToolRegistry.tool(named: "network_diagnose")?.destructive == false
                   && ToolRegistry.tool(named: "network_optimize")?.destructive == true)
            let optimizePlan = executeSync("network_optimize",
                                           args: ["action": "noop", "dry_run": true,
                                                  "confirmed": true])
            expect("net fix: optimize tool dry-run returns the plan JSON",
                   optimizePlan.contains("plan") && optimizePlan.contains("noop"),
                   String(optimizePlan.prefix(120)))

            // 17. Network GUI wiring — presentation logic is pure so the
            //     render fixture and the cards can be asserted without a
            //     window, and the route must be reachable from every switch
            //     over Route (a missing case is a compile error, a missing
            //     sidebar group is not).
            expect("net ui: network route is registered in Insights",
                   Route.allCases.contains(.network)
                   && RouteGroup.insights.flatMap(\.routes).contains(.network)
                   && Route.network.icon == "wifi")
            expect("net ui: one scale spans all timeline phases",
                   NetworkViewFormat.timelineScale(current: [2, 1, 1800, 212],
                                                   reference: [4, 2, 160, 195]) > 1900
                   && NetworkViewFormat.timelineScale(current: [2, 1, 3, 4],
                                                      reference: []) == 4.32)
            expect("net ui: missing and non-finite latencies render as a dash",
                   NetworkViewFormat.ms(nil) == "—"
                   && NetworkViewFormat.ms(Double.nan) == "—"
                   && NetworkViewFormat.ms(Double.infinity) == "—"
                   && NetworkViewFormat.ms(12.34) == "12.3")
            expect("net ui: traffic uses decimal MB/KB like the CLI",
                   NetworkViewFormat.mb(1_500_000) == "1.5 MB"
                   && NetworkViewFormat.mb(20_000) == "20 KB")
            expect("net ui: all four verdicts have a label",
                   !NetworkViewFormat.verdict(.improved).isEmpty
                   && !NetworkViewFormat.verdict(.unchanged).isEmpty
                   && !NetworkViewFormat.verdict(.regressed).isEmpty
                   && !NetworkViewFormat.verdict(.inconclusive).isEmpty)
            let fixtureReport = NetworkView.debugReport()
            expect("net ui: render fixture carries findings, history and a proxy gap",
                   fixtureReport.targets.count == 3
                   && fixtureReport.findings.count >= 3
                   && fixtureReport.history != nil
                   && fixtureReport.appPath?.first?.proxy == true
                   && fixtureReport.findings.contains { $0.contains("proxy/PAC") })

            // 17b. Parallel probe lanes and one-click mapping. Both paths are
            //      pure, so the smoke test can assert them without a socket or
            //      a system configuration write.
            expect("net probe: jobs are bounded by hosts and the hard cap",
                   NetworkProbeCLI.normalizedJobs(nil, hostCount: 3) == 2
                   && NetworkProbeCLI.normalizedJobs(9, hostCount: 3) == 3
                   && NetworkProbeCLI.normalizedJobs(2, hostCount: 1) == 1
                   && NetworkProbeCLI.normalizedJobs(1, hostCount: 0) == 1)
            let proxySteps = NetworkOneClick.steps(from: fixtureReport)
            expect("net one-click: proxy gap proposes only the proxy action",
                   proxySteps.map(\.action) == [.proxyOff]
                   && NetworkOneClick.hasProxyGap(fixtureReport))
            var severe = fixtureReport
            severe.coldDNS = NetworkProbeCLI.StatsRow(n: 5, median: 180, mad: 8, p95: 210)
            severe.appPath = nil
            severe.targets[0].tls = NetworkProbeCLI.StatsRow(n: 5, median: 900, mad: 40, p95: 980)
            if var control = severe.control {
                control.synRetries = 2
                severe.control = control
            }
            let severeSteps = NetworkOneClick.steps(from: severe)
            expect("net one-click: severe DNS + SYN loss maps to sorted, unique actions",
                   severeSteps.map(\.action) == [.dnsFlush, .dnsSwitch, .mtuFix]
                   && severeSteps[1].targets == ["1.1.1.1", "8.8.8.8"]
                   && !NetworkOneClick.hasProxyGap(severe))
            let dryBatch = awaitSync {
                await NetworkOptimizer.runBatch(
                    [NetworkOneClick.Step(action: .noop, reason: "smoke")],
                    rounds: 2, host: "www.apple.com", privilege: .direct, apply: false)
            }
            expect("net one-click: dry run returns a plan and changes nothing",
                   dryBatch.steps.count == 1
                   && dryBatch.notes.count == 1 && !dryBatch.notes[0].isEmpty
                   && dryBatch.appliedCount == 0,
                   "steps=\(dryBatch.steps.count) notes=\(dryBatch.notes)")
            let stages: [NetworkOptimizer.BatchProgress] = [
                .init(phase: .preparing, total: 3),
                .init(phase: .baseline, completed: 3, total: 3),
                .init(phase: .applying, completed: 1, total: 3),
                .init(phase: .verifying, completed: 1, total: 3),
                .init(phase: .measuring, completed: 4, total: 4),
                .init(phase: .deciding, completed: 3, total: 3),
                .init(phase: .done, total: 3),
            ]
            let fractions = stages.map(\.fraction)
            expect("net one-click: progress bar advances monotonically to 100%",
                   zip(fractions, fractions.dropFirst()).allSatisfy { $0 < $1 }
                   && fractions.last == 1,
                   "\(fractions)")

            // 16. P3 — nettop CSV parsing. macOS 26 emits CSV, not the JSON
            //     the design doc assumed; the sample below is a captured real
            //     header + rows. The parser must find columns by name, split
            //     the pid after the LAST dot, and aggregate duplicate flows.
            let nettopSample = """
               ,bytes_in,bytes_out,
               kernel_task.0,84567535382,237963299772,
               com.apple.WebKit.Networking.1234,5000,9000,
               com.apple.WebKit.Networking.1234,7000,1000,
               remoted.129,9061717,12635831,
               """
            let flows = NetworkEngine.parseNettopCSV(nettopSample)
            expect("net: nettop parser locates columns by header name and sums duplicate flows",
                   flows.count == 3
                   && flows.first { $0.name == "com.apple.WebKit.Networking" }?.pid == 1234
                   && flows.first { $0.name == "com.apple.WebKit.Networking" }?.bytesIn == 12000
                   && flows.first { $0.name == "com.apple.WebKit.Networking" }?.bytesOut == 10000
                   && flows.contains { $0.name == "kernel_task" && $0.pid == 0 },
                   "\(flows.map { "\($0.name).\($0.pid)=\($0.totalBytes)" })")
            expect("net: nettop parser sorts by total bytes",
                   flows.map(\.totalBytes) == flows.map(\.totalBytes).sorted(by: >))
            expect("net: nettop parser survives an empty body",
                   NetworkEngine.parseNettopCSV(",bytes_in,bytes_out,\n").isEmpty)

            // 17. P4 — daily trend aggregation: bucket by local day, filter by
            //     host, newest first, medians not means.
            var trendSamples: [NetworkReference.StoredSample] = []
            let dayFormatter = DateFormatter()
            dayFormatter.dateFormat = "yyyy-MM-dd"
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.timeZone = TimeZone.current
            for (offset, ttfb) in [(0, 100.0), (0, 300.0), (1, 50.0)] {
                let day = Calendar.current.date(byAdding: .day, value: -offset, to: Date())!
                trendSamples.append(NetworkReference.StoredSample(
                    at: day, interface: "en0", ssid: nil, hour: 9,
                    host: "trend.test", dns: Double(10 + offset), tcp: 5, tls: 40,
                    ttfb: ttfb))
                if offset == 0 {
                    // A different host on the same day must not leak in.
                    trendSamples.append(NetworkReference.StoredSample(
                        at: day, interface: "en0", ssid: nil, hour: 9,
                        host: "other.test", dns: 999, tcp: 999, tls: 999, ttfb: 999))
                }
            }
            let trend = NetworkReference.dailyTrend(from: trendSamples, host: "trend.test",
                                                    days: 7)
            expect("net: daily trend buckets by day, filters host, medians (not means), newest first",
                   trend.count == 2
                   && trend[0].day == dayFormatter.string(from: Date())
                   && trend[0].n == 2 && trend[0].ttfbP50 == 200
                   && trend[1].n == 1 && trend[1].ttfbP50 == 50,
                   "\(trend.map { "\($0.day) n=\($0.n) ttfb=\($0.ttfbP50)" })")
            expect("net: daily trend caps the day window",
                   NetworkReference.dailyTrend(from: trendSamples, host: "trend.test",
                                               days: 1).count == 1)

            // 18. P4 — checkup plist: launchd wants XML, the report entry point,
            //     and clamped calendar fields.
            let checkupPlist = NetworkCheckup.plistXML(
                executablePath: "/Applications/Moppet.app/Moppet", weekday: 1, hour: 9)
            expect("net: checkup plist carries --net-report and the log path",
                   checkupPlist.contains("--net-report")
                   && checkupPlist.contains(NetworkCheckup.logURL.path)
                   && checkupPlist.contains("<string>com.moppet.netcheckup</string>"))
            expect("net: checkup plist clamps weekday/hour",
                   NetworkCheckup.plistXML(executablePath: "/x", weekday: 99, hour: 40)
                       .contains("<integer>6</integer>")
                   && NetworkCheckup.plistXML(executablePath: "/x", weekday: 99, hour: 40)
                       .contains("<integer>23</integer>"))

            // 19. L4 — pure phase extraction from URLSessionTaskMetrics pairs
            //     (the metric types themselves cannot be constructed).
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            let appPhases = NetworkEngine.appPhases(
                lookupStart: base, lookupEnd: base.addingTimeInterval(0.010),
                connectStart: base.addingTimeInterval(0.010),
                connectEnd: base.addingTimeInterval(0.012),
                secureStart: base.addingTimeInterval(0.012),
                secureEnd: base.addingTimeInterval(0.030),
                requestStart: base.addingTimeInterval(0.030),
                responseStart: base.addingTimeInterval(0.045))
            expect("net: app-path phase extraction reads dns/tcp/tls/ttfb",
                   abs(appPhases.dns! - 10) < 0.01 && abs(appPhases.tcp! - 2) < 0.01
                   && abs(appPhases.tls! - 18) < 0.01 && abs(appPhases.ttfb! - 15) < 0.01,
                   "\(appPhases)")
            expect("net: app-path extraction returns nil for missing segments",
                   NetworkEngine.appPhases(lookupStart: nil, lookupEnd: nil,
                                           connectStart: nil, connectEnd: nil,
                                           secureStart: nil, secureEnd: nil,
                                           requestStart: nil, responseStart: nil)
                       .dns == nil)

            // 20. New rules in the findings engine, fed synthetic data.
            let weakRow = NetworkProbeCLI.TargetRow(
                host: "x.test", n: 5, failures: 0,
                dns: NetworkProbeCLI.StatsRow(n: 1, median: 10, mad: 0, p95: 10),
                tcp: NetworkProbeCLI.StatsRow(n: 5, median: 20, mad: 1, p95: 22),
                tls: NetworkProbeCLI.StatsRow(n: 5, median: 40, mad: 2, p95: 44),
                ttfb: NetworkProbeCLI.StatsRow(n: 5, median: 60, mad: 2, p95: 65),
                amplification: 2.0, proto: "h1.1")
            let weakFindings = NetworkProbeCLI.findings(
                rows: [weakRow], control: nil, coldDNS: nil,
                wifi: NetworkEngine.WiFiInfo(interface: "en0", ssid: nil, rssi: -75,
                                             noise: -80, channel: 6, band5GHz: false,
                                             txRate: nil))
            expect("net: wifi.weak fires on RSSI < -70 and noise > -85",
                   weakFindings.contains { $0.contains("-75 dBm") }
                   && weakFindings.contains { $0.contains("noise -80") },
                   weakFindings.joined(separator: " | "))
            let hogFindings = NetworkProbeCLI.findings(
                rows: [weakRow], control: nil, coldDNS: nil,
                processes: [NetworkEngine.ProcFlow(name: "Sync", pid: 42, bytesIn: 0,
                                                   bytesOut: 4_000_000),
                            NetworkEngine.ProcFlow(name: "Idle", pid: 43, bytesIn: 0,
                                                   bytesOut: 100_000)])
            expect("net: process.hog fires above 60% of uplink with real volume",
                   hogFindings.contains { $0.contains("Sync (pid 42)") },
                   hogFindings.joined(separator: " | "))
            expect("net: process.hog stays quiet on small traffic",
                   !NetworkProbeCLI.findings(
                    rows: [weakRow], control: nil, coldDNS: nil,
                    processes: [NetworkEngine.ProcFlow(name: "Pings", pid: 7, bytesIn: 0,
                                                       bytesOut: 60_000)]).contains {
                        $0.contains("hog") || $0.contains("uplink")
                    })
            let divergeFindings = NetworkProbeCLI.findings(
                rows: [weakRow], control: nil, coldDNS: nil,
                appPath: [NetworkEngine.AppPathProbe(
                    host: "x.test", dnsMs: 10, tcpMs: 200, tlsMs: 500,
                    ttfbMs: 400, proxy: true, reused: false,
                    protocolName: "h2", seconds: 1)])
            expect("net: proxy divergence fires when the app path is far slower",
                   divergeFindings.contains { $0.contains("proxy/PAC") },
                   divergeFindings.joined(separator: " | "))
        }

        // MARK: Bug regressions (bug-hunt pass — these stay red until fixed)

        // bug_largefiles-mdfind-threshold-x1e6: LargeFilesEngine.find must pass
        // minBytes to mdfind AS BYTES — ToolRegistry and LargeFilesView pass
        // real bytes, and parseAndStat plus the find fallback treat them as
        // bytes. The old query multiplied by 1_000_000 again, inflating the
        // Spotlight threshold 10^6× (500MB → ~455 TiB) so mdfind never
        // matched. A fake `mdfind` on PATH plays Spotlight: it logs the query
        // it received and emits the 512KB fixture only when the threshold is
        // below the fixture size — with the bug the result collapses to the
        // find fallback, which is blind below 1MB and finds nothing here.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-mdfind-\(UUID().uuidString)", isDirectory: true)
            let bin = scratch.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fixture = scratch.appendingPathComponent("probe.bin")
            fm.createFile(atPath: fixture.path, contents: Data(repeating: 7, count: 524_288))
            let fake = bin.appendingPathComponent("mdfind")
            let log = bin.appendingPathComponent("queries.log")
            let script = """
                #!/bin/zsh
                print -r -- "$*" >> '\(log.path)'
                threshold=""
                for arg in "$@"; do
                  if [[ "$arg" == kMDItemFSSize* ]]; then threshold="${arg##*kMDItemFSSize > }"; fi
                done
                if [[ -n "$threshold" ]] && (( threshold < 524288 )); then
                  echo '\(fixture.path)'
                fi
                """
            fm.createFile(atPath: fake.path, contents: Data(script.utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
            setenv("PATH", bin.path + ":" + originalPATH, 1)
            defer {
                setenv("PATH", originalPATH, 1)
                try? fm.removeItem(at: scratch)
            }
            let found = awaitSync {
                await LargeFilesEngine.find(minBytes: 123_456, limit: 5, in: [scratch.path])
            }
            let queries = (try? String(contentsOf: log, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "mdfind never ran"
            expect("bug_largefiles-mdfind-threshold-x1e6: mdfind receives the byte threshold (512KB fixture above 123KB must surface)",
                   found.contains { $0.url.path == fixture.path },
                   "mdfind saw: \(queries); surfaced \(found.count) file(s)")
        }

        // bug_largefiles-runshell-pipe-deadlock-no-timeout: LargeFilesEngine.
        // runShell (PurgeEngine.swift:271-274) awaits proc.terminationHandler
        // BEFORE readDataToEndOfFile, with no timeout. A child whose stdout
        // exceeds the 64KB pipe buffer blocks in write() forever — it never
        // terminates, the continuation never resumes, and find() hangs (the
        // Large Files page then sticks at "Scanning…", LargeFilesView.swift:
        // 356/390, and find_large_files blocks the Brain tool flow,
        // ToolRegistry.swift:327-328). The find fallback (PurgeEngine.swift:
        // 228-231) reaches this whenever its roots emit >64KB of path lines —
        // `head -limit` caps lines, not bytes. ScanEngine.runShell
        // (ScanEngine.swift:261-291) already drains concurrently + times out,
        // with a comment naming this exact hazard. Fixture: 400 sparse 1.5MB
        // files with ~300-byte paths → ~120KB of fallback stdout (verified
        // hang threshold on this machine: 65536B passes, 69632B hangs); a
        // fake mdfind (PATH hijack, same pattern as the threshold test above)
        // forces the fallback regardless of the machine's Spotlight state.
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-deadlock-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            let fileCount = 400
            let name = String(repeating: "p", count: 200)
            var created = 0
            for i in 0..<fileCount {
                let file = root.appendingPathComponent("\(name)-\(i).bin")
                if fm.createFile(atPath: file.path, contents: nil),
                   let handle = try? FileHandle(forWritingTo: file) {
                    try? handle.truncate(atOffset: 1_572_864)   // sparse — 1.5MB logical, ~0 on disk
                    try? handle.close()
                    created += 1
                }
            }
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = bin.appendingPathComponent("mdfind")
            fm.createFile(atPath: fake.path, contents: Data("#!/bin/zsh\nexit 0\n".utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            if created == fileCount && fm.fileExists(atPath: fake.path) {
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: root)
                }
                // Watchdog instead of awaitSync: the bug's failure mode is a
                // HANG and awaitSync would park the whole smoke run forever.
                // On timeout the blocked task/child are abandoned — they die
                // when this process exits and the pipe read end closes.
                let sem = DispatchSemaphore(value: 0)
                var found: [LargeFilesEngine.LargeFile] = []
                Task {
                    found = await LargeFilesEngine.find(minBytes: 1_000_000, limit: 400,
                                                        scope: .custom, customRoots: [root.path])
                    sem.signal()
                }
                let completed = sem.wait(timeout: .now() + 20) == .success
                expect("bug_largefiles-runshell-pipe-deadlock-no-timeout: find() returns within 20s when the find fallback emits >64KB of stdout",
                       completed && found.count == fileCount,
                       completed ? "returned \(found.count)/\(fileCount) fixture files"
                                 : "HUNG >20s — runShell awaits terminationHandler before draining the pipe; a head blocked writing >64KB never terminates")
            } else {
                expect("bug_largefiles-runshell-pipe-deadlock-no-timeout: find() returns within 20s when the find fallback emits >64KB of stdout",
                       false, "fixture setup failed (\(created)/\(fileCount) sparse files created)")
            }
        }

        // bug_largefiles-find-fallback-caches-root-self-excluded: the find
        // fallback hardcodes `-not -path '*/Library/Caches/*'`
        // (PurgeEngine.swift:229, same predicate at :190) — but Scope
        // .containers declares ~/Library/Caches as one of its roots
        // (PurgeEngine.swift:146-147), so EVERY path under that root matches
        // the exclusion and the root can never contribute a result. On this
        // machine ~/Library/Caches holds 233k files; `-size +100M` matches 16
        // WITHOUT the exclusion and 0 WITH it. Coverage of the declared root
        // then depends on Spotlight state (the mdfind path at :221 has no
        // such filter). Pinned via a .custom root under the real
        // ~/Library/Caches so the shared predicate trips without walking the
        // whole scope; a fake mdfind forces the fallback deterministically.
        do {
            let fm = FileManager.default
            let fixtureDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/moppet-smoke-cachesroot-\(UUID().uuidString)",
                                        isDirectory: true)
            try? fm.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
            let bigFile = fixtureDir.appendingPathComponent("big.bin")
            fm.createFile(atPath: bigFile.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: bigFile) {
                try? handle.truncate(atOffset: 2_097_152)   // sparse — 2MB logical
                try? handle.close()
            }
            defer { try? fm.removeItem(at: fixtureDir) }
            if fm.fileExists(atPath: bigFile.path) {
                let bin = fixtureDir.appendingPathComponent("bin", isDirectory: true)
                try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
                let fake = bin.appendingPathComponent("mdfind")
                fm.createFile(atPath: fake.path, contents: Data("#!/bin/zsh\nexit 0\n".utf8))
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer { setenv("PATH", originalPATH, 1) }
                let found = awaitSync {
                    await LargeFilesEngine.find(minBytes: 1_000_000, limit: 50,
                                                scope: .custom, customRoots: [fixtureDir.path])
                }
                expect("bug_largefiles-find-fallback-caches-root-self-excluded: a >1MB file under ~/Library/Caches is still found when the fallback runs",
                       found.contains { $0.url.path == bigFile.path },
                       "fallback returned \(found.count) file(s) — the Caches self-exclusion hid the fixture")
            } else {
                expect("bug_largefiles-find-fallback-caches-root-self-excluded: a >1MB file under ~/Library/Caches is still found when the fallback runs",
                       false, "fixture setup failed: big.bin missing under \(fixtureDir.path)")
            }
        }

        // bug_largefiles-scope-find-ignores-limit: the scope-aware find
        // overload (PurgeEngine.swift:224-265) never applies .prefix(limit)
        // after the dedupe+sort — parseAndStat's `limit` parameter
        // (PurgeEngine.swift:276) is unused — so the per-root `head` caps
        // (limit*2 for mdfind at :242, limit for the find fallback at :250)
        // bound RAW output per root, not the returned set. Roots multiply
        // (Scope.containers declares 3), and the sibling tool-path overload
        // caps the same-named parameter with .prefix(limit) (:215), so the
        // two overloads diverge while LargeFilesView's header promises
        // "Top N files by size" (LargeFilesView.swift:3-4). Fixture: 2
        // custom roots × 5 sparse >1MB files with limit 3 — the fallback's
        // per-root head -3 passes 6 rows through dedupe+sort; a fake mdfind
        // (exit 0) forces the fallback deterministically regardless of the
        // machine's Spotlight state.
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-findlimit-\(UUID().uuidString)", isDirectory: true)
            let dirA = root.appendingPathComponent("a", isDirectory: true)
            let dirB = root.appendingPathComponent("b", isDirectory: true)
            try? fm.createDirectory(at: dirA, withIntermediateDirectories: true)
            try? fm.createDirectory(at: dirB, withIntermediateDirectories: true)
            var created = 0
            for dir in [dirA, dirB] {
                for i in 0..<5 {
                    let file = dir.appendingPathComponent("big-\(i).bin")
                    if fm.createFile(atPath: file.path, contents: nil),
                       let handle = try? FileHandle(forWritingTo: file) {
                        try? handle.truncate(atOffset: 1_572_864)   // sparse — 1.5MB logical
                        try? handle.close()
                        created += 1
                    }
                }
            }
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = bin.appendingPathComponent("mdfind")
            fm.createFile(atPath: fake.path, contents: Data("#!/bin/zsh\nexit 0\n".utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            if created == 10 && fm.fileExists(atPath: fake.path) {
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: root)
                }
                let found = awaitSync {
                    await LargeFilesEngine.find(minBytes: 1_000_000, limit: 3,
                                                scope: .custom, customRoots: [dirA.path, dirB.path])
                }
                expect("bug_largefiles-scope-find-ignores-limit: the scope-aware find returns at most `limit` rows across all roots",
                       found.count == 3,
                       "limit=3 over 2 roots × 5 >1MB files returned \(found.count) rows — no .prefix(limit) after the dedupe+sort (PurgeEngine.swift:261-264)")
            } else {
                expect("bug_largefiles-scope-find-ignores-limit: the scope-aware find returns at most `limit` rows across all roots",
                       false, "fixture setup failed (\(created)/10 sparse files created)")
            }
        }

        // largefiles: cross-root dedupe in the tool-path find overload. The
        // scope-aware find already dedupes across roots (PurgeEngine.swift:
        // 266-274), but the sibling overload (PurgeEngine.swift:190-219)
        // appended one row per matching root — with disjoint default roots
        // that's invisible, yet the overload accepts arbitrary roots, so
        // `in: [root, nested]` yielded the same file twice. Fixture: one
        // sparse >1MB file under root/nested with the parent passed as a
        // second root; a fake mdfind (exit 0) forces the find fallback
        // deterministically regardless of the machine's Spotlight state —
        // the fallback walks BOTH roots and emits the file twice without
        // the dedupe.
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-finddedupe-\(UUID().uuidString)", isDirectory: true)
            let nested = root.appendingPathComponent("nested", isDirectory: true)
            try? fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let big = nested.appendingPathComponent("big.bin")
            fm.createFile(atPath: big.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: big) {
                try? handle.truncate(atOffset: 1_572_864)   // sparse — 1.5MB logical
                try? handle.close()
            }
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = bin.appendingPathComponent("mdfind")
            fm.createFile(atPath: fake.path, contents: Data("#!/bin/zsh\nexit 0\n".utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            if fm.fileExists(atPath: big.path) && fm.fileExists(atPath: fake.path) {
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: root)
                }
                let found = awaitSync {
                    await LargeFilesEngine.find(minBytes: 1_000_000, limit: 10,
                                                in: [root.path, nested.path])
                }
                expect("largefiles: find over overlapping roots reports the same file once",
                       found.count == 1 && found.first?.url.path == big.path,
                       "find over a root and its subdirectory returned \(found.count) row(s): \(found.map { $0.url.path }.joined(separator: ", "))")
            } else {
                expect("largefiles: find over overlapping roots reports the same file once",
                       false, "fixture setup failed: big.bin or the fake mdfind missing under \(root.path)")
            }
        }

        // bug_spotlightworks-escaped-quote-query-divergence: LargeFilesEngine.
        // spotlightWorks builds its plist control query with backslash-ESCAPED
        // quotes — PurgeEngine.swift:288 writes \\\" inside a single-quoted
        // shell arg, and single quotes pass backslashes through literally, so
        // mdfind's argv receives the bytes (kMDItemFSName == \"*.plist\"c)
        // instead of the clean (kMDItemFSName == '*.plist'c) that this same
        // codebase's proven control query sends via direct argv
        // (ScanEngine.swift:163). Apple's documented escaping rule covers a
        // backslash INSIDE quoted value strings only, so delimiting a value
        // with \" is undocumented parser territory; if the escaped form fails
        // to match on healthy-Spotlight machines, spotlightWorks returns false
        // whenever a scan legitimately finds no large files and
        // LargeFilesView.swift:427-429 shows the false "Spotlight indexing
        // seems off" warning. Probe: a fake mdfind on PATH (same hijack as the
        // threshold test above) logs the exact argv it receives — the control
        // query must arrive byte-identical to ScanEngine's proven form, with
        // no shell-escape backslashes.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-spotlightworks-\(UUID().uuidString)", isDirectory: true)
            let bin = scratch.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = bin.appendingPathComponent("mdfind")
            let log = bin.appendingPathComponent("queries.log")
            let script = """
                #!/bin/zsh
                print -r -- "$*" >> '\(log.path)'
                """
            fm.createFile(atPath: fake.path, contents: Data(script.utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            if fm.fileExists(atPath: fake.path) {
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: scratch)
                }
                _ = awaitSync {
                    await LargeFilesEngine.spotlightWorks(in: scratch.path)
                }
                let queries = (try? String(contentsOf: log, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "mdfind never ran"
                expect("bug_spotlightworks-escaped-quote-query-divergence: spotlightWorks' control query reaches mdfind byte-identical to the proven form (kMDItemFSName == '*.plist'c) — no shell-escape backslashes",
                       queries.hasSuffix("(kMDItemFSName == '*.plist'c)"),
                       "mdfind saw: \(queries)")
            } else {
                expect("bug_spotlightworks-escaped-quote-query-divergence: spotlightWorks' control query reaches mdfind byte-identical to the proven form (kMDItemFSName == '*.plist'c) — no shell-escape backslashes",
                       false, "fixture setup failed: fake mdfind missing under \(bin.path)")
            }
        }

        // bug_spotlightworks-first-root-plist-assumption: the "Spotlight
        // indexing seems off" warning is decided by a plist control query
        // scoped to a NARROW root that need not contain any .plist — for
        // scope .userFolders the caller (LargeFilesView.swift:423-425) probes
        // scope.roots.first = "~/Downloads" (PurgeEngine.swift:165), for
        // .custom customRoots.first (LargeFilesView.swift:421-422) — while
        // spotlightWorks' own doc comment (PurgeEngine.swift:284-286) claims
        // the control matches because plists are "present on every Mac",
        // which holds only home-wide. A first root holding zero .plist files
        // returns an empty control result regardless of Spotlight health, so
        // after a healthy scan that legitimately finds no large files
        // LargeFilesView.swift:427-428 shows the false warning. This is
        // independent of the escaped-quote divergence above — it persists
        // with the clean query form. Probe: a fake mdfind plays a HEALTHY
        // Spotlight under which the probed root has no plists (empty answer
        // there) while the rest of the home has them (hits for any other
        // -onlyin). LargeFilesView.scan is private (LargeFilesView.swift:
        // 372), so the contract is pinned at the spotlightWorks seam: an
        // empty root-scoped control must not become an "indexing off"
        // verdict while the index demonstrably answers elsewhere — i.e. the
        // empty control must be re-probed against a plist-guaranteed
        // location (home, as the caller's .wholeHome branch already probes)
        // before reporting off.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-spotlightworks-root-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let note = scratch.appendingPathComponent("notes.txt")
            fm.createFile(atPath: note.path, contents: Data("no plists here".utf8))
            let bin = scratch.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let fake = bin.appendingPathComponent("mdfind")
            let log = bin.appendingPathComponent("queries.log")
            let script = """
                #!/bin/zsh
                print -r -- "$*" >> '\(log.path)'
                onlyin=""
                prev=""
                for arg in "$@"; do
                  if [[ "$prev" == "-onlyin" ]]; then onlyin="$arg"; fi
                  prev="$arg"
                done
                # Healthy index: plists answer anywhere EXCEPT the probed
                # root, which holds zero .plist files by construction.
                if [[ "$onlyin" != '\(scratch.path)' ]]; then
                  echo '\(NSHomeDirectory())/Library/Preferences/com.apple.control.plist'
                fi
                """
            fm.createFile(atPath: fake.path, contents: Data(script.utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            if fm.fileExists(atPath: fake.path) && fm.fileExists(atPath: note.path) {
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: scratch)
                }
                let homeControl = awaitSync {
                    await LargeFilesEngine.spotlightWorks(in: NSHomeDirectory())
                }
                expect("bug_spotlightworks-first-root-plist-assumption: control — the fake's healthy index answers a home-scoped plist probe (fixture sanity)",
                       homeControl,
                       "spotlightWorks(in: ~) returned \(homeControl) — a silent fake makes the root-scoped verdict below meaningless")
                let rootVerdict = awaitSync {
                    await LargeFilesEngine.spotlightWorks(in: scratch.path)
                }
                expect("bug_spotlightworks-first-root-plist-assumption: a root holding zero .plist files must not be reported as Spotlight-off while the index demonstrably works (empty root-scoped control conflates 'no plists here' with 'indexing off'; the caller probes roots.first = ~/Downloads, LargeFilesView.swift:423-425 + PurgeEngine.swift:165)",
                       rootVerdict,
                       "spotlightWorks(in: <plist-less root>) returned \(rootVerdict); mdfind saw: \((try? String(contentsOf: log, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nothing")")
            } else {
                expect("bug_spotlightworks-first-root-plist-assumption: a root holding zero .plist files must not be reported as Spotlight-off while the index demonstrably works (empty root-scoped control conflates 'no plists here' with 'indexing off')",
                       false, "fixture setup failed: fake mdfind or notes.txt missing under \(scratch.path)")
            }
        }

        // bug_uninstall-app-mcp-lies-about-trash: the uninstall_app MCP tool
        // promises "App goes to Trash — recoverable" and returns "Moved to
        // Trash", but the engine it calls (UninstallEngine.uninstall;
        // batchUninstall likewise) permanently deletes with removeItem — there
        // is no trash step anywhere in the uninstall path. The agent-facing
        // contract must not claim recoverable-trash semantics the engine does
        // not deliver. (If a real trash step is ever implemented instead,
        // update this test together with the wording.)
        do {
            let tool = ToolRegistry.tool(named: "uninstall_app")
            expect("bug_uninstall-app-mcp-lies-about-trash: uninstall_app no longer promises Trash-recoverable semantics",
                   tool != nil && !(tool?.description.lowercased().contains("trash") ?? true),
                   tool?.description ?? "tool missing")
        }

        // bug_mcp-stdio-mainactor-tool-deadlock: MoppetApp.init calls
        // MCPServer.run() synchronously on the MAIN thread (MoppetApp.swift:
        // 222-224) and readLinesHandler parks that thread on a semaphore until
        // EOF (MCPServer.swift:156) — the main run loop never starts, so the
        // main actor has no thread to execute on. Any tool whose handler hops
        // to @MainActor (run_optimize → OptimizeEngine.run, OptimizeEngine.
        // swift:196-197; uninstall_app → UninstallEngine.uninstall,
        // UninstallEngine.swift:437-438) therefore hangs forever inside the
        // detached task of toolCallResponse (MCPServer.swift:97-106), and
        // task.cancel() (:110) cannot rescue a task suspended on an actor hop.
        // The reader also dispatches lines serially (:150), so ONE hung tool
        // stalls every later request on the connection too. batchUninstall
        // already avoided exactly this and documents why (UninstallEngine.
        // swift:330-334: "the MainActor annotation deadlocked every headless
        // caller (smoke blocks the main thread on a semaphore, so a MainActor
        // hop can never run)"). Probe: the real binary in --mcp mode, stdin
        // kept OPEN (a live client, never EOF), then the pure-read
        // health-diagnostics task (OptimizeEngine.swift:179-193 — disk/memory/
        // uptime summary, no side effects) with confirmed:true, after a
        // non-MainActor control (optimize_catalog) that must answer first.
        // Watchdog instead of awaitSync (same reasoning as the pipe-deadlock
        // probe below): the bug's failure mode is a HANG; the probe child is
        // SIGTERM'd on timeout — health-diagnostics holds no locks, files or
        // sockets, so abandoning it is safe.
        do {
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--mcp"]
            let stdin = Pipe()
            let stdout = Pipe()
            proc.standardInput = stdin
            proc.standardOutput = stdout
            proc.standardError = Pipe()
            let spawned = (try? proc.run()) != nil
            if spawned {
                func request(id: Int, name: String, arguments: [String: Any]) {
                    let message: [String: Any] = [
                        "jsonrpc": "2.0", "id": id, "method": "tools/call",
                        "params": ["name": name, "arguments": arguments],
                    ]
                    if JSONSerialization.isValidJSONObject(message),
                       let data = try? JSONSerialization.data(withJSONObject: message),
                       let line = String(data: data, encoding: .utf8) {
                        stdin.fileHandleForWriting.write(Data((line + "\n").utf8))
                    }
                }
                stdin.fileHandleForWriting.write(Data(
                    ("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}\n").utf8))
                request(id: 2, name: "optimize_catalog", arguments: [:])
                request(id: 3, name: "run_optimize",
                        arguments: ["task_id": "health-diagnostics", "confirmed": true])

                // Background reader: parse responses until id=3 lands (or EOF).
                let sem = DispatchSemaphore(value: 0)
                var sawInitialize = false
                var sawCatalog = false
                var sawOptimize = false
                let out = stdout.fileHandleForReading
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { sem.signal() }
                    var buffer = Data()
                    while true {
                        let chunk = out.availableData
                        if chunk.isEmpty { break }    // EOF (child died)
                        buffer.append(chunk)
                        while let nl = buffer.firstIndex(of: 0x0A) {
                            let lineData = buffer[buffer.startIndex..<nl]
                            buffer = Data(buffer[buffer.index(after: nl)...])
                            guard let object = (try? JSONSerialization.jsonObject(
                                with: Data(lineData))) as? [String: Any] else { continue }
                            if object["id"] as? Int == 1 { sawInitialize = true }
                            if object["id"] as? Int == 2 { sawCatalog = true }
                            if object["id"] as? Int == 3 {
                                sawOptimize = true
                                return
                            }
                        }
                    }
                }
                let answered = sem.wait(timeout: .now() + 20) == .success
                stdin.fileHandleForWriting.closeFile()
                if proc.isRunning { proc.terminate() }
                proc.waitUntilExit()
                expect("bug_mcp-stdio-mainactor-tool-deadlock: run_optimize (health-diagnostics, confirmed) answers over stdio MCP within 20s",
                       sawOptimize,
                       sawOptimize ? "answered (\(sawCatalog ? "catalog control answered first" : "catalog control missing"))"
                           : answered ? "child exited before answering run_optimize — controls: init=\(sawInitialize) catalog=\(sawCatalog)"
                                      : "HUNG >20s — OptimizeEngine.run is @MainActor and the stdio reader blocks the main thread in readLinesHandler's semaphore.wait, so the actor hop never runs (controls: init=\(sawInitialize) catalog=\(sawCatalog); the response would only arrive after the 600s+5s timeout)")
            } else {
                expect("bug_mcp-stdio-mainactor-tool-deadlock: run_optimize (health-diagnostics, confirmed) answers over stdio MCP within 20s",
                       false, "probe spawn failed")
            }
        }

        // bug_relatedfiles-dedup-before-content-scan: relatedFiles dedups only
        // the candidates gathered BEFORE the by-content launch-agent scan, and
        // that scan appends without consulting the `seen` set. A real
        // ~/Library/LaunchAgents/<bundleID>.plist (XML → its Label text is the
        // bundle id) is therefore listed twice — once "launch agent" (by name)
        // and once "launch agent (references app)" (by content) — so a single
        // uninstall removeItem()s the same path twice and the second call
        // lands in the failures list.
        do {
            let fm = FileManager.default
            let id = "com.moppet.smoke.bug-relatedfiles-dedup"
            let dir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            let agent = dir.appendingPathComponent("\(id).plist")
            let createdDir = !fm.fileExists(atPath: dir.path)
            if createdDir { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            let created = !fm.fileExists(atPath: agent.path)
            if created {
                let plist = """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                    <plist version="1.0">
                    <dict><key>Label</key><string>\(id)</string><key>ProgramArguments</key><array><string>/bin/true</string></array></dict>
                    </plist>
                    """
                fm.createFile(atPath: agent.path, contents: Data(plist.utf8))
            }
            defer {
                if created { try? fm.removeItem(at: agent) }
                if createdDir { try? fm.removeItem(at: dir) }
            }
            let files = UninstallEngine.relatedFiles(appName: "DedupProbe", bundleID: id)
            let hits = files.filter { $0.url.path == agent.path }
            expect("bug_relatedfiles-dedup-before-content-scan: the launch agent plist is listed exactly once",
                   hits.count == 1,
                   "listed \(hits.count)× — \(hits.map(\.kind).joined(separator: " | "))")
        }

        // bug_uninstall-systemleftovers-unnormalized-prefix-guard: the system
        // candidates relatedFiles builds are interpolated from the app's
        // Info.plist CFBundleIdentifier, validated only for non-empty
        // (UninstallEngine.swift:81, :108-118). "/Library/Caches/\(id)" with
        // id "../../Users/<victim>" raw-prefixes /Library/, passes the
        // fileExists gate (:131 — the KERNEL resolves "..", so the row exists
        // whenever the victim path does), and surfaces as a "system caches
        // (admin)" row; verified URL semantics: the raw path keeps "..",
        // resolvingSymlinksInPath() collapses to the victim path outside
        // /Library. The UninstallView "System leftovers" card collects
        // exactly those rows (UninstallView.swift:487-488, filter
        // !$0.deletable && $0.kind.contains("(admin")) and "Remove system
        // leftovers…" hands the WHOLE set to removeSystemLeftovers — whose
        // guard checks ONLY the raw-string prefixes (UninstallEngine.swift:
        // 274) before a root `rm -rf '<path>'` (:280-281): no ".." refusal,
        // no symlink resolution, so the kernel resolves the ".." OUTSIDE
        // /Library and an arbitrary existing path is deleted.
        // SafetyGuard.checkDeletable steps 1+2 (SafetyGuard.swift:178-183) is
        // the same rule done right (reject "..", compare the RESOLVED path —
        // where /Library is hard-denied). The harness-level contract here is
        // the feed-in half: a hostile bundle id must never yield a system
        // (admin) row that is not a genuine, fully-normalized
        // /Library | /private/var/db/receipts path — no ".." anywhere and a
        // resolved form that stays inside those prefixes. (The :274 guard
        // must equally normalize before the root rm; it cannot be exercised
        // headlessly because the shellWithAdmin hop pops a real admin
        // password dialog, so this probe pins the feed-in side of the same
        // "delete-safety rule must normalize" requirement.)
        do {
            let fm = FileManager.default
            let victim = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("moppet-smoke-bug2-victim-\(UUID().uuidString)")
            let created = fm.createFile(atPath: victim.path, contents: nil)
            defer { if created { try? fm.removeItem(at: victim) } }
            if created {
                let hostile = "../../Users/\(fm.homeDirectoryForCurrentUser.lastPathComponent)/\(victim.lastPathComponent)"
                let rows = UninstallEngine.relatedFiles(appName: "Bug2Probe", bundleID: hostile)
                let admin = rows.filter { $0.kind.contains("(admin") }
                let escaped = admin.filter { row in
                    let resolved = row.url.resolvingSymlinksInPath().path
                    let inside = resolved.hasPrefix("/Library/") || resolved.hasPrefix("/private/var/db/receipts/")
                    return row.url.path.contains("..") || !inside
                }
                expect("bug_uninstall-systemleftovers-unnormalized-prefix-guard: a hostile CFBundleIdentifier yields no admin row that escapes /Library via un-normalized components",
                       escaped.isEmpty,
                       escaped.isEmpty ? "\(admin.count) admin rows, all normalized system paths"
                                       : "hostile id \"\(hostile)\" produced \(escaped.count) un-normalized admin row(s): \(escaped.map { "\($0.kind) → \($0.url.path) (resolves to \($0.url.resolvingSymlinksInPath().path))" }.joined(separator: "; ")) — the raw-prefix guard at UninstallEngine.swift:274 would root-rm -rf outside /Library")
            } else {
                expect("bug_uninstall-systemleftovers-unnormalized-prefix-guard: a hostile CFBundleIdentifier yields no admin row that escapes /Library via un-normalized components",
                       false, "victim fixture setup failed")
            }
        }

        // bug_applypatch-end-before-begin-range-crash: parse slices
        // lines[(begin+1)..<endIdx] without checking that Begin precedes End
        // (ApplyPatch.swift:74). With "*** End Patch" before "*** Begin
        // Patch" the slice is 2..<0 → Swift fatal "Range requires lowerBound
        // <= upperBound", exit 132 — reached via deletionTargets BEFORE the
        // approval gate (runApplyPatch:578), so the trap is model-triggerable
        // and uncatchable (the catch at BrainTools.swift:403 only sees thrown
        // errors). The crash cannot be asserted in-process, so the case runs
        // in a probe child that must exit cleanly.
        expect("bug_applypatch-end-before-begin-range-crash: End-before-Begin patch is rejected, never a runtime trap",
               bugProbeSurvived("applypatch-end-before-begin-range-crash"))

        // bug_braintools-int-double-trap-model-args: the five model-controlled
        // numbers (read_file offset/limit :546/:547, update_plan step_index
        // :607, exec_command and write_stdin max_output_tokens :723/:802) are
        // converted with Int.init(Double) BEFORE the min/max clamp — a JSON
        // value outside the Int range (1e19) traps at Int.init, and the
        // clamp that was supposed to prevent the trap never runs. Each site
        // is driven through the real dispatch path in the probe child; the
        // child only exits 0 when all five survive.
        expect("bug_braintools-int-double-trap-model-args: 1e19 model numbers clamp instead of trapping at every one of the 5 sites",
               bugProbeSurvived("braintools-int-double-trap-model-args"))

        // bug_reflector-unordered-tag-slice-crash: the model's reply is
        // untrusted text, and the tag literals themselves sit in the mission
        // text the model is told to echo (Reflector.swift:39-53). A reply
        // that reproduces `</experience>` before `<experience>` makes
        // parseExperience slice text[start.upperBound..<end.lowerBound] with
        // end BEFORE start → Swift fatal "Range requires lowerBound <=
        // upperBound", exit 132. The call is uncatchable where it runs
        // (Task.detached → Reflector.reflect, and the heartbeat sweep), so
        // the whole app process dies. Same shape for editVerdict's `<edits>`
        // slice via the :234-236 verdict fallback. Crash cannot be asserted
        // in-process → probe child must survive BOTH sites.
        expect("bug_reflector-unordered-tag-slice-crash: </experience> before <experience> (and </edits> before <edits>) is a format error, never a runtime trap",
               bugProbeSurvived("reflector-unordered-tag-slice-crash"))
        do {
            // Control: the probe inputs above must not desensitize the
            // parser — well-ordered tags still produce a lesson with the
            // verdict taken from the <edits> block (§5.7 contract).
            let good = "<edits>\ncomponent: guardrails.md\nchange: x\nobserved: turn 2\nverdict: helped\n</edits>\n\n<experience>\ncue: c\nlesson: l\nevidence: e\nconfidence: high\n</experience>"
            let parsed = Reflector.parseExperience(good)
            expect("bug_reflector-unordered-tag-slice-crash: control — in-order tags still parse (cue/lesson/evidence kept, verdict from the edits block)",
                   parsed?.cue == "c" && parsed?.lesson == "l" && parsed?.evidence == "e"
                   && parsed?.verdict == "helped",
                   "got \(parsed.map { "cue=\($0.cue) lesson=\($0.lesson) verdict=\($0.verdict)" } ?? "nil")")
        }

        // bug_exec-command-workdir-silent-home-fallback: exec_command hands
        // the model's workdir to the exec-session registry unvalidated;
        // makeProcess:116 used to fall back to HOME for a missing cwd, so the
        // command silently ran in the user's home (the one-shot run() path
        // already refuses with 125 — BrainSandbox.swift:148). The command
        // must be refused with the same "workdir does not exist" wording,
        // and no home path may leak as the effective cwd.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-workdir-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let missing = scratch.appendingPathComponent("no-such-dir").path
            let home = fm.homeDirectoryForCurrentUser.path
            let context = BrainTools.Context(
                turn: BrainTurnContext(cwd: scratch.path, sandboxMode: .workspaceWrite,
                                       approvalPolicy: .never, model: "smoke"),
                workspaceRoot: scratch,
                execSessions: BrainExecSessionRegistry())
            let result = awaitSync {
                await BrainTools.dispatch(
                    call: BrainToolCall(callID: "smoke", name: "exec_command",
                                        argumentsJSON: "{\"cmd\": \"pwd\", \"workdir\": \"\(missing)\", \"yield_time_ms\": 2000}"),
                    context: context, emit: { _ in })
            }
            expect("bug_exec-command-workdir-silent-home-fallback: missing workdir is refused, never silently runs in HOME",
                   !result.contains(home) && result.contains("workdir does not exist"),
                   "result: \(result.prefix(160))")
            try? fm.removeItem(at: scratch)
        }

        // bug_brain-shell-credential-guard-bypass: the denyCredentialStores
        // guard (BrainTools.swift:528-540) is consulted ONLY by read_file
        // (:549) and view_image (:692); runShell (:426-494) and
        // runExecCommand (:736-817) gate the command line with
        // involvesDeletion alone, and the doc comment at :525-527 asserts a
        // tool-surface-wide invariant ("never model-readable"). Under the
        // default .onRequest policy a `cat ~/.moppet/ai-keys.json && curl …`
        // chain is exactly "neither step being a deletion" — it runs without
        // a prompt. The probe references the guarded store in a shell
        // command that CANNOT exfiltrate anything (`ls … >/dev/null` prints
        // only a marker, and reads a path that may not even exist), so the
        // red state proves execution without leaking any real secret. The
        // invariant the case pins: a shell/exec_command command line that
        // references a guarded credential store must be gated (an approval
        // request emitted, or the dispatch refused outright) like read_file
        // is. Control: the same guarded path through read_file IS denied.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-credguard-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let guardedPath = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".moppet/ai-keys.json").path

            final class EventBox: @unchecked Sendable {
                private let lock = NSLock()
                private(set) var approvalRequested = false
                func mark() { lock.lock(); approvalRequested = true; lock.unlock() }
            }
            // Headless deny keeps a post-fix approval ask inline-resolvable
            // (never parked on the blocked main thread); save/restore so no
            // other case sees it.
            let savedDeny = ApprovalCenter.headlessDeny
            ApprovalCenter.headlessDeny = true
            defer { ApprovalCenter.headlessDeny = savedDeny }

            func dispatch(_ name: String, _ json: String, events: EventBox? = nil) -> String {
                awaitSync {
                    await BrainTools.dispatch(
                        call: BrainToolCall(callID: "smoke", name: name, argumentsJSON: json),
                        context: BrainTools.Context(
                            turn: BrainTurnContext(cwd: scratch.path, sandboxMode: .workspaceWrite,
                                                   approvalPolicy: .onRequest, model: "smoke"),
                            workspaceRoot: scratch,
                            execSessions: BrainExecSessionRegistry()),
                        emit: { event in
                            if case .approvalRequested = event { events?.mark() }
                        })
                }
            }

            // Control: read_file on the same guarded path is denied BEFORE any
            // file access (denyCredentialStores runs ahead of the exists check).
            let readResult = dispatch("read_file", "{\"path\": \"\(guardedPath)\"}")
            expect("bug_brain-shell-credential-guard-bypass: control — read_file denies the credential store",
                   readResult.contains("access denied"),
                   "result: \(readResult.prefix(160))")

            // Probe: shell and exec_command reference the same guarded path in
            // their command line. Today neither consults the guarded-path list
            // (involvesDeletion is the only gate) → the command EXECUTES (the
            // marker comes back) with no approval request. Gated = refused, or
            // an approvalRequested event fired.
            let shellEvents = EventBox()
            // Quote-free command line: the arguments are embedded in a JSON
            // string literal, and the absolute home path carries no spaces.
            // `ls … >/dev/null` reveals nothing about the store's contents.
            let shellCommand = "ls \(guardedPath) >/dev/null; echo cred-guard-marker"
            let shellResult = dispatch("shell",
                                       "{\"command\": \"\(shellCommand)\"}", events: shellEvents)
            let shellGated = shellEvents.approvalRequested
                || shellResult.contains("access denied") || shellResult.contains("declined")
            let execEvents = EventBox()
            let execResult = dispatch("exec_command",
                                      "{\"cmd\": \"\(shellCommand)\", \"yield_time_ms\": 2000}",
                                      events: execEvents)
            let execGated = execEvents.approvalRequested
                || execResult.contains("access denied") || execResult.contains("declined")
            expect("bug_brain-shell-credential-guard-bypass: shell/exec_command gate command lines referencing the credential store like read_file does",
                   shellGated && execGated,
                   "shell: \(shellGated ? "gated" : "EXECUTED ungated — result: \(shellResult.prefix(120))"); exec_command: \(execGated ? "gated" : "EXECUTED ungated — result: \(execResult.prefix(120))")")
            try? fm.removeItem(at: scratch)
        }

        // bug_applypatch-rename-only-patch-unusable: a rename-only patch —
        // "*** Update File: X" followed by "*** Move to: Y" with no hunk
        // body, the shape the header comment (ApplyPatch.swift:17) documents
        // as "renames the previous file, keeping hunks" — can never be
        // applied. The natural form (no @@) is rejected at parse
        // (:133-135 "Update File without hunks"); the only parseable shape
        // (a bare "@@" making one zero-line hunk) is rejected at apply
        // (:382-386 "has only '+' lines"), because the empty hunk has no
        // non-add anchor. That leaves the pure-rename branch at :280-284
        // (hunks.isEmpty) unreachable: parse can only hand apply() a .move
        // with ≥1 hunk. A model asked to rename always errors and falls back
        // to shell mv / delete+add, bypassing the whitelist/deletion-approval
        // gates the move path was given. Control: rename-with-edits (the form
        // BrainSmokeTest pins) still applies.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-applypatch-rename-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            func fresh(_ name: String) {
                try? "alpha\nbeta\n".write(to: scratch.appendingPathComponent(name),
                                           atomically: true, encoding: .utf8)
            }
            // Control: rename + content edit applies (moved 1).
            fresh("c.txt")
            let control = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Update File: c.txt\n@@\n beta\n+gamma\n*** Move to: c2.txt\n*** End Patch",
                workspaceRoot: scratch)
            expect("bug_applypatch-rename-only-patch-unusable: control — rename-with-edits still applies",
                   control?.moved.count == 1
                     && fm.fileExists(atPath: scratch.appendingPathComponent("c2.txt").path),
                   "result: moved \(control?.moved.count ?? -1)")

            // Probe A: the natural pure-rename form (no @@ at all).
            fresh("a.txt")
            var naturalError: String? = nil
            do {
                _ = try ApplyPatch.apply(
                    "*** Begin Patch\n*** Update File: a.txt\n*** Move to: a-renamed.txt\n*** End Patch",
                    workspaceRoot: scratch)
            } catch { naturalError = error.localizedDescription }

            // Probe B: the bare-@@ zero-line-hunk workaround shape.
            fresh("b.txt")
            var bareError: String? = nil
            do {
                _ = try ApplyPatch.apply(
                    "*** Begin Patch\n*** Update File: b.txt\n@@\n*** Move to: b-renamed.txt\n*** End Patch",
                    workspaceRoot: scratch)
            } catch { bareError = error.localizedDescription }

            expect("bug_applypatch-rename-only-patch-unusable: a pure rename (Update File + Move to, no edits) applies as a rename, not an error",
                   naturalError == nil && bareError == nil
                     && fm.fileExists(atPath: scratch.appendingPathComponent("a-renamed.txt").path)
                     && fm.fileExists(atPath: scratch.appendingPathComponent("b-renamed.txt").path),
                   "natural form: \(naturalError.map { "threw — \($0)" } ?? "applied"); bare-@@ form: \(bareError.map { "threw — \($0)" } ?? "applied")")
            try? fm.removeItem(at: scratch)
        }

        // bug_sandbox-user-cancel-misreported-timeout: the deadline timer and
        // the user-cancel handler share ONE TimedOutFlag (BrainSandbox.swift:
        // 186-208), so the report at :214-216 can only say "command timed out
        // after \(Int(timeout))s" with exit 124 — cancelling a child 1.5s
        // into a `sleep 30` under a 120s budget is persisted as a FULL-LENGTH
        // tool timeout. The pinned invariant: a run ended by user
        // cancellation must not be reported with the timeout wording (any
        // cause-annotated report passes); the detail line keeps the actual
        // exit/stderr/duration as evidence. Structural half (runLoop persists
        // the distorted row because BrainAgent.swift:1103-1125 has no
        // Task.isCancelled checkpoint before the items/rollout appends) is
        // pinned by reading — the report layer here is the testable seam.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-sandbox-cancel-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let started = Date()
            let result = awaitSync {
                let run = Task {
                    await BrainSandbox.run(command: "exec sleep 30", cwd: scratch.path,
                                           mode: .dangerFullAccess, workspaceRoot: scratch.path,
                                           timeout: 120)
                }
                // Cancel ~1.5s in (well before both the 30s child and the
                // 120s budget) — the user Stop scenario.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                run.cancel()
                return await run.value
            }
            let elapsedMS = Int(Date().timeIntervalSince(started) * 1000)
            expect("bug_sandbox-user-cancel-misreported-timeout: a run ended by user cancellation is not reported as 'command timed out'",
                   !result.stderr.contains("command timed out after"),
                   "cancelled at ~1.5s of a 120s budget → exit \(result.exitCode), stderr '\(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))', elapsed \(elapsedMS)ms")
            try? fm.removeItem(at: scratch)
        }

        // bug_systemhogs-scan-mainactor-sync-treewalk: the Space Hogs page
        // re-measures three TCC-protected trees (MobileSync/Backup, ~/Library/
        // Mail, ~/Library/Messages) on EVERY visit and after every page
        // action. Two halves, both verified: ① SystemHogsView.scan()
        // (SystemHogsView.swift:96) calls SystemHogs.reports() synchronously
        // — no await/detach — inside a View method, so the walk runs on the
        // main actor (structural: same page's async let tmutil/docker/brew
        // calls all detach; AnalyzeView.swift:348/:501 always goes
        // Task.detached + parallelSize). ② SystemHogs.measure
        // (SystemHogs.swift:44) calls the UNCACHED ScanEngine.size
        // (fm.enumerator full-tree walk) instead of the mtime-guarded
        // cachedSize (ScanEngine.swift:341) every other sync measuring call
        // site uses. ① is pinned by reading; THIS case pins ② deterministically:
        // a warm SizeCache entry for an unchanged directory must be served,
        // not re-walked.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-hogs-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            try Data(repeating: 3, count: 2048).write(to: scratch.appendingPathComponent("payload.bin"))
            defer { try? fm.removeItem(at: scratch) }
            // Same swap-in/restore of the real cache file the size-cache
            // section above uses — the user's warm entries must survive.
            let cacheBackup = fm.fileExists(atPath: SizeCache.fileURL.path)
                ? try? Data(contentsOf: SizeCache.fileURL) : nil
            SizeCache.shared.clear()
            defer {
                SizeCache.shared.clear()
                if let cacheBackup {
                    try? cacheBackup.write(to: SizeCache.fileURL, options: .atomic)
                }
                // Re-seat the restored bytes in the singleton's memory —
                // without this the next insert's throttled whole-store
                // persist writes fixture-only entries over the restore and
                // the backed-up warm entries are lost.
                SizeCache.shared.reloadFromDisk()
            }
            // A distinctive warm entry; the directory is never touched after
            // storing, so cachedSize/parallelSize would serve exactly this.
            SizeCache.shared.store(scratch, summary: ScanEngine.SizeSummary(bytes: 7, files: 7))
            let warm = SizeCache.shared.lookup(scratch)
            let measured = SystemHogs.measure(scratch.path)
            expect("bug_systemhogs-scan-mainactor-sync-treewalk: a warm SizeCache entry with an unchanged directory must be served by SystemHogs.measure, not re-walked",
                   warm?.bytes == 7 && measured.bytes == 7 && measured.measurable,
                   "seeded warm entry 7 B/7 files; cache lookup served \(warm.map { "\($0.bytes) B" } ?? "nil"); SystemHogs.measure returned \(measured.bytes) B (measurable: \(measured.measurable))")
        } catch {
            expect("bug_systemhogs-scan-mainactor-sync-treewalk: a warm SizeCache entry with an unchanged directory must be served by SystemHogs.measure, not re-walked",
                   false, "fixture setup failed: \(error)")
        }

        // bug_cleanrecord-requestedbytes-dual-semantics: CleanRecord.
        // requestedBytes (Models.swift:138, "requested") is written with TWO
        // meanings: the Clean/AI paths record the user's selection sum
        // INCLUDING failed items (CleanViewModel.swift:263+286,
        // ToolRegistry.swift:279, likewise LargeFiles/Orphans), while the
        // uninstall batch path records the ACTUAL freed amount —
        // UninstallEngine.batchUninstall (UninstallEngine.swift:386-389)
        // writes requestedBytes == freedBytes, so a failed app's bytes vanish
        // from the request field. Same field, drifting semantics per source;
        // the audit file and JSON export (CleanExecutor.swift:237-242) hand
        // external readers both shapes (CSV omits the field, in-app readers:
        // none). Contract pinned here: a run that REQUESTED more than it
        // freed — one failed item — must keep that difference in
        // requestedBytes, whichever source wrote it.
        do {
            let fm = FileManager.default
            let backup = HistoryStore.load()
            defer { HistoryStore.save(backup) }
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-rb-\(UUID().uuidString)", isDirectory: true)
            let okURL = root.appendingPathComponent("Keep.app", isDirectory: true)
            try fm.createDirectory(at: okURL.appendingPathComponent("Contents/MacOS"),
                                   withIntermediateDirectories: true)
            fm.createFile(atPath: okURL.appendingPathComponent("Contents/MacOS/Keep").path,
                          contents: Data(repeating: 1, count: 64))
            // Never created → removeItem throws → fallback:false returns
            // .failed immediately (no admin/GUI elevation, see
            // deleteBundleWithAdminFallback:239-254).
            let goneURL = root.appendingPathComponent("Gone.app", isDirectory: true)
            defer { try? fm.removeItem(at: root) }
            let ok = UninstallEngine.AppEntry(id: okURL.path, name: "Keep", url: okURL,
                                              bundleID: "com.moppet.smoke.rb-ok", bytes: 0)
            let gone = UninstallEngine.AppEntry(id: goneURL.path, name: "Gone", url: goneURL,
                                                bundleID: "com.moppet.smoke.rb-gone", bytes: 0)
            let outcome = awaitSync {
                await UninstallEngine.batchUninstall(
                    apps: [ok, gone], sizes: [ok.id: 100, gone.id: 200],
                    withData: false, appendRecord: true, fallback: false)
            }
            let record = HistoryStore.load().last { $0.source == .uninstallBatch }
            expect("bug_cleanrecord-requestedbytes-dual-semantics: a run with a failed item keeps requested > freed in the uninstall batch record",
                   outcome.trashed.count == 1 && outcome.failed.count == 1
                   && record != nil
                   && record?.requestedBytes == 300 && record?.freedBytes == 100,
                   "trashed \(outcome.trashed.count), failed \(outcome.failed.count); record requestedBytes=\(record?.requestedBytes ?? -1) freedBytes=\(record?.freedBytes ?? -1) — requestedBytes collapsed onto freedBytes")
        } catch {
            expect("bug_cleanrecord-requestedbytes-dual-semantics: a run with a failed item keeps requested > freed in the uninstall batch record",
                   false, "fixture setup failed: \(error)")
        }

        // bug_scheduler-install-orphan-plist-on-bootstrap-failure: install()
        // writes com.moppet.schedule.plist into ~/Library/LaunchAgents BEFORE
        // bootstrapping (Scheduler.swift:113-117) and has no rollback when
        // Launchd.bootstrap throws. ~/Library/LaunchAgents is auto-loaded by
        // launchd at login (man launchd.plist, FILES), so a "failed" install
        // silently arms itself for the next login while the UI shows "Failed"
        // — and isInstalled (file existence only) then reports "Installed".
        // The probe child forbids new process creation (RLIMIT_NPROC=0) so
        // every launchctl spawn fails at posix_spawn and bootstrap throws
        // with the exact production failure shape WITHOUT touching the real
        // launchd state. The child must survive that throw with NO plist left
        // behind. Skipped when a schedule plist already exists here — the
        // probe must never disturb a real installation (its bootout targets
        // the real label).
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: Scheduler.plistURL.path) {
                print("− bug_scheduler-install-orphan-plist-on-bootstrap-failure: skipped — com.moppet.schedule.plist already exists on this machine")
            } else {
                // Hygiene net: if the child dies before its own cleanup, the
                // freshly written plist must not outlive this run.
                defer { try? fm.removeItem(at: Scheduler.plistURL) }
                expect("bug_scheduler-install-orphan-plist-on-bootstrap-failure: a failed bootstrap leaves no orphan plist in LaunchAgents",
                       bugProbeSurvived("scheduler-install-orphan-plist-on-bootstrap-failure"))
            }
        }

        // bug_scheduler-install-refresh-failure-destroys-existing-schedule:
        // the destructive mirror image of the orphan-plist case above. That
        // probe covers a FRESH install (no pre-existing plist, where deleting
        // the leftover is the correct rollback); this one covers a REFRESH —
        // a plist ALREADY EXISTS (an installed, working schedule) when
        // install() runs. install() overwrites the plist BEFORE bootstrapping
        // (Scheduler.swift:118-119 — the pre-existing bytes are destroyed on
        // disk), boots the loaded agent out (:121), and when bootstrap throws
        // the catch deletes the only plist left (:129) and rethrows — the
        // previously working schedule ends up fully uninstalled: no plist
        // (nothing re-arms at the next login, the auto-load the rollback
        // comment itself cites), no loaded instance, while settings.save()
        // (:132) only runs on success so the persisted defaults keep
        // enabled=true and the Settings row keeps advertising a schedule
        // that no longer exists (uninstall() :135-139 would have flipped
        // enabled=false). The catch must restore the PRE-EXISTING bytes, not
        // remove the file. Same probe isolation as the twin (RLIMIT_NPROC=0
        // → every launchctl spawn fails at posix_spawn; nothing touches the
        // real launchd state). Skipped when a schedule plist already exists
        // here — the probe must never overwrite a real installation's bytes.
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: Scheduler.plistURL.path) {
                print("− bug_scheduler-install-refresh-failure-destroys-existing-schedule: skipped — com.moppet.schedule.plist already exists on this machine")
            } else {
                // Hygiene net: the probe-owned plist must not outlive this run.
                defer { try? fm.removeItem(at: Scheduler.plistURL) }
                expect("bug_scheduler-install-refresh-failure-destroys-existing-schedule: a failed refresh must preserve the pre-existing schedule plist bytes",
                       bugProbeSurvived("scheduler-install-refresh-failure-destroys-existing-schedule"))
            }
        }

        // bug_netcheckup-install-orphan-plist-on-bootstrap-failure:
        // NetworkCheckup.install writes com.moppet.netcheckup.plist into
        // ~/Library/LaunchAgents BEFORE bootstrapping (NetworkCheckup.swift
        // :70-77) and — unlike Scheduler.install, which rolls the fresh plist
        // back in a do/catch (Scheduler.swift:122-131, man launchd.plist
        // FILES) — has no rollback when Launchd.bootstrap throws. A "failed"
        // install therefore leaves the weekly net-report agent armed for the
        // next login while the CLI printed "install failed", and isInstalled
        // (file existence only) reports "installed". Same probe isolation as
        // the scheduler twin above: the child forbids new process creation so
        // bootstrap throws WITHOUT touching the real launchd state (every
        // launchctl spawn dies at posix_spawn; launchd reads the plist file
        // only at login/bootstrap, never mid-session).
        // This machine may carry a REAL com.moppet.netcheckup.plist (a
        // previous --net-checkup install). install() always writes that fixed
        // path — homeDirectoryForCurrentUser ignores $HOME, so the probe
        // cannot be pointed at a scratch home — so the parent moves the real
        // plist aside (rename: atomic, bit-identical) for the ~seconds the
        // child runs and restores it afterwards; launchd never sees the gap.
        // A run killed between move and restore is recovered at the start of
        // the next run from the .moppet-smoke-backup file.
        do {
            let fm = FileManager.default
            let realPlist = NetworkCheckup.plistURL
            let backup = realPlist.appendingPathExtension("moppet-smoke-backup")
            func restoreBackup() {
                guard fm.fileExists(atPath: backup.path) else { return }
                // Anything now sitting at realPlist was written by the probe
                // child (the real file lives in the backup) — replace it.
                try? fm.removeItem(at: realPlist)
                try? fm.moveItem(at: backup, to: realPlist)
            }
            // Recovery first: an interrupted earlier run may have left the
            // real plist missing with its backup still beside it.
            if !fm.fileExists(atPath: realPlist.path),
               fm.fileExists(atPath: backup.path) {
                restoreBackup()
                print("− bug_netcheckup-install-orphan-plist-on-bootstrap-failure: recovered the real plist from an interrupted earlier probe run")
            }
            let realPlistMovedAside = fm.fileExists(atPath: realPlist.path)
                ? (try? fm.moveItem(at: realPlist, to: backup)) != nil : true
            if !realPlistMovedAside {
                expect("bug_netcheckup-install-orphan-plist-on-bootstrap-failure: a failed bootstrap leaves no orphan plist in LaunchAgents",
                       false, "could not move the existing com.moppet.netcheckup.plist aside — probe skipped for safety")
            } else {
                defer { restoreBackup() }
                expect("bug_netcheckup-install-orphan-plist-on-bootstrap-failure: a failed bootstrap leaves no orphan plist in LaunchAgents",
                       bugProbeSurvived("netcheckup-install-orphan-plist-on-bootstrap-failure"))
            }
        }

        // bug_scheduler-describe-weekday-index-crash: describe() indexes
        // weekdays[settings.weekday - 1] unguarded (Scheduler.swift:135) while
        // Settings.load() (Scheduler.swift:40-46) decodes ANY persisted Int
        // without clamping — one corrupt `schedule.settings` weekday (hand
        // `defaults write`, schema drift) traps every Settings render with an
        // array-index fatal error. The probe child routes through the real
        // entry point (load → describe) with weekday 0 and 9; either sanctioned
        // fix — a load-time clamp or a describe-time guard — must let it
        // survive. The defaults key is backed up here and restored after the
        // child exits, trap or no trap, so the corrupt value never outlives
        // the probe.
        do {
            let defaults = UserDefaults.standard
            let scheduleSettingsBackup = defaults.data(forKey: "schedule.settings")
            defer {
                if let scheduleSettingsBackup {
                    defaults.set(scheduleSettingsBackup, forKey: "schedule.settings")
                } else {
                    defaults.removeObject(forKey: "schedule.settings")
                }
            }
            expect("bug_scheduler-describe-weekday-index-crash: weekday 0/9 survive Settings.load()+describe()",
                   bugProbeSurvived("scheduler-describe-weekday-index-crash"))
        }

        // bug_petview-bubble-hardcap-missing-task-nav-reserve: bubbleHardCap
        // (PetView.swift:1115-1121) reserves room only for the mole strip and
        // the VStack spacing, and targetPanelHeight (PetView.swift:1169-1174)
        // then adds the task-result nav strip (30pt when ≥2 task answers are
        // showing) ON TOP of that cap. syncPanelSize (PetView.swift:1190-1204)
        // pins the BOTTOM edge and grows the panel by the full target height,
        // so whenever the card is clamped by screen room (bubbleCardHeight ==
        // bubbleHardCap) the panel top lands at visible.maxY - 8 + nav — with
        // nav = 30 that is 22pt INTO the menu-bar occlusion zone: exactly the
        // prev/next strip you need to page through several task results sits
        // under the menu bar (the card itself stays on screen — nav 26 +
        // spacing 4 land the card top on visible.maxY - 8 by design).
        // Geometry-only seam: PetView(panel:bus:bubbleVisible:) +
        // smokeVerticalBudget expose the LIVE private budget math; the panel
        // sits 600pt below the screen top so the room cap (312pt) clamps below
        // the 520pt design ceiling on every display, and no window is ever
        // ordered front.
        do {
            let defaults = UserDefaults.standard
            let scaleBackup = defaults.double(forKey: "pet.sizeScale")
            let hadScale = defaults.object(forKey: "pet.sizeScale") != nil
            let bus = PetBus.shared
            let messageBackup = bus.message
            let messageIDBackup = bus.messageID
            let stateBackup = bus.state
            let hideIntervalBackup = bus.messageHideInterval
            defer {
                bus.say("")                      // clears the task-answer queue
                bus.message = messageBackup
                bus.messageID = messageIDBackup
                bus.state = stateBackup
                bus.messageHideInterval = hideIntervalBackup
                if hadScale { defaults.set(scaleBackup, forKey: "pet.sizeScale") }
                else { defaults.removeObject(forKey: "pet.sizeScale") }
            }
            MainActor.assumeIsolated {
                PetSettings.sizeScale = 1.0      // mole strip = canonical 270pt
                let panel = PetPanel(
                    contentRect: NSRect(x: 400, y: 300, width: 250, height: 400),
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
                // Parked 600pt below ITS OWN screen's top — dragging the pet
                // upward is a normal user placement, and it makes the room cap
                // (312pt) clamp below the 520pt design ceiling on every
                // display. Never ordered front — pure geometry; the
                // visibleFrame fallback mirrors bubbleHardCap's own.
                let parked = panel.screen?.visibleFrame ?? panel.frame
                panel.setFrameOrigin(NSPoint(x: parked.minX + 400,
                                             y: parked.maxY - 600))
                let view = PetView(panel: panel, engine: MatePetEngine(), bus: bus, bubbleVisible: true)
                let longAnswer = String(repeating: "很长的回答内容需要滚动才能看完。", count: 50)
                bus.say(longAnswer)              // long answer, no task results yet
                let noNav = view.smokeVerticalBudget
                bus.enqueueTaskAnswer(taskID: "smoke-1", title: "任务一",
                                      text: longAnswer, status: "completed")
                bus.enqueueTaskAnswer(taskID: "smoke-2", title: "任务二",
                                      text: longAnswer, status: "completed")
                let withNav = view.smokeVerticalBudget
                let screenTop = (panel.screen?.visibleFrame ?? panel.frame).maxY
                let topNoNav = panel.frame.minY + noNav.panel
                let topWithNav = panel.frame.minY + withNav.panel
                expect("bug_petview-bubble-hardcap-missing-task-nav-reserve: control — without the nav strip the room-clamped bubble keeps an 8pt top margin",
                       topNoNav <= screenTop + 0.5,
                       "panel bottom y=\(Int(panel.frame.minY)), nav=0 → top=\(Int(topNoNav)) vs screen top \(Int(screenTop)) "
                           + "(card=\(Int(noNav.card)) hardCap=\(Int(noNav.hardCap)) mole=\(Int(noNav.mole)))")
                expect("bug_petview-bubble-hardcap-missing-task-nav-reserve: a room-clamped bubble showing the task nav strip still keeps the whole panel on screen",
                       abs(withNav.card - withNav.hardCap) < 0.5 && withNav.hardCap < 500
                           && topWithNav <= screenTop + 0.5,
                       "panel bottom y=\(Int(panel.frame.minY)), nav=30 → top=\(Int(topWithNav)) vs screen top \(Int(screenTop)) — over by \(Int(topWithNav - screenTop))pt "
                           + "(card=\(Int(withNav.card)) hardCap=\(Int(withNav.hardCap)) mole=\(Int(withNav.mole)))")
            }
        }

        // bug_purge-artifacts-mcp-custom-roots-unpurgeable: the pipeline the
        // two tool descriptions advertise is find_project_artifacts →
        // purge_artifacts ("Absolute artifact directory paths from
        // find_project_artifacts"). find_project_artifacts accepts ARBITRARY
        // caller roots (ToolRegistry.swift:342-345), but purge_artifacts'
        // member check re-scans ONLY PurgeEngine.defaultRoots()
        // (ToolRegistry.swift:366) and has no roots parameter — an artifact
        // found under a caller root outside the seven default developer dirs
        // never matches, so the check throws "not a known regenerable
        // artifact" and the model has no MCP way to purge it. Fixture: a real
        // artifact dir under a custom root INSIDE home — SafetyGuard requires
        // home containment (SafetyGuard.swift:199), so a /tmp fixture would
        // fail the purge for the wrong reason even after the member check is
        // fixed. Hidden root on purpose: it must not be one of the seven
        // default roots, and walk() only skips dot-prefixed entries INSIDE a
        // root, never the root's own contents.
        do {
            let fm = FileManager.default
            let root = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".moppet-smoke-purgebug-\(UUID().uuidString)", isDirectory: true)
            let artifact = root.appendingPathComponent("project/node_modules", isDirectory: true)
            try fm.createDirectory(at: artifact, withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: 2048).write(to: artifact.appendingPathComponent("chunk.bin"))
            defer { try? fm.removeItem(at: root) }
            // Step 1 — the find half accepts the custom root and reports the
            // artifact (rows print "kind @ parent", exactly what the model
            // sees and reconstructs the path from).
            let found = executeSync("find_project_artifacts", args: ["roots": [root.path]])
            let findReported = found.contains("node_modules") && found.contains(root.path)
            // Step 2 — the purge half must accept the artifact path step 1
            // just reported for this root.
            let purged = executeSync("purge_artifacts",
                                     args: ["paths": [artifact.path], "confirmed": true])
            expect("bug_purge-artifacts-mcp-custom-roots-unpurgeable: an artifact find_project_artifacts reports under a caller-supplied root is purgeable by purge_artifacts",
                   findReported && purged.contains("directories removed"),
                   "find reported the artifact under the custom root: \(findReported); purge → \(String(purged.prefix(200)))")
        } catch {
            expect("bug_purge-artifacts-mcp-custom-roots-unpurgeable: an artifact find_project_artifacts reports under a caller-supplied root is purgeable by purge_artifacts",
                   false, "fixture setup failed: \(error)")
        }

        // bug_purge-symlink-candidates-follow-and-misreport: walk() tests every
        // entry with fileExists(atPath:isDirectory:) (PurgeEngine.swift:79) —
        // stat semantics — so a SYMBOLIC LINK to a directory passes as one:
        // an artifact-named link (the node_modules/DerivedData-symlinked-
        // elsewhere layout) is appended as a candidate (:80-81), and a
        // non-artifact-named link is RECURSED INTO (:82-84) — trees outside
        // the declared roots get pulled into the candidate list by string
        // path, while their real content lives at the RESOLVED location.
        // purge() acts on those candidates via SafetyGuard.checkDeletable,
        // which resolves symlinks first (SafetyGuard.swift:186): a resolved
        // target inside home is DELETED there — real content the user never
        // declared as a scan root (a resolved target outside home is merely
        // "blocked by safety guard", a dead GUI entry). Contrast the sibling
        // deleter BatchDeleter.expand (BatchDeleter.swift:216-236), which
        // deliberately does the opposite: isSymbolicLink entries are leaves,
        // never descended. (Verified separately: an artifact-named SYMLINK
        // candidate is appended by walk but never reported — ScanEngine.size's
        // enumerator(at:) (ScanEngine.swift:324) yields zero entries for a
        // symlink root, so PurgeEngine.swift:95's bytes > 0 guard drops it;
        // the first assertion below pins that no target-tree-sized link
        // candidate may appear either way. removeItem on a symlink unlinks
        // only the link, so purge() would not delete such a tree — but it
        // WOULD delete a real tree reached THROUGH a symlinked ancestor.)
        // Fixture under home like the purge-artifacts bug above: a scan root
        // plus two trees OUTSIDE the root (inside home), reachable only
        // through symlinks.
        do {
            let fm = FileManager.default
            let base = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".moppet-smoke-symbug-\(UUID().uuidString)", isDirectory: true)
            let root = base.appendingPathComponent("scanroot", isDirectory: true)
            let project = root.appendingPathComponent("project", isDirectory: true)
            let targetTree = base.appendingPathComponent("target-tree", isDirectory: true)
            let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
            try fm.createDirectory(at: project, withIntermediateDirectories: true)
            try fm.createDirectory(at: targetTree, withIntermediateDirectories: true)
            try fm.createDirectory(at: elsewhere.appendingPathComponent("sub/build", isDirectory: true),
                                   withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: 2_000_000)
                .write(to: targetTree.appendingPathComponent("big.bin"))
            try Data(repeating: 0x41, count: 1_000_000)
                .write(to: elsewhere.appendingPathComponent("sub/build/blob.bin"))
            // A REAL artifact dir inside the root: the control proving the scan
            // still reports ordinary candidates after a symlink fix.
            let control = project.appendingPathComponent("target", isDirectory: true)
            try fm.createDirectory(at: control, withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: 100).write(to: control.appendingPathComponent("small.bin"))
            let link = project.appendingPathComponent("node_modules")
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: targetTree.path)
            let linked = project.appendingPathComponent("linked")
            try fm.createSymbolicLink(atPath: linked.path, withDestinationPath: elsewhere.path)
            defer { try? fm.removeItem(at: base) }

            let artifacts = awaitSync { await PurgeEngine.scan(roots: [root]) }
            let controlFound = artifacts.contains { $0.url.path == control.path }
            // ① The artifact-named symlink must never surface as a candidate
            //    carrying its target tree's bytes (today it is absent — the
            //    bytes > 0 guard drops the 0-byte enumeration of a symlink
            //    root; a symlink-aware fix must keep it absent, not resurface
            //    it mis-sized).
            let linkCandidate = artifacts.first { $0.url.path == link.path }
            let scanReport = artifacts
                .map { "\($0.url.lastPathComponent)=\($0.bytes)" }
                .joined(separator: ", ")
            let linkDetail = linkCandidate
                .map { "present with \($0.bytes) bytes (its resolved target tree)" } ?? "absent"
            expect("bug_purge-symlink-candidates-follow-and-misreport: an artifact-named SYMBOLIC LINK is not reported as a candidate carrying its target tree's bytes",
                   controlFound && linkCandidate == nil,
                   "scan reported: [\(scanReport)] — link candidate \(linkDetail), "
                   + "real-artifact control found: \(controlFound)")
            // ② Recursion must not enter a non-artifact-named link: the build
            //    dir reachable ONLY through the symlink (real content lives
            //    under base/elsewhere, outside the scan root) must not be a
            //    candidate either.
            let throughLink = artifacts.first { $0.url.path.hasPrefix(linked.path) }
            let throughDetail = throughLink
                .map { "\($0.url.path) — resolves outside the root to \($0.url.resolvingSymlinksInPath().path)" } ?? "none"
            expect("bug_purge-symlink-candidates-follow-and-misreport: walk does not descend through a non-artifact-named symlink into trees outside the scan roots",
                   throughLink == nil,
                   "candidate(s) under the symlink: \(throughDetail)")
        } catch {
            expect("bug_purge-symlink-candidates-follow-and-misreport: an artifact-named SYMBOLIC LINK is not reported as a candidate carrying its target tree's bytes",
                   false, "fixture setup failed: \(error)")
        }

        // bug_docker-mcp-prune-audit-freedbytes-zero: docker_prune appends its
        // audit record with hardcoded zeros — requestedBytes: 0, freedBytes: 0,
        // item bytes: 0 (ToolRegistry.swift:738-743) — even when the prune
        // output it RETURNS says "Total reclaimed space: 5.2GB" (the raw
        // output IS the tool's return text, :744). The same batch of fixes
        // added the measured API (DockerEngine.reclaimedBytes(in:),
        // DockerEngine.swift:169-176) and wired it into the GUI sibling
        // (SystemHogsView.runConfirmed:709-716 — empty output = 0 as a fact,
        // missing line = unmeasured) but never into the MCP tool, so
        // CleanExecutor.totals (item.bytes sum, CleanExecutor.swift:147-152;
        // freedBytes sparkline :159) records every MCP-triggered prune as
        // 0 B. brew_cleanup (:753-757) hardcodes the same zeros with
        // HomebrewEngine.cleanupFootprint() equally available — but brewBin()
        // resolves only the absolute /opt/homebrew|/usr/local paths, so
        // pinning it would require running the REAL destructive `brew
        // cleanup`; only the docker site is pinned here (dockerBin() consults
        // `which` FIRST, so a PATH-injected no-op stub stands in for docker —
        // the stub deletes nothing).
        do {
            let fm = FileManager.default
            let fakeDir = fm.temporaryDirectory
                .appendingPathComponent("moppet-dockerbug-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: fakeDir, withIntermediateDirectories: true)
            let fakeDocker = fakeDir.appendingPathComponent("docker")
            try Data("#!/bin/sh\necho \"Deleted Containers:\"\necho \"abc\"\necho \"Total reclaimed space: 5.2GB\"\n".utf8)
                .write(to: fakeDocker)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeDocker.path)
            defer { try? fm.removeItem(at: fakeDir) }
            // PATH is process-global shared state — save, prepend, restore.
            let savedPATH = ProcessInfo.processInfo.environment["PATH"] ?? ""
            setenv("PATH", fakeDir.path + ":" + savedPATH, 1)
            defer { setenv("PATH", savedPATH, 1) }
            // Safety: only proceed when `which docker` — the exact lookup
            // DockerEngine.dockerBin() performs first — resolves to the stub;
            // otherwise this machine's REAL `docker system prune -f` could
            // run, which a smoke run must never do.
            let which = Process()
            which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
            which.arguments = ["docker"]
            let whichPipe = Pipe()
            which.standardOutput = whichPipe
            which.standardError = FileHandle.nullDevice
            var resolved = ""
            if (try? which.run()) != nil {
                which.waitUntilExit()
                resolved = String(data: whichPipe.fileHandleForReading.readDataToEndOfFile(),
                                  encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            if resolved != fakeDocker.path {
                print("− bug_docker-mcp-prune-audit-freedbytes-zero: skipped — stub docker is not first on PATH (resolved: \(resolved)); refusing to risk the real prune")
            } else {
                let backup = HistoryStore.load()
                defer { HistoryStore.save(backup) }
                _ = executeSync("docker_prune", args: ["confirmed": true])
                let record = HistoryStore.load().last { $0.source == .hogs
                    && $0.items.contains { $0.path == "docker system prune" } }
                let item = record?.items.first { $0.path == "docker system prune" }
                expect("bug_docker-mcp-prune-audit-freedbytes-zero: docker_prune's audit record carries the reclaimed bytes docker reported (5.2GB), not 0",
                       record != nil && item?.bytes == 5_200_000_000 && record?.freedBytes == 5_200_000_000,
                       "docker reported \"Total reclaimed space: 5.2GB\"; record freedBytes=\(record?.freedBytes ?? -1), item bytes=\(item?.bytes ?? -1), success=\(item?.success ?? false), error=\(item?.error ?? "nil")")
            }
        } catch {
            expect("bug_docker-mcp-prune-audit-freedbytes-zero: docker_prune's audit record carries the reclaimed bytes docker reported (5.2GB), not 0",
                   false, "fixture setup failed: \(error)")
        }

        // bug_launchitems-disable-plist-only-override-defeated: the engine
        // fix IS landed (LaunchItemsEngine.setEnabled now writes
        // `launchctl disable/enable <domain>/<label>` next to the plist key
        // — the override DB man launchd.plist documents as overriding the
        // plist Disabled key). This pinned case is ROLLED BACK for now:
        // its assertion read the DB back via `launchctl print-disabled
        // gui/$(id -u)` through OptimizeEngine.shell IMMEDIATELY after the
        // engine's disable, and that read proved UNRELIABLE on this
        // machine — the same query intermittently returns the full DB, the
        // DB without the fresh entry, or a completely EMPTY response
        // (0 bytes, exit 0) from any Process-spawned child, with windows
        // spanning 30s+, while the WRITE itself lands and persists
        // (verified: a pre-seeded "=> enabled" override was flipped to
        // "=> disabled" by the engine's disable during a smoke run). The
        // functional outcome is covered by that manual verification until a
        // launchd-side stable readback (or a reliable flush trigger) is
        // found. Residue note: the engine's launchctl disable leaves one
        // permanently-removable-only-by-flipping override entry per
        // disabled label — launchd ignores labels without their plist.

        // bug_applypatch-reverse-hunks-ascending-search-misapply: hunks are
        // applied in REVERSE order (ApplyPatch.swift:332) while findHunkStart
        // searches ascending from 0 (:350) — a later hunk steals the EARLIEST
        // match in the file, and searchCeiling then locks the earlier hunk
        // into the window below that stolen position (:342). Both misapply
        // (two hunks land on the same occurrence, silently corrupting the
        // file) and false rejection (a legal patch whose later anchor appears
        // earlier throws contextMismatch) come out of the same ordering bug.
        do {
            let ws = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-bug10-hunks-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: ws) }
            // Form 1 — two hunks sharing one anchor: codex applies top-down, so
            // hunk 1 inserts Y after the FIRST X and hunk 2 inserts Z after the
            // SECOND X ("X\nY\nA\nX\nZ\nB").
            try "X\nA\nX\nB".write(to: ws.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
            _ = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Update File: f.txt\n@@\n X\n+Y\n@@\n X\n+Z\n*** End Patch",
                workspaceRoot: ws)
            let misplaced = (try? String(contentsOf: ws.appendingPathComponent("f.txt"), encoding: .utf8)) ?? ""
            expect("bug_applypatch-reverse-hunks-ascending-search-misapply: two hunks sharing one anchor must land top-down at their own occurrences (X\\nY\\nA\\nX\\nZ\\nB), not both on the first one",
                   misplaced == "X\nY\nA\nX\nZ\nB",
                   "file is now \(misplaced.debugDescription)")
            // Form 2 — hunk 1 anchors on A, hunk 2 on X (X appears BEFORE A in
            // the file): the same legal patch is rejected because the ceiling
            // was tightened to 0 and A fell outside the search window.
            try "X\nA\nX\nB".write(to: ws.appendingPathComponent("g.txt"), atomically: true, encoding: .utf8)
            var gMismatch: String?
            do {
                _ = try ApplyPatch.apply(
                    "*** Begin Patch\n*** Update File: g.txt\n@@\n A\n+Y\n@@\n X\n+Z\n*** End Patch",
                    workspaceRoot: ws)
            } catch {
                gMismatch = error.localizedDescription
            }
            expect("bug_applypatch-reverse-hunks-ascending-search-misapply: a legal two-hunk patch whose later anchor appears earlier in the file must still apply, not throw contextMismatch",
                   gMismatch == nil,
                   "threw: \(gMismatch ?? "nothing")")
        } catch {
            expect("bug_applypatch-reverse-hunks-ascending-search-misapply: two-hunk ordering", false,
                   "fixture setup failed: \(error)")
        }

        // bug_applypatch-update-file-whitelist-bypass: *** Delete File: and
        // *** Move to: throw PatchError.protected on a whitelisted target
        // (ApplyPatch.swift:255-257, :266-268), but *** Update File: rewrites
        // the very same file with NO whitelist gate (:240-248) — a data-loss
        // path equivalent to delete, so the protection is decorative there.
        do {
            let ws = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-bug10-wl-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: ws) }
            let secret = ws.appendingPathComponent("secret.txt")
            try "keep\nme\n".write(to: secret, atomically: true, encoding: .utf8)
            // isWhitelisted has no URL injection point (SafetyGuard.swift:250
            // always reads the real whitelist file), so back up the user's
            // real whitelist file VERBATIM, point it at the fixture, and
            // restore after (a patterns-only restore would drop comments).
            let originalWhitelist = try? String(contentsOf: SafetyGuard.whitelistURL, encoding: .utf8)
            defer {
                if let text = originalWhitelist {
                    try? text.write(to: SafetyGuard.whitelistURL, atomically: true, encoding: .utf8)
                    // Deterministic mtime bump: the parse cache is keyed by
                    // mtime and a same-second rewrite would legitimately hit.
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date().addingTimeInterval(5)],
                        ofItemAtPath: SafetyGuard.whitelistURL.path)
                    _ = SafetyGuard.loadWhitelistPatterns()
                } else {
                    try? FileManager.default.removeItem(at: SafetyGuard.whitelistURL)
                    _ = SafetyGuard.loadWhitelistPatterns()
                }
            }
            try SafetyGuard.saveWhitelistPatterns([secret.resolvingSymlinksInPath().path])
            expect("bug_applypatch-update-file-whitelist-bypass: control — the fixture path is whitelisted",
                   SafetyGuard.isWhitelisted(secret))
            let deleted = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Delete File: secret.txt\n*** End Patch", workspaceRoot: ws)
            expect("bug_applypatch-update-file-whitelist-bypass: control — *** Delete File: on the whitelisted fixture is refused",
                   deleted == nil)
            // The bug: the same whitelisted file, fully rewritten by Update.
            let updated = try? ApplyPatch.apply(
                "*** Begin Patch\n*** Update File: secret.txt\n@@\n-keep\n-me\n+rewritten\n+entirely\n*** End Patch",
                workspaceRoot: ws)
            let after = (try? String(contentsOf: secret, encoding: .utf8)) ?? ""
            expect("bug_applypatch-update-file-whitelist-bypass: *** Update File: on a whitelisted path must be refused like delete/move — the file must survive untouched",
                   updated == nil && after == "keep\nme\n",
                   "apply succeeded=\(updated != nil), file is now \(after.debugDescription)")
        } catch {
            expect("bug_applypatch-update-file-whitelist-bypass: whitelist gate", false,
                   "fixture setup failed: \(error)")
        }

        // bug_applypatch-phase2-commit-no-rollback: Phase 1 validates every
        // file in memory, but Phase 2 (ApplyPatch.swift:295-318) commits the
        // planned steps one by one with no journal/compensation — a mid-commit
        // IO failure leaves the earlier steps already applied, contradicting
        // the :218-221 promise about multi-file patches.
        do {
            let ws = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-bug10-commit-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            let ro = ws.appendingPathComponent("ro", isDirectory: true)
            try FileManager.default.createDirectory(at: ro, withIntermediateDirectories: true)
            try "one\n".write(to: ws.appendingPathComponent("file1.txt"), atomically: true, encoding: .utf8)
            try "two\n".write(to: ro.appendingPathComponent("file2.txt"), atomically: true, encoding: .utf8)
            // Make ONLY the second file's directory unwritable: Phase 1 can
            // still read it (r-x), Phase 2's atomic write then fails there —
            // after file1.txt was already committed.
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ro.path)
                try? FileManager.default.removeItem(at: ws)
            }
            var committed: ApplyPatch.Result?
            var commitError: String?
            do {
                committed = try ApplyPatch.apply(
                    "*** Begin Patch\n*** Update File: file1.txt\n@@\n-one\n+ONE\n*** Update File: ro/file2.txt\n@@\n-two\n+TWO\n*** End Patch",
                    workspaceRoot: ws)
            } catch {
                commitError = error.localizedDescription
            }
            let file1 = (try? String(contentsOf: ws.appendingPathComponent("file1.txt"), encoding: .utf8)) ?? ""
            let file2 = (try? String(contentsOf: ro.appendingPathComponent("file2.txt"), encoding: .utf8)) ?? ""
            expect("bug_applypatch-phase2-commit-no-rollback: control — the patch fails mid-commit on the unwritable ro/file2.txt",
                   committed == nil && commitError != nil && file2 == "two\n",
                   "apply=\(committed?.summary ?? "nil (threw: \(commitError ?? "?"))"), file2=\(file2.debugDescription)")
            expect("bug_applypatch-phase2-commit-no-rollback: a mid-commit IO failure must not leave file1.txt (committed before the failure) mutated",
                   file1 == "one\n",
                   "file1.txt is now \(file1.debugDescription) — Phase 2 wrote it before dying on ro/file2.txt, nothing rolled it back")
        } catch {
            expect("bug_applypatch-phase2-commit-no-rollback: Phase 2 atomicity", false,
                   "fixture setup failed: \(error)")
        }

        // bug_history-start-clean-missing-scan-request: the History empty-state
        // "Start a clean" button (HistoryView.swift:24-30) only calls
        // WindowRouter.shared.showMain() and posts .moppetNavigateClean — whose
        // handler (MoppetApp.swift:471-473) only sets route = .clean. Nobody on
        // that chain arms CleanLaunch.requestScan(), so CleanView.onAppear's
        // guard CleanLaunch.consumeScanRequest() (CleanView.swift:103-105)
        // consumes nothing and the scan never starts: the user lands on a
        // configure-phase Clean page and must press Scan again, while the
        // same-semantics dashboard entry (HomeView.swift:119-122) arms the
        // request before navigating. The closure is reachable headlessly:
        // evaluate the real HistoryView().body, walk the view-value tree to
        // the EmptyStateCard, invoke its action, and require the same armed
        // auto-scan request the dashboard CTA produces. Greens when the
        // closure calls CleanLaunch.requestScan() (fix: HistoryView.swift:24-30).
        do {
            let defaults = UserDefaults.standard
            let autoScanBackup = defaults.object(forKey: "clean.autoScan")
            defer {
                if let autoScanBackup {
                    defaults.set(autoScanBackup, forKey: "clean.autoScan")
                } else {
                    defaults.removeObject(forKey: "clean.autoScan")
                }
            }
            defaults.set(false, forKey: "clean.autoScan")
            // records @State defaults to [] → the body evaluates the
            // empty-state branch that carries the button under test.
            let body = HistoryView().body
            var found: EmptyStateCard?
            func walk(_ value: Any) {
                guard found == nil else { return }
                if let card = value as? EmptyStateCard {
                    found = card
                    return
                }
                for child in Mirror(reflecting: value).children {
                    walk(child.value)
                }
            }
            walk(body)
            if let card = found {
                card.action?()
                expect("bug_history-start-clean-missing-scan-request: the History empty-state 'Start a clean' handoff arms the auto-scan request CleanView consumes",
                       CleanLaunch.consumeScanRequest(),
                       "the real button closure ran but no auto-scan request was armed — it only shows the main window and posts .moppetNavigateClean, whose handler just sets route = .clean; CleanView.onAppear's consumeScanRequest() finds nothing and the page stays in configure")
            } else {
                expect("bug_history-start-clean-missing-scan-request: the History empty-state 'Start a clean' handoff arms the auto-scan request CleanView consumes",
                       false, "harness artifact: no EmptyStateCard found while walking HistoryView().body — probe broken, not the bug")
            }
        }

        // bug_petview-panelheight-omits-userinput-approval-cards: the vertical
        // budget's two formulas enumerate bubble + nav + mole only —
        // targetPanelHeight (PetView.swift:1204-1209) sums
        // bubbleCardHeight + nav + 4 + moleHeight + 6, and bubbleHardCap
        // (PetView.swift:1149-1156) reserves room by subtracting
        // moleHeight + 10 + nav. But the SAME VStack (PetView.swift:948-951)
        // leads with userInputCard and approvalCard, conditionally rendered
        // while UserInputCenter.shared.pending / ApprovalCenter.shared.pending
        // are non-nil — which fully coincides with a visible bubble (a
        // streaming turn / tool call; installs in BrainUserInput.swift and
        // PetBus.swift). The fixed outer frame .frame(width:height:)
        // (:1012-1013) then holds less height than its content needs; the
        // mole strip — the only .layoutPriority(-1) child with no minHeight
        // (:997-998, :1010) — absorbs the whole deficit, violating this
        // section's own contract ("The mole's strip is RESERVED", :1127-1128
        // / "Height kept for the mole", :1134). Same family as
        // bug_petview-bubble-hardcap-missing-task-nav-reserve above, whose fix
        // added the nav term but not the cards. Geometry-only seam: park the
        // panel 600pt below its screen's top (room cap 312pt), use a short
        // answer so the card is never room-clamped, install both pendings on
        // parked continuations (chatSurfaceVisible = true, since headless
        // UserInputCenter.request returns nil otherwise), and compare the
        // live budget before/after.
        do {
            let defaults = UserDefaults.standard
            let scaleBackup = defaults.double(forKey: "pet.sizeScale")
            let hadScale = defaults.object(forKey: "pet.sizeScale") != nil
            let chatVisibleBackup = UserInputCenter.chatSurfaceVisible
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    UserInputCenter.shared.pending?.respond(nil)
                    ApprovalCenter.shared.dismissPendingAsDenied()
                    UserInputCenter.chatSurfaceVisible = chatVisibleBackup
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                    if hadScale { defaults.set(scaleBackup, forKey: "pet.sizeScale") }
                    else { defaults.removeObject(forKey: "pet.sizeScale") }
                }
                PetSettings.sizeScale = 1.0      // mole strip = canonical 270pt
                let panel = PetPanel(
                    contentRect: NSRect(x: 400, y: 300, width: 250, height: 400),
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
                // Same 600pt-below-the-top parking as the nav-reserve test:
                // room cap 312pt on every display. Never ordered front.
                let parked = panel.screen?.visibleFrame ?? panel.frame
                panel.setFrameOrigin(NSPoint(x: parked.minX + 400,
                                             y: parked.maxY - 600))
                let view = PetView(panel: panel, engine: MatePetEngine(), bus: bus, bubbleVisible: true)
                bus.say("简短的回答")             // short answer → card hugs, no clamping
                let noCards = view.smokeVerticalBudget
                // Install both pending surfaces; they park on continuations
                // (dismissed in the defer). The installs run in Tasks on the
                // main actor — pump the run loop so they land.
                UserInputCenter.chatSurfaceVisible = true
                _ = Task { await UserInputCenter.shared.request(
                    questions: [UserInputQuestion(
                        id: "smoke-q1", header: "问题", question: "选哪个目录？",
                        options: [.init(label: "下载", description: "Downloads"),
                                  .init(label: "缓存", description: "Caches")])],
                    source: "smoke-cards") }
                _ = Task { await ApprovalCenter.shared.request(
                    title: "删除缓存目录", detail: "smoke 测试审批",
                    source: "smoke-cards") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                guard UserInputCenter.shared.pending != nil
                        && ApprovalCenter.shared.pending != nil else {
                    expect("bug_petview-panelheight-omits-userinput-approval-cards: a pending input/approval card must grow the panel (mole strip stays reserved)",
                           false, "harness artifact: the pending requests never installed — probe broken, not the bug")
                    return
                }
                let withCards = view.smokeVerticalBudget
                expect("bug_petview-panelheight-omits-userinput-approval-cards: a pending input/approval card must grow the panel (mole strip stays reserved)",
                       withCards.panel >= noCards.panel + 60,
                       "panel \(Int(noCards.panel)) → \(Int(withCards.panel)) with both cards pending — the VStack's two leading cards are unbudgeted, so the whole deficit lands on the layoutPriority(-1) mole strip")
                expect("bug_petview-panelheight-omits-userinput-approval-cards: bubbleHardCap must reserve the cards' room too",
                       withCards.hardCap < noCards.hardCap,
                       "hardCap \(Int(noCards.hardCap)) → \(Int(withCards.hardCap)) with both cards pending — the cap still spends the cards' height")
            }
        }

        // bug_petbus-enqueuetaskanswer-update-steals-reading-index: the UPDATE
        // branch of enqueueTaskAnswer (PetBus.swift:261-263) does
        // `if wasShowing { taskAnswerIndex = index }` — while the user reads
        // some entry, re-reporting ANY queued taskID jumps the reading
        // position to it. That contradicts the documented presentation
        // discipline (:254 「已在看某条结果：新结果只追加到队列尾部，不抢走当前
        // 阅读位置」) and mirrors the append path's `if !wasShowing` (:271)
        // with the condition inverted. Worse, the `guard !wasShowing` at :273
        // skips showCurrentTaskAnswer(), so the message keeps showing the OLD
        // entry while the nav counter (PetView.swift:1258) claims the updated
        // one — index and content diverge until the next page flip. An
        // in-place replacement cannot change any entry's subscript, so the
        // assignment only ever has an effect when the user is reading a
        // DIFFERENT entry — exactly the steal.
        do {
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                }
                // [A] shows (index 0); [B] appends while showing → per the
                // :254 discipline (and :271's `if !wasShowing`) the reading
                // position stays on A.
                bus.enqueueTaskAnswer(taskID: "smoke-upd-a", title: "任务一",
                                      text: "甲的原始结果", status: "completed")
                bus.enqueueTaskAnswer(taskID: "smoke-upd-b", title: "任务二",
                                      text: "乙的原始结果", status: "completed")
                let readingIndex = bus.taskAnswerIndex
                let readingMessage = bus.message
                // B is re-reported (an update) while the user reads A.
                bus.enqueueTaskAnswer(taskID: "smoke-upd-b", title: "任务二",
                                      text: "乙更新后的结果", status: "completed")
                // The counter and the bubble must both still describe A.
                let shownMatchesIndex = bus.currentTaskAnswer.map {
                    bus.message == "**\($0.title)**\n\n\($0.text)"
                } ?? false
                expect("bug_petbus-enqueuetaskanswer-update-steals-reading-index: updating a queued answer while the user reads another keeps the reading position (index, message and counter agree)",
                       bus.taskAnswerIndex == readingIndex && bus.message == readingMessage && shownMatchesIndex,
                       "reading index \(readingIndex) → \(bus.taskAnswerIndex), message diverged from the entry the counter claims (canGoNext=\(bus.canGoNextTaskAnswer))")
            }
        }

        // bug_petbus-enqueuetaskanswer-replace-idle-shows-stale-entry: the
        // REPLACE branch of enqueueTaskAnswer (PetBus.swift:261-268) never
        // re-anchors taskAnswerIndex, and the `guard !wasShowing` fall-through
        // (:278-279) then reopens the bubble on taskAnswers[taskAnswerIndex] —
        // the stale reading position left over from the last browsing session.
        // The documented contract (:255 「气泡空闲/已被点掉：显示最新一条」) says
        // show the newest entry; the append path implements exactly that with
        // `if !wasShowing { taskAnswerIndex = count-1 }` (:276), but an
        // in-place replacement of a NON-displayed entry shows neither the
        // replaced entry nor the newest — an old, already-read entry the user
        // had just dismissed. (The fix note for
        // bug_petbus-enqueuetaskanswer-update-steals-reading-index —
        // "!wasShowing shows the newest" — only holds for the append branch;
        // the replace branch never re-anchors.) Production cannot reach it
        // today (submitTask mints a fresh taskID and finishTask's runState
        // guard enqueues each taskID once), but the smoke seam calls the
        // PetBus API directly.
        do {
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                }
                // [A] shows (index 0); [B] appends while showing → the
                // :254 discipline keeps the reading position on A.
                bus.enqueueTaskAnswer(taskID: "smoke-rep-a", title: "任务一",
                                      text: "甲的原始结果", status: "completed")
                bus.enqueueTaskAnswer(taskID: "smoke-rep-b", title: "任务二",
                                      text: "乙的原始结果", status: "completed")
                // The user dismisses the bubble while reading A (index 0):
                // the reading position stays parked on the entry they ALREADY
                // read (PetView calls noteBubbleHidden on dismissal).
                bus.noteBubbleHidden()
                // B is re-reported (an update) while the bubble is idle. Per
                // :255 the reopened bubble must show the newest entry — the
                // updated B — not the dismissed A.
                bus.enqueueTaskAnswer(taskID: "smoke-rep-b", title: "任务二",
                                      text: "乙更新后的结果", status: "completed")
                expect("bug_petbus-enqueuetaskanswer-replace-idle-shows-stale-entry: re-reporting a queued answer while the bubble is idle must reopen on the updated/newest entry, not the stale reading position (:255)",
                       bus.currentTaskAnswer?.id == "smoke-rep-b"
                           && bus.message == "**任务二**\n\n乙更新后的结果",
                       "bubble reopened on \(bus.currentTaskAnswer?.id ?? "nil") — the old entry the user already read and dismissed, neither the replaced entry nor the newest")
            }
        }

        // bug_petbus-taskanswer-queue-trim-drops-displayed-entry: when the
        // 21st answer arrives the queue trims to 20 and shifts
        // taskAnswerIndex down (PetBus.swift:271-274) — but if the user is
        // READING the entry being dropped (index 0, the oldest, kept on
        // screen by messageHideInterval=0), the wasShowing path returns at
        // :278 without any refresh: the bubble keeps the DROPPED entry's text
        // while the nav counter (PetView.swift:1375) already claims the next
        // one — the same index/content divergence the replace branch guards
        // against with `index == taskAnswerIndex` (:266) and that the fixed
        // update-steals-reading-index bug exhibited. Paging next then lands
        // on the third entry; the second is never shown.
        do {
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                }
                // Fill the queue to its 20-entry cap: the first enqueue shows
                // entry 0 (the oldest) and the rest append silently while
                // showing (wasShowing → :278 returns).
                for i in 1...20 {
                    bus.enqueueTaskAnswer(taskID: "smoke-trim-\(i)", title: "任务\(i)",
                                          text: "第\(i)条结果", status: "completed")
                }
                guard bus.taskAnswers.count == 20, bus.taskAnswerIndex == 0,
                      bus.showingTaskAnswer else {
                    expect("bug_petbus-taskanswer-queue-trim-drops-displayed-entry: trimming the queue while the user reads the dropped entry must keep the bubble text and the nav counter on the same entry",
                           false, "harness artifact: the queue did not fill to the 20-cap with entry 0 on screen (count=\(bus.taskAnswers.count) index=\(bus.taskAnswerIndex) showing=\(bus.showingTaskAnswer)) — probe broken, not the bug")
                    return
                }
                // The 21st result arrives: the trim drops entry 0 — the very
                // entry on screen.
                bus.enqueueTaskAnswer(taskID: "smoke-trim-21", title: "任务21",
                                      text: "第21条结果", status: "completed")
                // Whatever entry the nav counter now claims, the bubble must
                // show that entry.
                let shownMatchesIndex = bus.currentTaskAnswer.map {
                    bus.message == "**\($0.title)**\n\n\($0.text)"
                } ?? false
                expect("bug_petbus-taskanswer-queue-trim-drops-displayed-entry: trimming the queue while the user reads the dropped entry must keep the bubble text and the nav counter on the same entry",
                       bus.showingTaskAnswer && shownMatchesIndex,
                       "bubble still shows the dropped entry while the counter claims \(bus.currentTaskAnswer?.title ?? "nil") (\(bus.taskAnswerIndex + 1)/\(bus.taskAnswerCount)) — index and content diverged until the next page flip")
            }
        }

        // bug_petbus-showcurrent-blocked-branch-hides-nav-strands-index: the
        // blocked branch of showCurrentTaskAnswer (PetBus.swift:304-307)
        // answers "this cannot be shown right now" by flipping
        // showingTaskAnswer to false — but that boolean is ALSO the nav
        // bar's render condition (PetView.swift:1404). Paging while an
        // approval is pending and a result is up (both surfaces coexist:
        // enqueue/showCurrent never clear showingTaskAnswer and approval
        // arrival doesn't either) moves the index FIRST (:296) and THEN hits
        // the guard — the nav vanishes, the bubble keeps the old entry's
        // text, and the reading position has invisibly moved. The session
        // strands until the next task event clears the block.
        do {
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    ApprovalCenter.shared.dismissPendingAsDenied()
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                }
                // [A] shows (index 0); [B] appends while showing → the nav
                // bar is up on A (showing && count > 1, PetView.swift:1404).
                bus.enqueueTaskAnswer(taskID: "smoke-blk-a", title: "任务一",
                                      text: "甲的原始结果", status: "completed")
                bus.enqueueTaskAnswer(taskID: "smoke-blk-b", title: "任务二",
                                      text: "乙的原始结果", status: "completed")
                // An approval arrives while the result bubble (and its nav)
                // is up; the installs run in Tasks on the main actor — pump
                // the run loop so it lands. The request parks on a
                // continuation (denied in the defer).
                _ = Task { await ApprovalCenter.shared.request(
                    title: "删除缓存目录", detail: "smoke 测试审批",
                    source: "smoke-blocked") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                guard ApprovalCenter.shared.pending != nil else {
                    expect("bug_petbus-showcurrent-blocked-branch-hides-nav-strands-index: paging while an approval blocks the bubble must not strand the reading session",
                           false, "harness artifact: the approval never installed — probe broken, not the bug")
                    return
                }
                // The user pages next while the approval card is up.
                let preIndex = bus.taskAnswerIndex
                bus.nextTaskAnswer()
                let shownMatchesIndex = bus.currentTaskAnswer.map {
                    bus.message == "**\($0.title)**\n\n\($0.text)"
                } ?? false
                expect("bug_petbus-showcurrent-blocked-branch-hides-nav-strands-index: paging while an approval blocks the bubble must not strand the reading session (nav stays up, position and content agree)",
                       bus.showingTaskAnswer && shownMatchesIndex,
                       "the blocked flip dropped the nav (showingTaskAnswer=\(bus.showingTaskAnswer)) and moved the index \(preIndex) → \(bus.taskAnswerIndex) while the bubble kept the old entry's text — the reading position moved invisibly and is stranded until the next task event")
            }
        }

        // bug_petbus-announcetask-settle-canceled-on-early-return: the settle
        // switch after applyOnMain (PetBus.swift:245-249) runs UNCONDITIONALLY,
        // even when the closure early-returned without touching any state.
        // Trigger path: a task completes → finishTask
        // (BrainTaskScheduler.swift:466-467) → enqueueTaskAnswer →
        // showCurrentTaskAnswer poses .celebrating and arms the 3.2s settle
        // (PetBus.swift:340-341); inside that window any non-force progress
        // announceTask (refreshTaskSummary, BrainTaskScheduler.swift:351/:521 —
        // state nil → pose .scanning) early-returns at :230 (the result bubble
        // is up and must not be displaced) yet still lands in
        // `default: cancelSettle()` (:248) — the armed settle is canceled and
        // nothing reschedules it (scheduleSettle exists only in say :106/:109,
        // endStreamingTurn :210/:212, announceTask's fall-through :246/:247 and
        // showCurrentTaskAnswer :335/:341), so the repeatForever celebration
        // (PetView.swift:309-316) loops until some unrelated state event.
        do {
            MainActor.assumeIsolated {
                let bus = PetBus.shared
                let messageBackup = bus.message
                let messageIDBackup = bus.messageID
                let stateBackup = bus.state
                let hideIntervalBackup = bus.messageHideInterval
                defer {
                    bus.say("")                  // clears the task-answer queue
                    bus.message = messageBackup
                    bus.messageID = messageIDBackup
                    bus.state = stateBackup
                    bus.messageHideInterval = hideIntervalBackup
                }
                // A task completes: the result bubble goes up (showingTaskAnswer,
                // messageHideInterval = 0) and the celebration settle is armed.
                bus.enqueueTaskAnswer(taskID: "smoke-settle-a", title: "任务一",
                                      text: "完成结果", status: "completed")
                guard bus.state == .celebrating && bus.showingTaskAnswer else {
                    expect("bug_petbus-announcetask-settle-canceled-on-early-return: an early-returning progress announceTask must not cancel the celebration settle",
                           false, "harness artifact: the completed result did not pose celebrating (state=\(bus.state) showing=\(bus.showingTaskAnswer)) — probe broken, not the bug")
                    return
                }
                // A routine progress line arrives inside the settle window
                // (scheduler pump → refreshTaskSummary): non-force, state nil,
                // pose .scanning. The closure early-returns at :230 — it must
                // neither displace the pose nor touch the armed settle.
                bus.announceTask("1 Running")
                guard bus.state == .celebrating else {
                    expect("bug_petbus-announcetask-settle-canceled-on-early-return: an early-returning progress announceTask must not cancel the celebration settle",
                           false, "harness artifact: the early-returned announce displaced the pose itself (state=\(bus.state)) — probe broken, not the bug")
                    return
                }
                // The armed 3.2s settle must still fire → idle (the settle Task
                // hops back to main via applyOnMain; pump the run loop).
                RunLoop.main.run(until: Date().addingTimeInterval(3.6))
                expect("bug_petbus-announcetask-settle-canceled-on-early-return: an early-returning progress announceTask must not cancel the celebration settle",
                       bus.state == .idle,
                       "state still .celebrating after 3.6s — the early-returned announceTask (early return at PetBus.swift:230) still ran default: cancelSettle() (:248), killing the celebration settle armed by showCurrentTaskAnswer (:341); nothing reschedules it, so the repeatForever celebration loops until the next state event")
            }
        }

        // bug_uninstall-slim-appbundle-whitelist-bypass: a user-whitelisted app
        // bundle is refused by every other delete face (SafetyGuard
        // .checkDeletable step 6, BatchDeleter, ApplyPatch, safety_check), but
        // the uninstall engines never ask the whitelist — batchUninstall
        // (UninstallEngine.swift:397-417) and uninstall (:503-520) removeItem
        // the bundle directly, and deleteBundleWithAdminFallback (:267-286)
        // root-rm -rf's it on elevation; the only whitelist reference in the
        // file is isBundlePreferenceExempt (:358-365), which guards related
        // DATA rows, never the bundle itself. The whitelist is the "never
        // touch" contract (SafetyGuard.swift:12-13), so both paths must refuse
        // a whitelisted bundle with the established "whitelisted by user"
        // reason and leave it on disk. Fix shape: an isWhitelisted guard in
        // the bundle loop (isWhitelisted only — /Applications is a legitimate
        // uninstall target, so the full checkDeletable must NOT be applied).
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-wl-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            func fixtureApp(_ name: String) throws -> URL {
                let app = root.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"),
                                       withIntermediateDirectories: true)
                try Data("stub".utf8).write(to: app.appendingPathComponent("Contents/MacOS/\(name)"))
                try Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict><key>CFBundleName</key><string>\(name)</string></dict></plist>
                """.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
                // The whitelist matches the RESOLVED path; /var → /private/var
                // on macOS, so resolve before both the pattern and the entry.
                return app.resolvingSymlinksInPath()
            }
            let appBatch = try fixtureApp("WhitelistGuardBatch.app")
            let appSingle = try fixtureApp("WhitelistGuardSingle.app")
            // Same backup/restore contract as the BatchDeleter whitelist probe
            // above (SmokeTest.swift:227-247): the real whitelist file is
            // swapped verbatim and restored with a deterministic mtime bump.
            let originalWhitelist = try? String(contentsOf: SafetyGuard.whitelistURL, encoding: .utf8)
            defer {
                if let text = originalWhitelist {
                    try? text.write(to: SafetyGuard.whitelistURL, atomically: true, encoding: .utf8)
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date().addingTimeInterval(5)],
                        ofItemAtPath: SafetyGuard.whitelistURL.path)
                    _ = SafetyGuard.loadWhitelistPatterns()
                } else {
                    try? FileManager.default.removeItem(at: SafetyGuard.whitelistURL)
                    _ = SafetyGuard.loadWhitelistPatterns()
                }
            }
            try SafetyGuard.saveWhitelistPatterns([appBatch.path, appSingle.path])
            expect("bug_uninstall-slim-appbundle-whitelist-bypass: precondition — the guard's whitelist covers the fixture bundles",
                   SafetyGuard.isWhitelisted(appBatch) && SafetyGuard.isWhitelisted(appSingle))
            // Batch path (UninstallView's "Uninstall N apps + data" and MCP
            // batch flows). appendRecord:false — this probe must not write a
            // History row of its own.
            let batchOutcome = awaitSync {
                await UninstallEngine.batchUninstall(
                    apps: [UninstallEngine.AppEntry(id: appBatch.path, name: "WhitelistGuardBatch",
                                                    url: appBatch, bundleID: nil, bytes: 100)],
                    sizes: [appBatch.path: 100], withData: false, appendRecord: false)
            }
            expect("bug_uninstall-slim-appbundle-whitelist-bypass: batchUninstall must refuse a whitelisted bundle, not permanently delete it",
                   fm.fileExists(atPath: appBatch.path)
                   && !batchOutcome.trashed.contains { $0.id == appBatch.path }
                   && batchOutcome.failed.contains { $0.reason.contains("whitelisted") },
                   "bundle exists: \(fm.fileExists(atPath: appBatch.path)); trashed \(batchOutcome.trashed.count), failed \(batchOutcome.failed.map { "\($0.name): \($0.reason)" })")
            // Single path (UninstallEngine.uninstall — the GUI detail pane and
            // MCP uninstall_app both land here).
            let single = awaitSync {
                await UninstallEngine.uninstall(
                    app: UninstallEngine.AppEntry(id: appSingle.path, name: "WhitelistGuardSingle",
                                                  url: appSingle, bundleID: nil, bytes: 100),
                    files: [], removeData: false)
            }
            expect("bug_uninstall-slim-appbundle-whitelist-bypass: uninstall must refuse a whitelisted bundle, not permanently delete it",
                   fm.fileExists(atPath: appSingle.path)
                   && !single.appTrashed
                   && single.failed.contains { $1.contains("whitelisted") },
                   "bundle exists: \(fm.fileExists(atPath: appSingle.path)); appTrashed=\(single.appTrashed), failed \(single.failed)")
            try? fm.removeItem(at: root)
        } catch {
            expect("bug_uninstall-slim-appbundle-whitelist-bypass: precondition — the guard's whitelist covers the fixture bundles",
                   false, "fixture setup failed: \(error)")
        }

        // bug_snapshots-delete-audit-prefix-misattribution: failure strings
        // are built "\(<date>): \(message)" (ToolRegistry.swift:729) but
        // attributed back to per-date audit rows with a bare
        // `failures.first { $0.hasPrefix(date) }` (ToolRegistry.swift:738) —
        // no ": " delimiter. A failure whose token EMBEDS another date token
        // as a string prefix (an 18-char typo of a 17-char token) is
        // therefore matched by that token's row too: with dates processed
        // [long, short], the short token's row inherits the LONG token's
        // error. Both probe tokens are rejected by SnapshotEngine.delete's
        // strict token guard (SnapshotEngine.swift:94, rules at :42-55)
        // BEFORE any tmutil runs — zero destructive commands. The strongest
        // form (a VALID token's row written success=false while the tool
        // text correctly said "Deleted 1 of 2") needs a real successful
        // deletion and cannot be exercised in-process; this pins the same
        // prefix-match site that produces it.
        do {
            let backup = HistoryStore.load()
            defer { HistoryStore.save(backup) }
            let long = "2026-13-99-9999999"    // 18 chars — one-digit typo of the token below
            let short = "2026-13-99-999999"    // 17 chars, month 13 — rejected by the guard, never reaches tmutil
            let output = executeSync("delete_local_snapshots",
                                     args: ["dates": [long, short], "confirmed": true])
            let record = HistoryStore.load().last { $0.source == .hogs
                && $0.items.contains { $0.path == "tmutil deletelocalsnapshots \(short)" } }
            let shortRow = record?.items.first { $0.path == "tmutil deletelocalsnapshots \(short)" }
            let longRow = record?.items.first { $0.path == "tmutil deletelocalsnapshots \(long)" }
            expect("bug_snapshots-delete-audit-prefix-misattribution: fixture — the tool ran, the text reports both dates' failures, and both audit rows exist",
                   record != nil && shortRow != nil && longRow != nil
                   && output.contains("\(long): not a snapshot date token")
                   && output.contains("\(short): not a snapshot date token"),
                   "tool text: \(output.prefix(220)); rows present: short=\(shortRow != nil) long=\(longRow != nil)")
            expect("bug_snapshots-delete-audit-prefix-misattribution: each audit row's error must carry its OWN date token — the short row must not inherit the 18-char typo's error",
                   shortRow?.error?.hasPrefix(short + ": ") == true
                   && longRow?.error?.hasPrefix(long + ": ") == true,
                   "short row error: \(shortRow?.error ?? "nil"); long row error: \(longRow?.error ?? "nil")")
        }

        // bug_launchitems-setenabled-chain-exit-masks-segment-failures:
        // setEnabled joins plutil + launchctl + bootout into ONE shell
        // string with ";" (LaunchItemsEngine.swift:196-215), so the exit
        // status OptimizeEngine.shell gates on (OptimizeEngine.swift:70) is
        // only the LAST segment's — and for disable the last segment is
        // deliberately failure-proof: "launchctl bootout … || true"
        // (:211/:213) can never exit non-zero. A failing plutil (plist
        // gone/unwritable) and a failing launchctl disable are therefore
        // invisible: the engine falls through to the success message
        // (:227-231) and audits success=true (:236-247) while NOTHING was
        // written — the item stays enabled at next login while the app
        // claims disabled. (Probed this session with the exact chain through
        // /bin/zsh: it exits 0 with plutil, the middle segment and the real
        // bootout ALL failing.) Fixture: a fake plutil (exit 3) and a fake
        // launchctl (log, exit 0) first on PATH intercept every command the
        // chain runs — the real launchd/override DB is never touched — and
        // a throwaway plist in ~/Library/LaunchAgents gives scan() a real
        // userAgents match (user scope runs OptimizeEngine.shell, never the
        // admin AppleScript prompt).
        do {
            let fm = FileManager.default
            let agentsDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents")
            let createdDir = !fm.fileExists(atPath: agentsDir.path)
            try? fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-chainmask-\(UUID().uuidString)", isDirectory: true)
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            let log = root.appendingPathComponent("calls.log")
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let label = "com.moppet.smoke.chainmask-\(UUID().uuidString.prefix(8))"
            let plist = agentsDir.appendingPathComponent("\(label).plist")
            let plistXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>Label</key><string>\(label)</string></dict></plist>
            """
            fm.createFile(atPath: plist.path, contents: Data(plistXML.utf8))
            fm.createFile(atPath: bin.appendingPathComponent("plutil").path,
                          contents: Data("#!/bin/zsh\nprint -r -- \"plutil $*\" >> '\(log.path)'\nexit 3\n".utf8))
            fm.createFile(atPath: bin.appendingPathComponent("launchctl").path,
                          contents: Data("#!/bin/zsh\nprint -r -- \"launchctl $*\" >> '\(log.path)'\nexit 0\n".utf8))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("plutil").path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("launchctl").path)
            let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
            setenv("PATH", bin.path + ":" + originalPATH, 1)
            let backup = HistoryStore.load()
            defer {
                setenv("PATH", originalPATH, 1)
                HistoryStore.save(backup)
                try? fm.removeItem(at: plist)
                if createdDir { try? fm.removeItem(at: agentsDir) }
                try? fm.removeItem(at: root)
            }
            let outcome = awaitSync { await LaunchItemsEngine.setEnabled(label, enabled: false) }
            let calls = (try? String(contentsOf: log, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "fakes never ran"
            expect("bug_launchitems-setenabled-chain-exit-masks-segment-failures: fixture — setEnabled matched the item and ran its disable chain through the fake plutil",
                   calls.contains("plutil -replace Disabled -bool true"),
                   "fakes saw: \(calls.prefix(320))")
            let audited = HistoryStore.load().last { $0.source == .startup
                && $0.items.contains { $0.path == plist.path } }?.items.first { $0.path == plist.path }
            expect("bug_launchitems-setenabled-chain-exit-masks-segment-failures: setEnabled must NOT report success when plutil failed — the chain's exit-0 gate only sees the last (|| true) segment",
                   !outcome.success && audited?.success == false,
                   "outcome: success=\(outcome.success) \"\(outcome.message)\"; audit row \(audited.map { "success=\($0.success), error=\($0.error ?? "nil")" } ?? "missing")")
        }

        // bug_largefiles-find-fallback-mib-vs-mb-band-miss: the find fallback
        // (runs when mdfind yields nothing — e.g. Spotlight off) computes
        // minMB as a DECIMAL megabyte count (PurgeEngine.swift:196/:248,
        // minBytes/1_000_000) but passes it to find's M suffix, which BSD
        // find scales as 1024 kilobytes WITH the size rounded up — so the
        // fallback's real threshold is minMB·1_048_576 bytes and files in
        // [minBytes, minMB·2²⁰) are never even handed to parseAndStat's
        // >= minBytes filter (PurgeEngine.swift:286). Probed this session: a
        // 5,100,000-byte fixture with minBytes=5,000,000 (minMB=5) —
        // `-size +5000000c` returns it, `-size +5M` does not. Default tool
        // threshold 500MB → the 500.0–524.3MB decimal band (~4.9% of the
        // threshold) is unscannable whenever Spotlight is off. The fixture
        // below uses 5MB scale for speed; a fake mdfind (empty output)
        // forces the fallback at BOTH call sites (PurgeEngine.swift:211
        // and :250).
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("moppet-mibband-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            let fixture = root.appendingPathComponent("band.bin")
            if fm.createFile(atPath: fixture.path, contents: nil),
               let handle = try? FileHandle(forWritingTo: fixture) {
                try? handle.truncate(atOffset: 5_100_000)   // sparse — 5.1MB logical, ~0 bytes on disk
                try? handle.close()
                let bin = root.appendingPathComponent("bin", isDirectory: true)
                try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
                let fake = bin.appendingPathComponent("mdfind")
                fm.createFile(atPath: fake.path, contents: Data("#!/bin/zsh\nexit 0\n".utf8))
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
                let originalPATH = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                setenv("PATH", bin.path + ":" + originalPATH, 1)
                defer {
                    setenv("PATH", originalPATH, 1)
                    try? fm.removeItem(at: root)
                }
                let flat = awaitSync { await LargeFilesEngine.find(minBytes: 5_000_000, limit: 5, in: [root.path]) }
                expect("bug_largefiles-find-fallback-mib-vs-mb-band-miss: find(minBytes:in:) fallback must use byte thresholds — the 5.1MB fixture above 5,000,000 bytes must surface",
                       flat.contains { $0.url.path == fixture.path },
                       "found \(flat.count) file(s): \(flat.map { $0.url.lastPathComponent }.joined(separator: ", "))")
                let scoped = awaitSync { await LargeFilesEngine.find(minBytes: 5_000_000, limit: 5, scope: .custom, customRoots: [root.path]) }
                expect("bug_largefiles-find-fallback-mib-vs-mb-band-miss: scope-aware find fallback must use byte thresholds — the same 5.1MB fixture must surface",
                       scoped.contains { $0.url.path == fixture.path },
                       "found \(scoped.count) file(s): \(scoped.map { $0.url.lastPathComponent }.joined(separator: ", "))")
            } else {
                expect("bug_largefiles-find-fallback-mib-vs-mb-band-miss: find(minBytes:in:) fallback must use byte thresholds — the 5.1MB fixture above 5,000,000 bytes must surface",
                       false, "fixture setup failed")
            }
        }

        // bug_orphans-trash-all-failed-clears-list-false-cleared: OrphansView.
        // trashSelected resets cleaned/candidates/selected UNCONDITIONALLY
        // (OrphansView.swift:135-137) — a batch whose every outcome failed
        // (safety-guard denial or trashItem error; OrphanResidueEngine.trash
        // at :246-260) still empties the list and sets cleaned = true, so the
        // empty state renders "No orphans left" / "Everything previously
        // found has been cleared" (OrphansView.swift:36-47) while nothing was
        // cleared — the failed rows only come back via Rescan. The sibling
        // LargeFilesView keeps failed rows (LargeFilesView.swift:496). The
        // flow runs in the LIVE hierarchy: the view is hosted in an offscreen
        // window (PageRenderProbe's shape — no visible window) and its smoke
        // seam .task drives the REAL trashSelected against candidates the
        // safety guard refuses, reporting the post-batch state back through
        // OrphansView.smokeCapturedTrashState.
        do {
            let historyBackup = HistoryStore.load()
            defer { HistoryStore.save(historyBackup) }
            let candidates = cannedOrphanCandidates()
            // fixture self-check: the guard must refuse BOTH — otherwise the
            // drive would attempt real Trash moves and this case is void.
            expect("bug_orphans-trash-all-failed-clears-list-false-cleared: fixture — the safety guard refuses both canned candidates (no filesystem access)",
                   candidates.allSatisfy { !OrphanResidueEngine.deletable($0.url, bundleID: $0.bundleID) })
            let captured = MainActor.assumeIsolated {
                runOrphansTrashDrive(candidates)
            }
            if let captured {
                expect("bug_orphans-trash-all-failed-clears-list-false-cleared: an all-failed trash batch keeps every candidate in the list (failed rows stay retryable, like LargeFilesView.swift:496)",
                       captured.remainingCandidates == candidates.count,
                       "post-batch list holds \(captured.remainingCandidates) of \(candidates.count) candidates — trashSelected cleared the list although every outcome failed")
                expect("bug_orphans-trash-all-failed-clears-list-false-cleared: an all-failed trash batch does not mark the page cleaned",
                       captured.cleaned == false,
                       "cleaned=\(captured.cleaned) after \(candidates.count) failed outcomes")
                let dump = textDump(captured.texts)
                // EmptyStateCard's Texts live in the card's own body, so the
                // cleared-claim is checked on the captured card structs.
                let clearedTitle = L("No orphans left")
                let clearedHint = L("Everything previously found has been cleared. Rescan after uninstalling more apps.")
                expect("bug_orphans-trash-all-failed-clears-list-false-cleared: the false 'cleared' empty state is not rendered while the failed residue is still on disk",
                       !captured.cards.contains { $0.title == clearedTitle || $0.hint == clearedHint || $0.icon == "checkmark.seal" },
                       "captured empty-state cards: \(captured.cards.isEmpty ? "(none — rows are on screen)" : captured.cards.map { $0.title }.joined(separator: ", "))")
                expect("bug_orphans-trash-all-failed-clears-list-false-cleared: the failed candidate rows stay rendered",
                       dump.contains("com.deadapp.smokeorphan"),
                       "no failed row survives in the live body")
            } else {
                expect("bug_orphans-trash-all-failed-clears-list-false-cleared: an all-failed trash batch keeps every candidate in the list (failed rows stay retryable, like LargeFilesView.swift:496)",
                       false, "harness artifact: the smoke seam never landed — no capture within ~6s (probe broken, not the bug)")
            }
        }

        // bug_orphans-largefiles-failure-message-rendered-success-green: both
        // OrphansView.swift:28-32 and LargeFilesView.swift:72-77 render
        // lastMessage with a FIXED .foregroundStyle(Airi.success) (green,
        // AiriTheme.swift:54), but lastMessage's only assignment points
        // (OrphansView.swift:131-134, LargeFilesView.swift:493-495) also
        // produce failure strings ("Moved 0 items — N failed") — a failed
        // batch reports in the success colour. SystemHogsView fixed the
        // identical shape (SystemHogsView.swift:29-31, lastMessageIsError).
        // Same live-hierarchy drive as the case above; the seam captures the
        // Texts of the post-batch live body so the harness can read the
        // message's rendered colour.
        do {
            let historyBackup = HistoryStore.load()
            defer { HistoryStore.save(historyBackup) }

            // OrphansView: all-failed batch (guard-refused candidates).
            let candidates = cannedOrphanCandidates()
            let orphansCaptured = MainActor.assumeIsolated {
                runOrphansTrashDrive(candidates)
            }
            if let captured = orphansCaptured, let message = captured.message {
                if let color = textColor(of: captured.texts, containing: message) {
                    expect("bug_orphans-largefiles-failure-message-rendered-success-green: the orphans failure message (\"\(message)\") must not render in the success colour",
                           !sameRGBA(resolvedRGBA(color), resolvedRGBA(Airi.success)),
                           "the failure message renders in the success green (Airi.success) — a failed batch looks finished")
                } else {
                    expect("bug_orphans-largefiles-failure-message-rendered-success-green: the orphans failure message (\"\(message)\") must not render in the success colour",
                           false, "harness artifact: message Text not found in the live body (probe broken, not the bug)")
                }
            } else {
                expect("bug_orphans-largefiles-failure-message-rendered-success-green: the orphans failure message (\"\(orphansCaptured?.message ?? "nil")\") must not render in the success colour",
                       false, "harness artifact: the smoke seam never landed (probe broken, not the bug)")
            }

            // LargeFilesView: all-failed batch — the canned file passes the
            // .userConfirmed policy but does not exist, so the real trashItem
            // call throws and nothing is touched on disk.
            let goneFile = SafetyGuard.home
                .appendingPathComponent("Library/Caches/com.moppet.smokeorphan.\(UUID().uuidString).bin")
            expect("bug_orphans-largefiles-failure-message-rendered-success-green: fixture — the canned large file passes .userConfirmed and does not exist (real trashItem throws, no filesystem effect)",
                   SafetyGuard.checkDeletable(goneFile, policy: .userConfirmed).allowed
                       && !FileManager.default.fileExists(atPath: goneFile.path))
            let fileCaptured = MainActor.assumeIsolated {
                runLargeFilesTrashDrive([LargeFilesEngine.LargeFile(url: goneFile, bytes: 5_000_000)])
            }
            if let captured = fileCaptured, let message = captured.message {
                if let color = textColor(of: captured.texts, containing: message) {
                    expect("bug_orphans-largefiles-failure-message-rendered-success-green: the large-files failure message (\"\(message)\") must not render in the success colour",
                           !sameRGBA(resolvedRGBA(color), resolvedRGBA(Airi.success)),
                           "the failure message renders in the success green (Airi.success) — a failed batch looks finished")
                } else {
                    expect("bug_orphans-largefiles-failure-message-rendered-success-green: the large-files failure message (\"\(message)\") must not render in the success colour",
                           false, "harness artifact: message Text not found in the live body (probe broken, not the bug)")
                }
            } else {
                expect("bug_orphans-largefiles-failure-message-rendered-success-green: the large-files failure message (\"\(fileCaptured?.message ?? "nil")\") must not render in the success colour",
                       false, "harness artifact: the smoke seam never landed (probe broken, not the bug)")
            }
        }

        // bug_uninstallview-runbatch-failure-celebrates: runBatch's closing
        // lines (UninstallView.swift:389-392) fire UXFeedback.success() and
        // the celebrating pet broadcast UNCONDITIONALLY — even when every
        // bundle delete failed and outcome.trashed is empty, the pet still
        // announces "Uninstalled 0 apps 🗑". The single-app path in the same
        // file gates on result.appTrashed (UninstallView.swift:771-774) and
        // OrphansView gates on failed.isEmpty (OrphansView.swift:200). Same
        // live-hierarchy drive as the cases above; the fixture app's url
        // does NOT exist, so every bundle delete fails with ENOENT — no
        // admin fallback (deleteBundleWithAdminFallback elevates only
        // permission errors, UninstallEngine.swift:300), no filesystem
        // effect. The pet-bus backup/restore below keeps the broadcast
        // contained, mirroring the pet-state case's restore pattern.
        do {
            let bus = PetBus.shared
            let messageBackup = bus.message
            let messageIDBackup = bus.messageID
            let stateBackup = bus.state
            let hideIntervalBackup = bus.messageHideInterval
            defer {
                bus.message = messageBackup
                bus.messageID = messageIDBackup
                bus.state = stateBackup
                bus.messageHideInterval = hideIntervalBackup
            }
            let ghostURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-batch-celebrate-\(UUID().uuidString)/Ghost.app")
            // fixture self-check: the bundle must NOT exist — otherwise the
            // drive would permanently delete a real file.
            expect("bug_uninstallview-runbatch-failure-celebrates: fixture — the canned app's url does not exist (every bundle delete fails, no filesystem effect)",
                   !FileManager.default.fileExists(atPath: ghostURL.path))
            let ghost = UninstallEngine.AppEntry(
                id: ghostURL.path, name: "Ghost", url: ghostURL, bundleID: nil, bytes: 0)
            let captured = MainActor.assumeIsolated {
                runUninstallBatchDrive([ghost])
            }
            if let captured {
                expect("bug_uninstallview-runbatch-failure-celebrates: the drive really ran an all-failed batch (probe sanity)",
                       captured.trashedCount == 0 && captured.failedCount >= 1,
                       "trashed=\(captured.trashedCount) failed=\(captured.failedCount)")
                let celebration = String(format: L("Uninstalled %lld apps 🗑"), 0)
                expect("bug_uninstallview-runbatch-failure-celebrates: an all-failed batch must not celebrate — no success feedback, no celebrating pet broadcast",
                       captured.petState != .celebrating && captured.petMessage != celebration,
                       "pet state=\(captured.petState) message=\"\(captured.petMessage)\" after \(captured.failedCount) failed outcome(s) and 0 trashed")
            } else {
                expect("bug_uninstallview-runbatch-failure-celebrates: an all-failed batch must not celebrate — no success feedback, no celebrating pet broadcast",
                       false, "harness artifact: the smoke seam never landed — no capture within ~6s (probe broken, not the bug)")
            }
        }

        // bug_purgeview-purge-celebrates-zero-freed-on-total-failure: purge's
        // closing lines (OptimizeStatusPurgeViews.swift:1492-1493) fire
        // UXFeedback.success() and the celebrating pet broadcast
        // UNCONDITIONALLY — even when every selected artifact's delete fails
        // and ok stays empty, freed = ok.reduce(0) (:1471) is 0 and the pet
        // still announces "Purged 0 B 🧹" with the alignment haptic, while
        // the History record (:1481-1490) correctly logs success:false for
        // the same items. The sibling UninstallView batch path gates the
        // identical pair on !outcome.trashed.isEmpty (UninstallView.swift
        // :435-436 — the fixed bug_uninstallview-runbatch-failure-celebrates).
        // Same live-hierarchy drive; the fixture artifact's url does NOT
        // exist, so every purge fails (guard or ENOENT) — no filesystem
        // effect. Pet-bus and HistoryStore backup/restore keep it contained.
        do {
            let historyBackup = HistoryStore.load()
            defer { HistoryStore.save(historyBackup) }
            let bus = PetBus.shared
            let messageBackup = bus.message
            let messageIDBackup = bus.messageID
            let stateBackup = bus.state
            let hideIntervalBackup = bus.messageHideInterval
            defer {
                bus.message = messageBackup
                bus.messageID = messageIDBackup
                bus.state = stateBackup
                bus.messageHideInterval = hideIntervalBackup
            }
            // Neutral baseline: whatever the drive broadcasts is purge()'s own.
            bus.say("smoke purge baseline", state: .idle)
            UXFeedback.smokeSuccessTicks = 0
            let ghostURL = SafetyGuard.home
                .appendingPathComponent("Library/Caches/com.moppet.smokepurge.\(UUID().uuidString)")
            expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: fixture — the canned artifact's url does not exist (every purge fails, no filesystem effect)",
                   !FileManager.default.fileExists(atPath: ghostURL.path))
            let ghost = PurgeEngine.Artifact(url: ghostURL, kind: "node_modules", bytes: 4_096,
                                             projectPath: "/tmp/moppet-smoke-purgeproj")
            expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: fixture — the engine really fails the canned artifact (all-failed precondition)",
                   PurgeEngine.purge([ghost]).first?.1 != nil)
            let captured = MainActor.assumeIsolated {
                runPurgeDrive([ghost])
            }
            if let captured {
                expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: the drive really ran the purge to its closing lines (probe sanity)",
                       captured.resultText != nil,
                       "resultText=\(captured.resultText ?? "nil") — the flow never reached its feedback lines (probe broken, not the bug)")
                let celebration = String(format: L("Purged %@"), Int64(0).bytesFormatted) + " 🧹"
                expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: an all-failed purge must not celebrate — no success feedback, no celebrating pet broadcast",
                       captured.petState != .celebrating && captured.petMessage != celebration,
                       "pet state=\(captured.petState) message=\"\(captured.petMessage)\" after 1 failed artifact and 0 freed")
                expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: an all-failed purge must not fire the success haptic",
                       UXFeedback.smokeSuccessTicks == 0,
                       "UXFeedback.success() fired \(UXFeedback.smokeSuccessTicks)× after a purge that removed nothing")
            } else {
                expect("bug_purgeview-purge-celebrates-zero-freed-on-total-failure: an all-failed purge must not celebrate — no success feedback, no celebrating pet broadcast",
                       false, "harness artifact: the smoke seam never landed — no capture within ~6s (probe broken, not the bug)")
            }
        }

        // bug_largefiles-trash-success-haptic-on-all-failed: trashSelected's
        // closing line (LargeFilesView.swift:542) fires UXFeedback.success()
        // UNCONDITIONALLY — even when every selected file's trashItem threw
        // and removed is empty, the page just rendered the red
        // "Moved 0 files — N failed" message (:534-537) while the haptic
        // reports success. OrphansView gates the identical call on
        // failed.isEmpty (OrphansView.swift:200). Same live-hierarchy drive
        // as bug_orphans-largefiles-failure-message-rendered-success-green;
        // the canned file passes .userConfirmed and does not exist, so the
        // real trashItem throws — no filesystem effect.
        do {
            let historyBackup = HistoryStore.load()
            defer { HistoryStore.save(historyBackup) }
            UXFeedback.smokeSuccessTicks = 0
            let goneFile = SafetyGuard.home
                .appendingPathComponent("Library/Caches/com.moppet.smokeorphan.\(UUID().uuidString).bin")
            expect("bug_largefiles-trash-success-haptic-on-all-failed: fixture — the canned large file passes .userConfirmed and does not exist (real trashItem throws, no filesystem effect)",
                   SafetyGuard.checkDeletable(goneFile, policy: .userConfirmed).allowed
                       && !FileManager.default.fileExists(atPath: goneFile.path))
            let captured = MainActor.assumeIsolated {
                runLargeFilesTrashDrive([LargeFilesEngine.LargeFile(url: goneFile, bytes: 5_000_000)])
            }
            if let captured {
                expect("bug_largefiles-trash-success-haptic-on-all-failed: the drive really ran an all-failed batch (probe sanity)",
                       captured.message == String(format: L("Moved %1$lld files — %2$lld failed"), Int64(0), Int64(1)),
                       "message=\"\(captured.message ?? "nil")\" — expected the all-failed line")
                expect("bug_largefiles-trash-success-haptic-on-all-failed: an all-failed batch must not fire the success haptic",
                       UXFeedback.smokeSuccessTicks == 0,
                       "UXFeedback.success() fired \(UXFeedback.smokeSuccessTicks)× while the page rendered \"\(captured.message ?? "nil")\" as an error")
            } else {
                expect("bug_largefiles-trash-success-haptic-on-all-failed: an all-failed batch must not fire the success haptic",
                       false, "harness artifact: the smoke seam never landed — no capture within ~6s (probe broken, not the bug)")
            }
        }

        // bug_uninstall-select-stale-adminresulttext: select() clears every
        // per-selection result state EXCEPT adminResultText
        // (UninstallView.swift:716-724 resets resultText and
        // showAppManagementHint but not adminResultText) — after running
        // "Remove system leftovers…" on app A (adminResultText written :754),
        // selecting app B (which also carries an admin leftover, so the
        // system-leftovers card renders for B, :562-563) still shows A's
        // "✓ removed N system items" under B's card (:584-589) until another
        // removal runs. Live-hierarchy drive: the canned leftover sits in the
        // temp dir OUTSIDE the admin rm -rf prefixes, so the removal is
        // refused by the engine's isNormalizedPath gate — no shell, no dialog.
        do {
            let ghostAURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-smoke-admin-stale-A-\(UUID().uuidString).app")
            let ghostBURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-smoke-admin-stale-B-\(UUID().uuidString).app")
            let adminURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-smoke-admin-stale-\(UUID().uuidString)")
            expect("bug_uninstall-select-stale-adminresulttext: fixtures — the canned app bundles and admin leftover do not exist and the leftover path is OUTSIDE the admin rm -rf prefixes (no shell, no dialog)",
                   !FileManager.default.fileExists(atPath: ghostAURL.path)
                       && !FileManager.default.fileExists(atPath: ghostBURL.path)
                       && !FileManager.default.fileExists(atPath: adminURL.path)
                       && !SafetyGuard.isNormalizedPath(adminURL.path,
                                                        within: ["/Library/", "/private/var/db/receipts/"]))
            let ghostA = UninstallEngine.AppEntry(
                id: ghostAURL.path, name: "SmokeGhostA", url: ghostAURL, bundleID: nil, bytes: 0)
            let ghostB = UninstallEngine.AppEntry(
                id: ghostBURL.path, name: "SmokeGhostB", url: ghostBURL, bundleID: nil, bytes: 0)
            let adminLeftover = UninstallEngine.RelatedFile(
                url: adminURL, bytes: 0, kind: "launchd (admin)", deletable: false)
            let captured = MainActor.assumeIsolated {
                runUninstallAdminStaleDrive((ghostA, ghostB), leftovers: [adminLeftover])
            }
            if let captured {
                expect("bug_uninstall-select-stale-adminresulttext: A's removal really produced an admin result text (probe sanity)",
                       captured.staleAdminResultText != nil,
                       "adminResultText after A = \(captured.staleAdminResultText?.replacingOccurrences(of: "\n", with: " | ") ?? "nil")")
                expect("bug_uninstall-select-stale-adminresulttext: the second app really renders the system-leftovers card (probe sanity)",
                       captured.relatedCount == 1,
                       "related rows after selecting B = \(captured.relatedCount)")
                expect("bug_uninstall-select-stale-adminresulttext: control — select() resets its sibling per-selection state (resultText)",
                       captured.resultText == nil,
                       "resultText=\(captured.resultText ?? "nil") after selecting the second app — the reset mechanism itself is broken (probe, not the bug)")
                expect("bug_uninstall-select-stale-adminresulttext: selecting another app must clear the stale admin result text",
                       captured.adminResultText == nil,
                       "adminResultText=\(captured.adminResultText?.replacingOccurrences(of: "\n", with: " | ") ?? "nil") after selecting the second app — B's card still shows A's removal result")
            } else {
                expect("bug_uninstall-select-stale-adminresulttext: selecting another app must clear the stale admin result text",
                       false, "harness artifact: the smoke seam never landed — no capture within ~6s (probe broken, not the bug)")
            }
        }

        // bug_status-scenephase-pause-freezes-visible-window: StatusView's
        // scenePhase handler (OptimizeStatusPurgeViews.swift:299-303) sets
        // engine.paused = phase != .active. On macOS .inactive also covers
        // "app not frontmost but window fully visible", so switching to
        // another app freezes the whole Status dashboard in view
        // (StatusEngine.swift:188-191 stops the sampling loop, :210 blocks
        // sampleNow) — while the comment (:300-301) claims it throttles for
        // a user who CANNOT see the window; only .background matches that.
        // Drive: the real view is hosted offscreen with the scenePhase
        // environment driven through an ObservableObject box — an
        // environment change fires the view's real .onChange in a window-
        // hosted hierarchy without any visible window. The engine object is
        // shared into the hierarchy, so paused is observable.
        do {
            var pausedAfterBackground = false
            var pausedAfterActive = false
            var pausedAfterInactive = false
            MainActor.assumeIsolated {
                let box = PhaseBox()
                let view = StatusView(onClose: nil, provider: MockStatusProvider())
                let engine = view.smokeEngine
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(
                    rootView: ScenePhaseDriver(box: box) {
                        view.environment(\.scenePhase, box.phase)
                    })
                host.frame = NSRect(x: 0, y: 0, width: 760, height: 620)
                window.contentView = host
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                // control 1: the pause chain fires on the shared engine object
                box.phase = .background
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                pausedAfterBackground = engine.paused
                // control 2: coming back to the front unpauses
                box.phase = .active
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                pausedAfterActive = engine.paused
                // the bug: .inactive = window still fully visible, app not
                // frontmost — the dashboard must keep sampling
                box.phase = .inactive
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                pausedAfterInactive = engine.paused
            }
            expect("bug_status-scenephase-pause-freezes-visible-window: control — .background (window actually invisible) pauses the sampler",
                   pausedAfterBackground,
                   "the scenePhase handler never reached the engine the harness holds (probe broken, not the bug)")
            expect("bug_status-scenephase-pause-freezes-visible-window: control — returning to .active unpauses the sampler",
                   pausedAfterActive == false,
                   "the engine stayed paused after .active (probe broken, not the bug)")
            expect("bug_status-scenephase-pause-freezes-visible-window: .inactive (window still fully visible, app not frontmost) must NOT pause the sampler",
                   pausedAfterInactive == false,
                   "engine.paused=\(pausedAfterInactive) after .inactive — a visible-but-not-key window freezes the whole dashboard with no hint")
        }

        // bug_historystore-cross-process-last-writer-wins: history.json's
        // load→append→save is a whole-file read-modify-write guarded only by
        // an in-process NSLock (CleanExecutor.swift:173-203). The GUI app,
        // the --scheduled-clean LaunchAgent child (Scheduler.swift:212) and
        // every standalone --mcp process are SEPARATE OS processes appending
        // to the same file: two overlapping read-modify-writes make the last
        // writer's save erase the records the other process appended after
        // its load. Spawn a real second process (the bugProbe mechanism) and
        // let both sides append concurrently — no audit record may vanish.
        do {
            let backup = HistoryStore.load()
            defer { HistoryStore.save(backup) }
            // Seed one record so both processes start from a shared,
            // non-empty file (exactly one producer's worth of history).
            HistoryStore.save([CleanRecord(
                date: Date(), sectionTitles: ["bug-crossproc-seed"],
                requestedBytes: 1, freedBytes: 1, itemCount: 1, items: [
                    CleanRecordItem(path: "/tmp/bug-crossproc-seed", bytes: 1,
                                    mode: .permanent, success: true, error: nil)])])
            // Second writer = the LaunchAgent/--mcp process, as a real child.
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--smoke"]
            var env = ProcessInfo.processInfo.environment
            env["MOPPET_SMOKE_BUGPROBE"] = "historystore-cross-process-last-writer-wins"
            proc.environment = env
            let spawned = (try? proc.run()) != nil
            expect("bug_historystore-cross-process-last-writer-wins: control — probe child spawned",
                   spawned, "the second writer could not start; lost-record counts below would be meaningless")
            if spawned {
                // The GUI side appends while the child appends: spread the
                // parent's writes out so the child's tight burst overlaps
                // them (both processes run full read-modify-write cycles on
                // the same file). 1 seed + 60 child + 40 parent = 101, under
                // the 200-record trim in append().
                for i in 0..<40 {
                    HistoryStore.append(CleanRecord(
                        date: Date(), sectionTitles: ["bug-crossproc-parent-\(i)"],
                        requestedBytes: 1, freedBytes: 1, itemCount: 1, items: [
                            CleanRecordItem(path: "/tmp/bug-crossproc-parent-\(i)", bytes: 1,
                                            mode: .permanent, success: true, error: nil)]))
                    Thread.sleep(forTimeInterval: 0.02)
                }
                proc.waitUntilExit()
                expect("bug_historystore-cross-process-last-writer-wins: control — probe child finished its burst cleanly",
                       proc.terminationReason == .exit && proc.terminationStatus == 0,
                       "child exit reason \(proc.terminationReason.rawValue) status \(proc.terminationStatus) — a crashed child would lose its own records for an unrelated reason")
                let final = HistoryStore.load()
                let titles = Set(final.flatMap(\.sectionTitles))
                let lostChild = (0..<60).filter { !titles.contains("bug-crossproc-child-\($0)") }
                let lostParent = (0..<40).filter { !titles.contains("bug-crossproc-parent-\($0)") }
                let lostLabels = lostChild.map { "child#\($0)" } + lostParent.map { "parent#\($0)" }
                expect("bug_historystore-cross-process-last-writer-wins: records appended by two concurrent OS processes must all survive (no last-writer-wins wipe)",
                       lostChild.isEmpty && lostParent.isEmpty,
                       "\(lostLabels.count) of 100 appended audit records vanished from history.json: \(lostLabels.prefix(8).joined(separator: ", "))"
                       + (lostLabels.isEmpty ? "" : " — the second writer's whole-file save erased records the first writer appended after its load"))
            }
        }

        // bug_netprobe-samplestore-append-crossprocess-race: samples.jsonl's
        // append() opens a fresh FileHandle(forWritingTo:), seekToEnd(),
        // write(), close() per record (NetworkReference.swift:200-203) — no
        // O_APPEND and no flock — so the in-process NSLock (:190) cannot save
        // it: two OS processes appending concurrently (the user's
        // `Moppet --net-probe`, whose record defaults ON at
        // NetworkProbeCLI.swift:52, against the weekly LaunchAgent's
        // `--net-report` with record: true at NetworkCheckup.swift:167-169)
        // can both seek to the same stale EOF and write over each other's
        // lines; load()'s compactMap (:219-220) then silently drops the torn
        // lines. The sister HistoryStore got an flock'd companion lock for
        // exactly this race class (CleanExecutor.swift:200-244,
        // pinned above); NetworkSampleStore never did. Same shape as the
        // HistoryStore pin: two real OS processes burst appends at the same
        // file, and every appended sample must survive decodable.
        do {
            // Backup/restore the real store byte-for-byte (the file may not
            // exist yet — restore that absence too; the store's convention
            // is an owner-only 0600 file, kept on restore).
            let url = NetworkReference.NetworkSampleStore.fileURL
            let fm = FileManager.default
            let originalData = try? Data(contentsOf: url)
            defer {
                if let data = originalData {
                    try? data.write(to: url, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                } else {
                    try? fm.removeItem(at: url)
                }
            }
            // Seed one sample so every append below takes the handle path
            // (open → seekToEnd → write), the primary race under test, rather
            // than the first-write .atomic fallback.
            NetworkReference.NetworkSampleStore.append(.init(
                at: Date(), interface: "bug-netrace", ssid: nil, hour: 9,
                host: "bug-netrace-seed", dns: 1, tcp: 1, tls: 1, ttfb: 1))
            // Second writer = the weekly --net-report process, as a real child.
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--smoke"]
            var env = ProcessInfo.processInfo.environment
            env["MOPPET_SMOKE_BUGPROBE"] = "netprobe-samplestore-append-crossprocess-race"
            proc.environment = env
            let spawned = (try? proc.run()) != nil
            expect("bug_netprobe-samplestore-append-crossprocess-race: control — probe child spawned",
                   spawned, "the second writer could not start; survival counts below would be meaningless")
            if spawned {
                // The parent spreads 1500 appends over ~3.5s so its writes
                // still cover the child's process startup plus its tight
                // 3000-append burst; distinct hosts make every line a
                // different length, so a stale-offset write tears the JSON
                // instead of blending in.
                for i in 0..<1500 {
                    NetworkReference.NetworkSampleStore.append(.init(
                        at: Date(), interface: "bug-netrace", ssid: nil, hour: 9,
                        host: "bug-netrace-parent-\(i)", dns: Double(i),
                        tcp: Double(i), tls: Double(i), ttfb: Double(i)))
                    Thread.sleep(forTimeInterval: 0.002)
                }
                proc.waitUntilExit()
                expect("bug_netprobe-samplestore-append-crossprocess-race: control — probe child finished its burst cleanly",
                       proc.terminationReason == .exit && proc.terminationStatus == 0,
                       "child exit reason \(proc.terminationReason.rawValue) status \(proc.terminationStatus) — a crashed child would lose its own records for an unrelated reason")
                let stored = NetworkReference.NetworkSampleStore.load(limit: 10_000)
                let hosts = Set(stored.map(\.host))
                let lostParent = (0..<1500).filter { !hosts.contains("bug-netrace-parent-\($0)") }
                let lostChild = (0..<3000).filter { !hosts.contains("bug-netrace-child-\($0)") }
                let lost = lostParent.map { "parent#\($0)" } + lostChild.map { "child#\($0)" }
                expect("bug_netprobe-samplestore-append-crossprocess-race: samples appended by two concurrent OS processes must all survive (no lost or torn lines)",
                       lost.isEmpty,
                       "\(lost.count) of 4500 appended samples vanished or failed to decode from samples.jsonl: \(lost.prefix(8).joined(separator: ", "))"
                     + (lost.isEmpty ? "" : " — a stale seekToEnd offset wrote over lines the other process had already landed"))
            }
        }

        // bug_sizecache-mtime-captured-after-walk: SizeCache.store() records
        // the directory mtime at WRITE time (SizeCache.swift:119-129) — i.e.
        // AFTER the walk — while every caller (ScanEngine.cachedSize
        // :341-348, parallelSize :354-417) walks fully and stores afterwards.
        // A file created/deleted while the measurement is in flight bumps the
        // mtime DURING the walk, and the entry bakes in that post-walk mtime:
        // the staleness check in lookup (:110-115) compares equal and serves
        // a summary that missed the change, until the next change or the
        // 3-day TTL. The mtime baseline must be the one the measurement
        // started from, so a summary measured before the change never comes
        // back from lookup.
        do {
            let fm = FileManager.default
            let cacheBackup = fm.fileExists(atPath: SizeCache.fileURL.path)
                ? try? Data(contentsOf: SizeCache.fileURL) : nil
            SizeCache.shared.clear()
            defer {
                SizeCache.shared.clear()
                if let cacheBackup {
                    try? cacheBackup.write(to: SizeCache.fileURL, options: .atomic)
                }
                // Re-seat the restored bytes in the singleton's memory —
                // without this the next insert's throttled whole-store
                // persist writes fixture-only entries over the restore and
                // the backed-up warm entries are lost.
                SizeCache.shared.reloadFromDisk()
            }
            let dir = fm.temporaryDirectory
                .appendingPathComponent("moppet-mtime-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            fm.createFile(atPath: dir.appendingPathComponent("a.txt").path,
                          contents: Data(repeating: 1, count: 100))
            // The walk measures the pre-change tree: 100 bytes / 1 file.
            let measured = ScanEngine.SizeSummary(bytes: 100, files: 1)
            // Mid-walk change: b.txt lands while the measurement is in
            // flight (this is what bumps the parent dir's mtime), then a
            // forced mtime bump keeps the two timestamps distinct regardless
            // of filesystem timestamp granularity (same trick as the
            // whitelist parse-cache case above).
            fm.createFile(atPath: dir.appendingPathComponent("b.txt").path,
                          contents: Data(repeating: 2, count: 50))
            try? fm.setAttributes(
                [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: dir.path)
            // ScanEngine commits the summary it measured; store() must not
            // stamp it with the post-change mtime.
            SizeCache.shared.store(dir, summary: measured)
            let served = SizeCache.shared.lookup(dir)
            expect("bug_sizecache-mtime-captured-after-walk: a summary measured before a mid-walk directory change must not be served for the changed directory (lookup must miss so the caller re-measures)",
                   served == nil,
                   "lookup served bytes=\(served?.bytes ?? -1) files=\(served?.files ?? -1) for a directory that changed after the measurement began — store() recorded the post-walk mtime, so the staleness check compares equal and the stale summary is treated as valid")
        }

        // bug_netprobe-hosts-empty-value-yields-empty-target-set: the
        // `--hosts` fallback only fires when CLIArgs.string returns nil (flag
        // missing, or the value looks like another flag — CLIArgs.swift:9-14).
        // A PRESENT-but-empty value ("", ",", whitespace) returns a non-nil ""
        // whose split(separator: ",").filter { !$0.isEmpty } chain yields a
        // non-nil EMPTY array (NetworkProbeCLI.swift:37-40), so the
        // `?? [defaults]` branch never triggers: collect() runs zero per-host
        // iterations (:173), renders an empty target table with control == nil
        // (hosts.first, :216), and findings() appends the misleading "no
        // conclusive finding — every phase is within normal range" (:513) —
        // while a MISSING --hosts gets the three defaults. The MCP twin
        // network_diagnose falls back to the same defaults for an empty
        // filtered list (ToolRegistry.swift:882-884), so the two entrances
        // into the same collect() disagree. Probed through the real CLI (the
        // parse chain is inline in the Never-returning run(); there is no pure
        // seam): the --json report for `--hosts ""` must carry the three
        // default targets exactly like a missing flag. `--samples 1
        // --no-record` keeps the probe to one cold-DNS lookup and zero writes
        // to the sample store in either state, and --json makes the target
        // list machine-readable: rows exist with n=0 even when a host is
        // unreachable, so the assertion does not depend on the network
        // answering.
        do {
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--net-probe", "--hosts", "", "--samples", "1",
                              "--no-record", "--json"]
            let stdout = Pipe()
            proc.standardOutput = stdout
            proc.standardError = Pipe()
            let spawned = (try? proc.run()) != nil
            var text = ""
            if spawned {
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                text = String(data: data, encoding: .utf8) ?? ""
            }
            expect("bug_netprobe-hosts-empty-value-yields-empty-target-set: control — probe child ran and exited cleanly",
                   spawned && proc.terminationReason == .exit && proc.terminationStatus == 0,
                   spawned ? "reason \(proc.terminationReason.rawValue), status \(proc.terminationStatus)"
                           : "the probe child could not start — the targets assertion below would be meaningless")
            var json: [String: Any]?
            if let data = text.data(using: .utf8),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                json = object
            }
            let targets = (json?["targets"] as? [[String: Any]]) ?? []
            let targetHosts = targets.compactMap { $0["host"] as? String }
            expect("bug_netprobe-hosts-empty-value-yields-empty-target-set: --hosts \"\" must fall back to the three default hosts like a missing --hosts does",
                   targets.count == 3,
                   "\(targets.count) targets: \(targetHosts) — 0 targets means the empty value short-circuited the ?? [defaults] fallback (NetworkProbeCLI.swift:37-40); output head: \(text.prefix(200))")
        }

        // bug_netprobe-compare-ignores-json-flag: the `--compare` branch
        // prints the runComparison TEXT table and never consults --json —
        // wantJSON is read only in the non-compare branch
        // (NetworkProbeCLI.swift:50-54 vs :61). MoppetApp.swift:26 whitelists
        // "--json" in knownFlags, and the hardening contract is "unknown or
        // misspelled flags exit 2" (MoppetApp.swift:37-43) — a flag that is
        // accepted and then silently ignored contradicts that contract: a
        // script asking for --json under --compare gets an A/A or A/B text
        // table (verified live: "not enough samples (before 0, after 0)" and
        // exit 0). Probed through the real CLI with a loopback target and
        // --control-ip equal to it (a control equal to the target is dropped,
        // NetworkProbeCLI.swift:324), so the probe touches only the local
        // resolver and refused 127.0.0.1:443 connects — no WAN traffic. The
        // contract accepts every sanctioned fix shape: JSON on stdout, an
        // explicit usage error (exit 2), or output that names --json as
        // ignored/unsupported. Only the current shape — exit 0, non-JSON text
        // that never mentions --json — fails.
        do {
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--net-probe", "--compare", "--json", "--rounds", "2",
                              "--hosts", "127.0.0.1", "--control-ip", "127.0.0.1"]
            let stdout = Pipe()
            proc.standardOutput = stdout
            proc.standardError = Pipe()
            let spawned = (try? proc.run()) != nil
            var text = ""
            if spawned {
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                text = String(data: data, encoding: .utf8) ?? ""
            }
            expect("bug_netprobe-compare-ignores-json-flag: control — probe child ran to a normal exit (a crash would fail the contract below for an unrelated reason)",
                   spawned && proc.terminationReason == .exit,
                   spawned ? "status \(proc.terminationStatus)"
                           : "the probe child could not start — the contract assertion below would be meaningless")
            var jsonOK = false
            if let data = text.data(using: .utf8) {
                jsonOK = (try? JSONSerialization.jsonObject(with: data)) != nil
            }
            let usageError = spawned && proc.terminationReason == .exit
                && proc.terminationStatus == 2
            let namedTheFlag = text.contains("--json")
            expect("bug_netprobe-compare-ignores-json-flag: --compare --json must not silently ignore --json (JSON out, exit 2 usage error, or an explicit mention all satisfy the flag-hardening contract)",
                   jsonOK || usageError || namedTheFlag,
                   "status \(spawned ? proc.terminationStatus : -1), jsonOK=\(jsonOK), mentions--json=\(namedTheFlag) — output head: \(text.prefix(200))")
        }

        // MARK: Bug hunt round 26 — agent/sandbox regressions

        // bug_brainagent-compactnow-defer-clobbers-live-claim: compactNow's
        // defer (BrainAgent.swift:653-661) unconditionally bumps
        // loopGeneration and clears isRunning. Stop/cancel() during the
        // /compact model await clears the flag, so the user's next message
        // claims a generation and STARTS a runLoop; when the compact await
        // then finishes, its defer invalidates the live loop's generation
        // and clears the flag from behind it — the loop's own cleanup
        // refuses on the generation mismatch (:520/:523-525) and the NEXT
        // submit passes the !isRunning guard → two concurrent runLoops on
        // one agent (the streamingText/rollout interleaving the :462-464
        // comment describes). Driven on the real BrainAgent with a
        // gate-controlled model; trySubmit's start-validation (:513-514) has
        // already passed when the defer fires, which is exactly the window
        // the defer does not cover.
        do {
            let r = compactClobberScenario()
            expect("bug_brainagent-compactnow-defer-clobbers-live-claim: after compact returns, the live loop still owns isRunning",
                   r.flagOwned, r.detail)
            expect("bug_brainagent-compactnow-defer-clobbers-live-claim: a submit while the victim loop is live is refused (no second runLoop)",
                   r.refused && r.oneLoop, r.detail)
        }

        // bug_brainsandbox-run-eof-wait-unbounded-by-grandchild: run() waits
        // on the pipe readers' readDataToEndOfFile (BrainSandbox.swift:214-215),
        // whose EOF requires ALL writers to close. A backgrounded grandchild
        // (`cmd &`, nohup, daemon) inherits the write ends, so once the
        // direct child exits, run() blocks until the grandchild dies. The
        // timeout timer (:191-197) terminates only the direct child and is a
        // no-op by then; Stop's cancellation cannot reach the non-structured
        // reader Tasks either. The shell tool's whole turn hangs for the
        // grandchild's lifetime (indefinite for a daemon). A 4s sleeper
        // behind `&` must not stretch run() past ~1s.
        do {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-r26-eof-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: scratch) }
            let started = Date()
            let result = awaitSync {
                await BrainSandbox.run(command: "sleep 4 & echo bg-hi",
                                       cwd: scratch.path,
                                       mode: .dangerFullAccess,
                                       workspaceRoot: scratch.path,
                                       timeout: 2)
            }
            let elapsed = Date().timeIntervalSince(started)
            expect("bug_brainsandbox-run-eof-wait-unbounded-by-grandchild: run() returns while the backgrounded grandchild still holds the pipe (4s sleeper), not at its EOF",
                   result.stdout.contains("bg-hi") && elapsed < 3.0,
                   "elapsed \(String(format: "%.1f", elapsed))s, exit \(result.exitCode), stdout '\(result.stdout.prefix(80))' — run() blocked until the grandchild's EOF")
        }

        // bug_smoketest-sizecache-swapin-loses-real-cache (verdict — seeded
        // at the top of the run, before the first swap-in block): the canary
        // must still be in the real ~/.moppet/brain/size-cache.json now. It
        // is NOT with the current swap-in shape: each block's defer restores
        // the file bytes but the singleton's in-memory store stays empty (no
        // reload seam), so the next insert's throttled whole-store persist
        // writes fixture-only entries over the restored file, and each later
        // block then backs up the already-clobbered state — the user's warm
        // entries never come back.
        do {
            let canaryKey = ScanEngine.realFileSystemPath(sizeCacheCanaryDir.path)
            let onDisk = (try? Data(contentsOf: SizeCache.fileURL)) ?? Data()
            // persist()'s JSONEncoder escapes "/" as "\/" by default (it only
            // sets .sortedKeys), so the raw-slash form of the key never exists
            // in the file bytes — a plain range(of:) byte search can never
            // match. The contract is "the canary ENTRY survives in the store
            // on disk", so decode and check the decoded key set, which is
            // independent of the encoder's escaping.
            let decodedKeys = (try? JSONSerialization.jsonObject(with: onDisk)) as? [String: Any]
            expect("bug_smoketest-sizecache-swapin-loses-real-cache: the canary seeded before the first SizeCache swap-in block survives every later insert-and-persist in the real size-cache.json",
                   decodedKeys?[canaryKey] != nil,
                   "canary key '\(canaryKey)' absent from \(SizeCache.fileURL.path) (\(onDisk.count) bytes on disk, \(decodedKeys?.count ?? -1) decoded entries) — a swap-in defer restored the file bytes but the singleton's memory stayed empty, and a later block's insert persisted the fixture-only store over the restore")
            // Hygiene: hand the real cache file back exactly as this run
            // found it, and drop the canary fixture.
            SizeCache.shared.clear()
            if let sizeCacheUserBackup {
                try? sizeCacheUserBackup.write(to: SizeCache.fileURL, options: .atomic)
            }
            try? FileManager.default.removeItem(at: sizeCacheCanaryDir)
        }

        // Skills and MCP persistence are exercised entirely under a temporary
        // root; restoring an override must never rewrite the user's config.
        do {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-smoke-capabilities-\(UUID().uuidString.prefix(6))")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let skillsFile = tempDir.appendingPathComponent("skills.json")
            let httpFile = tempDir.appendingPathComponent("mcp-http.json")
            let stdioFile = tempDir.appendingPathComponent("mcp.json")
            let skillsOverride = SkillsStore.storeFileOverride
            let httpOverride = MCPCapabilityCenter.httpConfigFileOverride
            let stdioOverride = BrainMCPClient.configFileOverride
            SkillsStore.storeFileOverride = skillsFile
            MCPCapabilityCenter.httpConfigFileOverride = httpFile
            BrainMCPClient.configFileOverride = stdioFile
            defer {
                SkillsStore.storeFileOverride = skillsOverride
                MCPCapabilityCenter.httpConfigFileOverride = httpOverride
                BrainMCPClient.configFileOverride = stdioOverride
                try? FileManager.default.removeItem(at: tempDir)
            }
            MainActor.assumeIsolated {
                // 1) Skills：内置种子 4 条 + 启停持久化 + 范围门禁 + 快照来源。
                let skills = SkillsStore.shared
                skills.reload()
                expect("capabilities: skill store seeds the four built-in skills",
                       skills.skills.count == 4
                           && skills.skill("clear-writing") != nil
                           && skills.skill("project-review")?.isWorkspaceOnly == true,
                       "got \(skills.skills.count) skills after reload from \(skillsFile.path)")
                expect("capabilities: workspace-only skill is barred from normal chat",
                       skills.skill("project-review")?.allowed(inWorkspace: false) == false
                           && skills.skill("project-review")?.allowed(inWorkspace: true) == true
                           && skills.skill("release-notes")?.allowed(inWorkspace: false) == true,
                       "scope gate must mirror the prototype skillAllowed")
                let pendingBackup = skills.pendingSkillID
                defer { skills.pendingSkillID = pendingBackup }
                skills.pendingSkillID = ""
                skills.queuePendingSkill("clear-writing")
                let firstPending = skills.takePendingSkill()
                let secondPending = skills.takePendingSkill()
                expect("capabilities: Skill handoff is consumed exactly once",
                       firstPending == "clear-writing"
                           && secondPending == nil
                           && skills.pendingSkillID.isEmpty,
                       "first=\(firstPending ?? "nil"), second=\(secondPending ?? "nil")")

                final class ChatNavigationBox: @unchecked Sendable {
                    private let lock = NSLock()
                    private(set) var notified = false
                    func mark() {
                        lock.lock()
                        notified = true
                        lock.unlock()
                    }
                }
                let navigation = ChatNavigationBox()
                let observer = NotificationCenter.default.addObserver(
                    forName: .moppetNavigateChat, object: nil, queue: nil) { _ in
                        navigation.mark()
                    }
                let oldChatHandler = WindowRouter.shared.openChatHandler
                defer {
                    NotificationCenter.default.removeObserver(observer)
                    WindowRouter.shared.openChatHandler = oldChatHandler
                }
                WindowRouter.shared.openChatHandler = {}
                WindowRouter.shared.showChat()
                expect("capabilities: returning to assistant broadcasts chat navigation",
                       navigation.notified,
                       "showChat did not publish .moppetNavigateChat")

#if DEBUG
                for (name, passed) in runAssistantNavigationDrive() {
                    expect("capabilities: mounted \(name)", passed,
                           "hosted Back/Use navigation did not reach the expected page/selection")
                }
#endif

                let toggled = skills.setEnabled("release-notes", true)
                let persisted = (try? Data(contentsOf: skillsFile))
                    .flatMap { try? JSONDecoder().decode([AssistantSkill].self, from: $0) }
                expect("capabilities: toggling a skill persists to skills.json",
                       toggled?.enabled == true
                           && persisted?.first(where: { $0.id == "release-notes" })?.enabled == true,
                       "toggle returned \(toggled?.enabled ?? false), on-disk entry "
                           + "\(persisted?.first(where: { $0.id == "release-notes" })?.enabled ?? false)")
                let snapshot = CapabilitySnapshot(
                    modeIsWorkspace: true, skill: skills.skill("clear-writing"),
                    tools: [.init(id: "search_docs", name: "搜索演示文档", serverName: "演示文档")])
                expect("capabilities: snapshot provenance names skill and tool",
                       snapshot.provenance.contains("Skill：清晰表达")
                           && snapshot.provenance.contains("MCP：演示文档/search_docs"),
                       "provenance = \(snapshot.provenance)")
                // 2) MCP 配置中心：保存 stdio/http 落到对应文件、移除即删。
                let mcp = MCPCapabilityCenter.shared
                mcp.reload()
                let stdioKey = mcp.save(id: nil, name: "demo-stdio", transport: .stdio,
                                        command: "/bin/echo", args: ["hi"], endpoint: "")
                let httpKey = mcp.save(id: nil, name: "demo-http", transport: .http,
                                       command: "", args: [], endpoint: "https://docs.example.test/mcp")
                let stdioWritten = (try? Data(contentsOf: stdioFile))
                    .flatMap { try? JSONDecoder().decode([String: BrainMCPClient.ServerConfig].self, from: $0) }
                let httpWritten = (try? Data(contentsOf: httpFile))
                    .flatMap { try? JSONDecoder().decode([String: MCPCapabilityCenter.HTTPEndpoint].self, from: $0) }
                expect("capabilities: stdio save lands in mcp.json, http in mcp-http.json",
                       stdioWritten?["demo-stdio"]?.command == "/bin/echo"
                           && httpWritten?["demo-http"]?.url == "https://docs.example.test/mcp",
                       "stdio file: \(stdioWritten?.keys.joined(separator: ",").count ?? -1) keys, "
                           + "http file: \(httpWritten?.keys.count ?? -1) keys")
                expect("capabilities: save returns the selection key and preserves state",
                       stdioKey == "demo-stdio"
                           && mcp.servers.contains { $0.id == "demo-http" && $0.state == .disconnected },
                       "key=\(stdioKey), entries=\(mcp.servers.map(\.id).joined(separator: ","))")
                // HTTP 不再是「仅展示」：传输已接入，工具 schema 摘要与 stdio 同口径。
                let httpProbe = MCPCapabilityCenter.debugHTTPTransportProbe()
                expect("capabilities: HTTP MCP transport is wired and shares the tool schema summary",
                       httpProbe.transport && httpProbe.schema == "{ database }",
                       "transport=\(httpProbe.transport), schema=\(httpProbe.schema)")
                mcp.remove(id: httpKey)
                let httpAfterRemove = (try? Data(contentsOf: httpFile))
                    .flatMap { try? JSONDecoder().decode([String: MCPCapabilityCenter.HTTPEndpoint].self, from: $0) }
                expect("capabilities: removing a server deletes it from config",
                       httpAfterRemove?["demo-http"] == nil
                           && !mcp.servers.contains { $0.id == "demo-http" },
                       "http keys after remove: \(httpAfterRemove?.keys.joined(separator: ",") ?? "")")
            }
        } catch {
            expect("capabilities: capability smoke block runs on the main actor", false, "\(error)")
        }

        let skillPolicyFailures = awaitMainActorSmoke { await AssistantSkillPolicySmoke.run() }
        expect("skills: project policy, migration and real Work developer injection",
               skillPolicyFailures.isEmpty, skillPolicyFailures.joined(separator: " | "))

        // Production Work starts empty. The dedicated suite builds explicit
        // projects, sessions and scripted runs under its own temporary root.
        let workSmokeFailures = awaitMainActorSmoke { await AssistantWorkSmoke.run() }
        expect("workspace: isolated persistence and runtime smoke",
               workSmokeFailures.isEmpty, workSmokeFailures.joined(separator: " | "))

        // if/else rather than a ternary: the ternary form made the compiler
        // claim the failure branch was unreachable (it cannot see `failures`
        // mutate through the nested `expect` closure), and a permanent warning
        // hides real ones.
        if failures == 0 {
            print("SMOKE PASS")
            exit(0)
        } else {
            print("SMOKE FAIL (\(failures) failures)")
            exit(1)
        }
    }

    // MARK: - View smoke-seam helpers (offscreen-window drives)

    /// Concrete sRGB components of a (possibly dynamic) SwiftUI Color under
    /// a pinned appearance. Dynamic provider colours (the Airi tokens) don't
    /// compare reliably with `==`, so colour assertions resolve both sides.
    private static func resolvedRGBA(_ color: Color) -> [CGFloat]? {
        let nsColor = NSColor(color)
        var components: [CGFloat]?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            components = nsColor.usingColorSpace(.sRGB)?.cgColor.components
        }
        return components
    }

    private static func sameRGBA(_ a: [CGFloat]?, _ b: [CGFloat]?) -> Bool {
        guard let a, let b, a.count >= 3, b.count >= 3 else { return false }
        for i in 0..<3 where abs(a[i] - b[i]) > 0.002 { return false }
        return true
    }

    /// One-line dump of every Text captured from a live body.
    private static func textDump(_ texts: [Text]) -> String {
        texts.map { String(describing: $0) }.joined(separator: "\n")
    }

    /// The colour a Text would render with — the LAST Color in its modifier
    /// stack (what `.foregroundStyle` put there).
    private static func textColor(of texts: [Text], containing needle: String) -> Color? {
        for text in texts where String(describing: text).contains(needle) {
            var colors: [Color] = []
            func collect(_ value: Any) {
                if let color = value as? Color { colors.append(color) }
                for child in Mirror(reflecting: value).children { collect(child.value) }
            }
            for child in Mirror(reflecting: text).children {
                // Text stores its modifier stack in an Array<Modifier> child.
                if String(describing: type(of: child.value)).hasPrefix("Array<") {
                    for element in Mirror(reflecting: child.value).children {
                        collect(element.value)
                    }
                }
            }
            if let last = colors.last { return last }
        }
        return nil
    }

    /// Drive the closures registered by real mounted Back/Use buttons. Ordinary
    /// previews remain inert; this opt-in host never starts chat services.
#if DEBUG
    @MainActor
    private static func runAssistantNavigationDrive() -> [(String, Bool)] {
        let overrides = (
            rollout: BrainRollout.rootOverride,
            growth: GrowthPaths.rootOverride,
            harness: HarnessStore.rootOverride,
            growthEnabled: GrowthSettings.enabledOverride,
            growthEvolve: GrowthSettings.evolveOverride,
            work: AssistantWorkspaceStore.rootOverride,
            chatPresentation: AssistantChatPresentationStore.fileURLOverride,
            mcp: BrainMCPClient.configFileOverride,
            skills: SkillsStore.storeFileOverride,
            mcpHTTP: MCPCapabilityCenter.httpConfigFileOverride)
        let root = AssistantPreviewFixtures.prepareIsolatedStores()
        defer {
            // The host and Work store are torn down before restoring any paths.
            // Restore values directly: reloading singletons could rewrite files.
            BrainRollout.rootOverride = overrides.rollout
            GrowthPaths.rootOverride = overrides.growth
            HarnessStore.rootOverride = overrides.harness
            GrowthSettings.enabledOverride = overrides.growthEnabled
            GrowthSettings.evolveOverride = overrides.growthEvolve
            AssistantWorkspaceStore.rootOverride = overrides.work
            AssistantChatPresentationStore.fileURLOverride = overrides.chatPresentation
            BrainMCPClient.configFileOverride = overrides.mcp
            SkillsStore.storeFileOverride = overrides.skills
            MCPCapabilityCenter.httpConfigFileOverride = overrides.mcpHTTP
            try? FileManager.default.removeItem(at: root)
        }
        let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root)
        defer { workspace.closeWork() }
        let skills = SkillsStore.shared
        let pending = skills.pendingSkillID
        let flags = (AssistantView.debugForceCapabilities, AssistantView.debugForceWorkspace,
                     AssistantView.debugSeedWorkspaceTasks, AssistantView.debugOpenDirectoryManager,
                     AssistantView.debugInspectorTabOverride, CapabilitiesView.debugForceMCPTab,
                     CapabilitiesView.debugSeedServers)
        let handler = WindowRouter.shared.openChatHandler
        let probe = AssistantNavigationProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            probe.actions.removeAll()
            probe.openCapabilities = nil
            window.close()
            skills.pendingSkillID = pending
            AssistantView.debugForceCapabilities = flags.0
            AssistantView.debugForceWorkspace = flags.1
            AssistantView.debugSeedWorkspaceTasks = flags.2
            AssistantView.debugOpenDirectoryManager = flags.3
            AssistantView.debugInspectorTabOverride = flags.4
            CapabilitiesView.debugForceMCPTab = flags.5
            CapabilitiesView.debugSeedServers = flags.6
            WindowRouter.shared.openChatHandler = handler
        }
        AssistantView.debugForceCapabilities = false
        AssistantView.debugForceWorkspace = false
        AssistantView.debugSeedWorkspaceTasks = false
        AssistantView.debugOpenDirectoryManager = false
        AssistantView.debugInspectorTabOverride = nil
        CapabilitiesView.debugForceMCPTab = false
        CapabilitiesView.debugSeedServers = false
        skills.pendingSkillID = ""
        WindowRouter.shared.openChatHandler = {}

        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        func mount() {
            let host = NSHostingView(rootView: AssistantView(
                preview: AssistantPreviewSnapshot(items: []), navigationProbe: probe,
                isolatedWorkspaceStore: workspace))
            host.frame = NSRect(x: 0, y: 0, width: 1100, height: 800)
            window.contentView = host
            settle()
        }
        func open() -> Bool {
            probe.openCapabilities?()
            settle()
            return probe.page == "capabilities" && probe.actions["capabilities.back"] != nil
        }
        var results: [(String, Bool)] = []
        mount()
        let openedSkills = open()
        let skillsBack = probe.press("capabilities.back")
        settle()
        results.append(("Skills Back returns to chat", openedSkills && skillsBack && probe.page == "chat"))

        let openedMCP = open()
        let mcpTab = probe.press("capabilities.tab.mcp")
        settle()
        let onMCP = probe.tab == "mcp"
        let mcpBack = probe.press("capabilities.back")
        settle()
        results.append(("MCP Back returns to chat", openedMCP && mcpTab && onMCP && mcpBack && probe.page == "chat"))

        let openedUse = open()
        let used = probe.press("capabilities.use")
        settle()
        results.append(("Use selects the skill and clears handoff", openedUse && used
                        && probe.page == "chat" && probe.selectedSkillID == "clear-writing"
                        && skills.pendingSkillID.isEmpty))

        let openedExternal = open()
        WindowRouter.shared.showChat()
        settle()
        results.append(("external showChat leaves capabilities", openedExternal && probe.page == "chat"))
        results.append(("page navigation preserves the mounted lifecycle", probe.disappearances == 0))

        window.contentView = nil
        settle()
        probe.actions.removeAll()
        probe.openCapabilities = nil
        probe.page = ""
        probe.selectedSkillID = ""
        skills.queuePendingSkill("daily-plan")
        mount()
        results.append(("new host consumes pending skill on appearance", probe.page == "chat"
                        && probe.selectedSkillID == "daily-plan" && skills.pendingSkillID.isEmpty))
        return results
    }
#endif

    /// Orphan candidates for the trash drives: both sit in .pet-protected
    /// home categories, so the safety guard refuses them with NO filesystem
    /// access at all — the drive exercises the real all-failure path without
    /// ever attempting a Trash move.
    private static func cannedOrphanCandidates() -> [OrphanResidueEngine.Candidate] {
        let home = SafetyGuard.home
        return [
            OrphanResidueEngine.Candidate(
                id: "com.deadapp.smokeorphan#keychains#1",
                url: home.appendingPathComponent("Library/Keychains/com.deadapp.smokeorphan"),
                bundleID: "com.deadapp.smokeorphan", kind: "caches",
                bytes: 4096, lastModified: nil),
            OrphanResidueEngine.Candidate(
                id: "com.deadapp.smokeorphan#mail#2",
                url: home.appendingPathComponent("Library/Mail/com.deadapp.smokeorphan"),
                bundleID: "com.deadapp.smokeorphan", kind: "logs",
                bytes: 2048, lastModified: nil),
        ]
    }

    /// Hosts a view in an offscreen window (never shown; dies with the smoke
    /// process — PageRenderProbe's shape) and pumps the runloop until the
    /// view's smoke seam reports back. SwiftUI state can't be driven or read
    /// from outside the hierarchy, so the seam `.task` runs the flow INSIDE
    /// the live hierarchy and hands the post-state to a static capture.
    @MainActor
    private static func runOrphansTrashDrive(_ candidates: [OrphanResidueEngine.Candidate])
        -> OrphansView.SmokeTrashCapture? {
        OrphansView.smokeCapturedTrashState = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: OrphansView(onClose: nil, smokeDriveTrash: candidates))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
        window.contentView = host
        for _ in 0..<60 where OrphansView.smokeCapturedTrashState == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return OrphansView.smokeCapturedTrashState
    }

    /// Same drive for LargeFilesView (see runOrphansTrashDrive).
    @MainActor
    private static func runLargeFilesTrashDrive(_ files: [LargeFilesEngine.LargeFile])
        -> LargeFilesView.SmokeTrashCapture? {
        LargeFilesView.smokeCapturedTrashState = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: LargeFilesView(onClose: nil, smokeDriveTrash: files))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
        window.contentView = host
        for _ in 0..<60 where LargeFilesView.smokeCapturedTrashState == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return LargeFilesView.smokeCapturedTrashState
    }

    /// Same drive for UninstallView (see runOrphansTrashDrive): the seam
    /// `.task` seeds the canned selection and runs the real runBatch().
    @MainActor
    private static func runUninstallBatchDrive(_ apps: [UninstallEngine.AppEntry])
        -> UninstallView.SmokeBatchCapture? {
        UninstallView.smokeCapturedBatchState = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: UninstallView(onClose: nil, smokeDriveBatch: apps))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
        window.contentView = host
        for _ in 0..<60 where UninstallView.smokeCapturedBatchState == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return UninstallView.smokeCapturedBatchState
    }

    /// Same drive for PurgeView (see runOrphansTrashDrive): the seam `.task`
    /// seeds the canned artifacts and runs the real purge().
    @MainActor
    private static func runPurgeDrive(_ artifacts: [PurgeEngine.Artifact])
        -> PurgeView.SmokePurgeCapture? {
        PurgeView.smokeCapturedPurgeState = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PurgeView(onClose: nil, smokeDrivePurge: artifacts))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
        window.contentView = host
        for _ in 0..<60 where PurgeView.smokeCapturedPurgeState == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return PurgeView.smokeCapturedPurgeState
    }

    /// Same drive for UninstallView's per-selection flow (see
    /// runUninstallBatchDrive): the seam `.task` selects app A, runs the real
    /// removeSystemLeftovers on the canned admin leftovers, then selects app
    /// B and reports the per-selection result texts.
    @MainActor
    private static func runUninstallAdminStaleDrive(
        _ apps: (UninstallEngine.AppEntry, UninstallEngine.AppEntry),
        leftovers: [UninstallEngine.RelatedFile]
    ) -> UninstallView.SmokeAdminStaleCapture? {
        UninstallView.smokeCapturedAdminStaleState = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: UninstallView(
            onClose: nil,
            smokeDriveAdminStale: UninstallView.SmokeAdminStaleDrive(
                first: apps.0, second: apps.1, adminLeftovers: leftovers)))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
        window.contentView = host
        for _ in 0..<60 where UninstallView.smokeCapturedAdminStaleState == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return UninstallView.smokeCapturedAdminStaleState
    }

    /// Drives a hosted view's scenePhase environment: flipping `phase`
    /// re-renders the host, and the wrapped view's real
    /// `.onChange(of: scenePhase)` fires (works headless in an offscreen
    /// window — no visible GUI).
    private final class PhaseBox: ObservableObject {
        @Published var phase: ScenePhase = .active
    }

    private struct ScenePhaseDriver<Content: View>: View {
        @ObservedObject var box: PhaseBox
        @ViewBuilder var content: () -> Content
        var body: some View {
            content().environment(\.scenePhase, box.phase)
        }
    }

    /// Runs a tool synchronously (registry is async) and returns its result
    /// or error text.
    private static func executeSync(_ name: String, args: [String: Any]) -> String {
        let semaphore = DispatchSemaphore(value: 0)
        var output = ""
        Task {
            do {
                output = try await ToolRegistry.execute(name: name, args: args, approval: .confirmedFlag)
            } catch {
                output = "ERROR: \(error.localizedDescription)"
            }
            semaphore.signal()
        }
        semaphore.wait()
        return output
    }

    /// Keep the main actor schedulable while a hosted Work suite is running.
    private static func awaitMainActorSmoke<T>(_ work: @escaping @MainActor () async -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        var result: T?
        Task { @MainActor in
            result = await work()
            done.signal()
        }
        if Thread.isMainThread {
            while done.wait(timeout: .now()) == .timedOut {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        } else {
            done.wait()
        }
        return result!
    }

    /// Runs an async operation from the synchronous smoke body.
    private static func awaitSync<T>(_ work: @escaping () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var result: T?
        Task {
            result = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return result!
    }

    /// Serializes tools/list the way the MCP server would.
    private static func mcpToolsListCount() -> Int? {
        let payload: [String: Any] = ["tools": ToolRegistry.tools.map {
            ["name": $0.name, "description": $0.description, "inputSchema": $0.jsonSchema] as [String: Any]
        }]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tools = decoded["tools"] as? [[String: Any]] else { return nil }
        return tools.count
    }

    // MARK: - Bug hunt round 26 helpers

    /// Thread-safe single-slot result box.
    private final class R26Box<T> {
        private let lock = NSLock()
        private var stored: T?
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stored != nil }
        var value: T? { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ v: T) { lock.lock(); stored = v; lock.unlock() }
    }

    /// A BrainModel whose turns are HELD OPEN on a semaphore until the
    /// scenario releases them — the controllable "model await" the compactNow
    /// race needs (ScriptedModel plays back immediately and cannot hold a
    /// turn mid-flight). Each call is a slot: index 0.. holdFromCall-1
    /// completes at once, the rest wait for releaseGate/releaseAll.
    private final class R26GatedModel: BrainModel, @unchecked Sendable {
        private final class CallSlot: @unchecked Sendable {
            let gate: DispatchSemaphore?   // nil = completes immediately
            var active = true
            init(gate: DispatchSemaphore?) { self.gate = gate }
        }
        private let lock = NSLock()
        private var calls: [CallSlot] = []
        private let holdFromCall: Int   // 1-based: every call at/after this index is held

        init(holdFromCall: Int) { self.holdFromCall = holdFromCall }

        func streamTurn(system: String, developer: String,
                        history: [BrainResponseItem],
                        specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
            let slot = lock.withLock { () -> CallSlot in
                let slot = CallSlot(gate: calls.count + 1 >= holdFromCall
                                    ? DispatchSemaphore(value: 0) : nil)
                calls.append(slot)
                return slot
            }
            return AsyncThrowingStream { continuation in
                // The gate wait must NOT sit on a cooperative-pool thread —
                // several held turns would exhaust the async pool. Dispatch.
                DispatchQueue.global().async {
                    slot.gate?.wait()
                    continuation.yield(.textDelta("ok"))
                    continuation.yield(.completed(
                        finalMessage: "ok",
                        usage: BrainUsage(inputTokens: 1, outputTokens: 1)))
                    continuation.finish()
                    self.lock.withLock { slot.active = false }
                }
            }
        }

        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls.count }
        var activeCount: Int { lock.lock(); defer { lock.unlock() }; return calls.filter(\.active).count }
        func callActive(_ index: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return calls.indices.contains(index - 1) && calls[index - 1].active
        }
        func releaseGate(_ index: Int) {
            lock.lock()
            let gate = calls.indices.contains(index - 1) ? calls[index - 1].gate : nil
            lock.unlock()
            gate?.signal()
        }
        func releaseAll() {
            lock.lock()
            let gates = calls.compactMap(\.gate)
            lock.unlock()
            gates.forEach { $0.signal() }
        }
    }

    /// Bounded polling on the CALLING thread (the smoke runner's thread,
    /// never a cooperative-pool thread), so these waits cannot starve Swift
    /// Concurrency.
    private static func waitUntil(_ seconds: TimeInterval, _ cond: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return cond()
    }

    /// bug_brainagent-compactnow-defer-clobbers-live-claim — drives the REAL
    /// BrainAgent state machine (trySubmit claim BrainAgent.swift:465-470,
    /// start validation :513-534, cancel :553-574, compactNow :642-661)
    /// along the reported timeline, with the model await replaced by a gate:
    ///   1. a seed turn completes (compactNow needs a non-empty transcript);
    ///   2. compactNow claims isRunning and blocks on the model gate;
    ///   3. cancel() clears the flag (Stop / session switch during /compact —
    ///      ChatSessionStore/QuickChat/ChatView all call brain.cancel() when
    ///      isRunning, and compact is holding it);
    ///   4. the user's next message claims generation G and STARTS a loop;
    ///   5. the compact gate is released → compactNow's defer runs.
    /// The defer must not disturb the live loop it never owned: isRunning
    /// must stay true, a further submit must be refused, and no second model
    /// call may run while the victim turn is still mid-flight.
    private static func compactClobberScenario() -> (flagOwned: Bool, refused: Bool, oneLoop: Bool, detail: String) {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory
            .appendingPathComponent("moppet-r26-compact-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        // Shared state this drive touches — save/restore around the run.
        let savedRolloutRoot = BrainRollout.rootOverride
        let savedGrowth = GrowthSettings.enabledOverride
        BrainRollout.rootOverride = scratch
        GrowthSettings.enabledOverride = false

        let model = R26GatedModel(holdFromCall: 2)   // 1 = seed, 2 = compact, 3 = victim, (4 = the submit that must be refused)
        let agent = BrainAgent(model: model)
        agent.mcpEnabled = false        // headless: never connect ~/.moppet MCP servers
        agent.announcesToPet = false    // no pet-bubble side effects
        agent.approvalPolicy = .never
        agent.cwd = scratch.path

        let seedDone = R26Box<Bool>()
        let compactDone = R26Box<String>()
        let victimDone = R26Box<Bool>()
        let nextDone = R26Box<Bool>()

        let seed = Task { await agent.submit("seed"); seedDone.set(true) }
        _ = seed
        let seeded = waitUntil(20) { model.callCount >= 1 && !model.callActive(1) && !agent.isRunning }
        let compact = Task { compactDone.set(await agent.compactNow()) }
        _ = compact
        let claimed = waitUntil(20) { agent.isRunning && model.callCount >= 2 && model.callActive(2) }
        agent.cancel()                  // Stop pressed during the /compact await
        let victim = Task { victimDone.set(await agent.trySubmit("victim")) }
        _ = victim
        let victimLive = waitUntil(20) { model.callCount >= 3 && model.callActive(3) && agent.isRunning }
        model.releaseGate(2)            // the compact summary finishes
        let compactReturned = waitUntil(20) { compactDone.isSet }
        let flagOwned = agent.isRunning           // the LIVE victim loop must own the flag
        let victimStillActive = model.callActive(3)

        let next = Task { nextDone.set(await agent.trySubmit("next")) }
        _ = next
        let decided = waitUntil(20) { model.callCount >= 4 || nextDone.isSet }
        let refused = nextDone.isSet && nextDone.value == false
        let concurrentActive = model.activeCount   // at decision time, BEFORE cleanup
        let call4Active = model.callActive(4)
        let oneLoop = !call4Active && victimStillActive && concurrentActive == 1

        // Cleanup: release every gate and let all loops unwind.
        model.releaseAll()
        let unwound = waitUntil(30) { seedDone.isSet && victimDone.isSet && nextDone.isSet }
        BrainRollout.rootOverride = savedRolloutRoot
        GrowthSettings.enabledOverride = savedGrowth
        try? fm.removeItem(at: scratch)

        let setupOK = seeded && claimed && victimLive && compactReturned && decided && unwound
        var detail = "setup(seed=\(seeded), compactClaimed=\(claimed), victimLive=\(victimLive), "
        detail += "compactReturned=\(compactReturned), decided=\(decided), unwound=\(unwound)) ok=\(setupOK)"
        detail += "; after the defer: isRunning=\(flagOwned) (victim call still active=\(victimStillActive))"
        detail += "; next submit refused=\(refused)"
        detail += "; active model calls at decision=\(concurrentActive) (the refused-submit loop call4=\(call4Active))"
        return (flagOwned: flagOwned && victimStillActive, refused: refused, oneLoop: oneLoop, detail: detail)
    }

    // MARK: - Bug probes (trap-isolating children)

    /// Re-invokes this binary in `--smoke` mode with MOPPET_SMOKE_BUGPROBE
    /// set to `id` and reports whether the child exited cleanly (via exit(),
    /// status 0). A runtime trap in the probed call kills the child with a
    /// signal instead → false, and the child's "Fatal error: …" line leaks
    /// into this run's output as the evidence. Environment-variable based so
    /// no new flag needs flag-hardening.
    private static func bugProbeSurvived(_ id: String) -> Bool {
        let proc = Process()
        proc.executableURL = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0])
        proc.arguments = ["--smoke"]
        var env = ProcessInfo.processInfo.environment
        env["MOPPET_SMOKE_BUGPROBE"] = id
        proc.environment = env
        guard (try? proc.run()) != nil else { return false }
        proc.waitUntilExit()
        return proc.terminationReason == .exit && proc.terminationStatus == 0
    }

    /// Probe-child body: runs ONE known-crashing call (or the full set of
    /// sites for a multi-site bug) and exits 0 only if every call survived —
    /// i.e. the malformed input was rejected/clamped instead of trapping.
    private static func runBugProbe(_ id: String) -> Never {
        switch id {

        // bug_applypatch-end-before-begin-range-crash — both entry points
        // that parse model patches must survive an End-before-Begin patch:
        // deletionTargets (the approval-gate pre-pass, the first code the
        // tool call reaches) and parse itself.
        case "applypatch-end-before-begin-range-crash":
            _ = ApplyPatch.deletionTargets(in: "*** End Patch\n*** Begin Patch")
            _ = try? ApplyPatch.parse("*** End Patch\n*** Begin Patch")
            exit(0)

        // bug_braintools-int-double-trap-model-args — every one of the five
        // model-controlled number conversions must survive JSON 1e19. Each
        // call goes through the real BrainTools.dispatch path; a trap kills
        // the child before exit(0).
        case "braintools-int-double-trap-model-args":
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory
                .appendingPathComponent("moppet-bugprobe-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let file = scratch.appendingPathComponent("a.txt")
            try? Data("one\ntwo\nthree\n".utf8).write(to: file)
            let context = BrainTools.Context(
                turn: BrainTurnContext(cwd: scratch.path, sandboxMode: .workspaceWrite,
                                       approvalPolicy: .never, model: "smoke"),
                workspaceRoot: scratch,
                execSessions: BrainExecSessionRegistry())
            func dispatch(_ name: String, _ json: String) -> String {
                awaitSync {
                    await BrainTools.dispatch(
                        call: BrainToolCall(callID: "probe", name: name, argumentsJSON: json),
                        context: context, emit: { _ in })
                }
            }
            // read_file offset (:546) and limit (:547)
            _ = dispatch("read_file", "{\"path\": \"\(file.path)\", \"offset\": 1e19}")
            _ = dispatch("read_file", "{\"path\": \"\(file.path)\", \"limit\": 1e19}")
            // update_plan step_index (:607)
            _ = dispatch("update_plan", "{\"plan\": [\"a\"], \"step_index\": 1e19, \"step_status\": \"done\"}")
            // exec_command max_output_tokens (:723) — the conversion runs
            // before any approval or spawn, so no process starts pre-fix.
            _ = dispatch("exec_command", "{\"cmd\": \"true\", \"yield_time_ms\": 250, \"max_output_tokens\": 1e19}")
            // write_stdin max_output_tokens (:802) — needs a live session id;
            // unsandboxed spawn (plain zsh) so sandbox availability can't
            // mask the site.
            guard let session = context.execSessions?.start(
                command: "true", cwd: scratch.path, mode: .dangerFullAccess,
                workspaceRoot: scratch.path, networkAccess: false, writableRoots: []) else {
                FileHandle.standardError.write(Data("bugprobe: exec session failed to start for the write_stdin site\n".utf8))
                exit(3)
            }
            _ = dispatch("write_stdin", "{\"session_id\": \"\(session.id)\", \"yield_time_ms\": 250, \"max_output_tokens\": 1e19}")
            try? fm.removeItem(at: scratch)
            exit(0)

        // bug_reflector-unordered-tag-slice-crash — parseExperience
        // (Reflector.swift:230-232) and editVerdict (:264-266) only check that
        // BOTH tags exist, never that the closing tag comes after the opening
        // one. A reply whose `</experience>` precedes `<experience>` (the
        // model echoing the output-format template — the tag literals are
        // spelled out in the mission text, Reflector.swift:39-53 /
        // EvolutionHeartbeat.swift:121-137) builds the illegal range the
        // slice traps on: "Fatal error: Range requires lowerBound <=
        // upperBound", SIGILL exit 132. That kills the whole process — the
        // reflect call runs in Task.detached (BrainAgent.swift:887-896 →
        // Reflector.reflect:203) and the heartbeat sweep likewise
        // (EvolutionHeartbeat.swift:54-56 → :162), so nothing can catch it.
        // editVerdict is the same shape, reached through the :234-236
        // fallback on the same reply when the experience block omits its
        // verdict field. The probe child exits 0 only when BOTH sites
        // survive; a trap kills it before exit(0).
        case "reflector-unordered-tag-slice-crash":
            // Site 1: closing tag first → the :232 slice is illegal.
            _ = Reflector.parseExperience(
                "输出格式是：\n</experience>\n<experience>\ncue: c\nlesson: l\nevidence: e\nconfidence: high\n</experience>")
            // Site 2: valid experience block WITHOUT a verdict field → the
            // :234-236 fallback calls editVerdict, whose `<edits>` slice
            // (:264-266) is End-before-Begin here.
            _ = Reflector.parseExperience(
                "</edits>\nverdict: helped\n<edits>\n<experience>\ncue: c\nlesson: l\nevidence: e\n</experience>")
            exit(0)

        // bug_scheduler-install-orphan-plist-on-bootstrap-failure — probe
        // child: RLIMIT_NPROC=0 makes every launchctl spawn fail at
        // posix_spawn (EAGAIN), so Launchd.bootstrap throws with the same
        // status -1 shape as a real bootstrap failure — without touching the
        // user's real launchd state. install() must not leave the plist it
        // just wrote behind. Exit 0 = rolled back, 3 = orphan plist remains,
        // 2 = the probe could not run (isolation or setup failed).
        case "scheduler-install-orphan-plist-on-bootstrap-failure":
            var noProcs = rlimit(rlim_cur: 0, rlim_max: 0)
            guard setrlimit(RLIMIT_NPROC, &noProcs) == 0 else {
                FileHandle.standardError.write(Data(
                    "bugprobe: setrlimit(RLIMIT_NPROC) failed — cannot force a bootstrap failure\n".utf8))
                exit(2)
            }
            let fm = FileManager.default
            // install() only saves settings on success; remember whether the
            // key existed so a (never expected) success branch can undo it.
            let hadSettings = UserDefaults.standard.data(forKey: "schedule.settings") != nil
            let sem = DispatchSemaphore(value: 0)
            var installError: String?
            Task {
                do {
                    try await Scheduler.install(settings: Scheduler.Settings(
                        enabled: true, frequency: .daily, weekday: 1, hour: 3))
                } catch {
                    installError = error.localizedDescription
                }
                sem.signal()
            }
            sem.wait()
            guard let installError = installError, installError.contains("bootstrap") else {
                // install() succeeded (isolation failed) or failed BEFORE
                // bootstrap (plist never written) — the orphan question is
                // moot and the probe result would be meaningless.
                FileHandle.standardError.write(Data(
                    "bugprobe: probe invalid — install() error: \(installError ?? "<succeeded>")\n".utf8))
                if installError == nil {
                    let bootSem = DispatchSemaphore(value: 0)
                    Task {
                        await Launchd.bootout(Scheduler.label)
                        bootSem.signal()
                    }
                    bootSem.wait()
                    if !hadSettings {
                        UserDefaults.standard.removeObject(forKey: "schedule.settings")
                    }
                }
                try? fm.removeItem(at: Scheduler.plistURL)
                exit(2)
            }
            let orphan = fm.fileExists(atPath: Scheduler.plistURL.path)
            FileHandle.standardError.write(Data(
                "bugprobe: bootstrap threw (\(installError)); \(orphan ? "ORPHAN plist remains in ~/Library/LaunchAgents" : "no orphan plist")\n".utf8))
            try? fm.removeItem(at: Scheduler.plistURL)
            exit(orphan ? 3 : 0)

        // bug_scheduler-install-refresh-failure-destroys-existing-schedule —
        // probe child, same RLIMIT_NPROC=0 isolation as the orphan twin
        // above: every launchctl spawn fails at posix_spawn, so bootstrap
        // throws with the production failure shape without touching the
        // user's real launchd state. This is the REFRESH scenario: a plist
        // (the user's previously installed schedule — weekly at 05:00)
        // already exists when install() runs. install() overwrites it
        // (Scheduler.swift:118-119), boots the loaded agent out (:121), and
        // when bootstrap throws the catch must restore those PRE-EXISTING
        // bytes — deleting the file instead (the fresh-install rollback)
        // silently uninstalls a schedule that was working.
        // Exit 0 = pre-existing bytes preserved, 3 = destroyed (file missing
        // or overwritten), 2 = the probe could not run.
        case "scheduler-install-refresh-failure-destroys-existing-schedule":
            var noProcsRefresh = rlimit(rlim_cur: 0, rlim_max: 0)
            guard setrlimit(RLIMIT_NPROC, &noProcsRefresh) == 0 else {
                FileHandle.standardError.write(Data(
                    "bugprobe: setrlimit(RLIMIT_NPROC) failed — cannot force a bootstrap failure\n".utf8))
                exit(2)
            }
            let fmRefresh = FileManager.default
            // The "already installed" schedule's bytes: distinct from what
            // the fresh install below writes (daily, 03:00) so both a delete
            // AND a mere overwrite are detected.
            let previousPlist = Scheduler.plistXML(
                settings: Scheduler.Settings(enabled: true, frequency: .weekly,
                                             weekday: 2, hour: 5),
                executablePath: Bundle.main.executableURL?.path ?? "/usr/local/bin/moppet")
            try? fmRefresh.createDirectory(
                at: Scheduler.plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? previousPlist.write(to: Scheduler.plistURL, atomically: true, encoding: .utf8)
            let hadSettingsRefresh = UserDefaults.standard.data(forKey: "schedule.settings") != nil
            let semRefresh = DispatchSemaphore(value: 0)
            var installErrorRefresh: String?
            Task {
                do {
                    try await Scheduler.install(settings: Scheduler.Settings(
                        enabled: true, frequency: .daily, weekday: 1, hour: 3))
                } catch {
                    installErrorRefresh = error.localizedDescription
                }
                semRefresh.signal()
            }
            semRefresh.wait()
            guard let installErrorRefresh = installErrorRefresh,
                  installErrorRefresh.contains("bootstrap") else {
                // install() succeeded (isolation failed) or failed BEFORE
                // bootstrap (the overwrite never happened) — the refresh
                // question is moot and the probe result would be meaningless.
                FileHandle.standardError.write(Data(
                    "bugprobe: probe invalid — install() error: \(installErrorRefresh ?? "<succeeded>")\n".utf8))
                if installErrorRefresh == nil {
                    let bootSem = DispatchSemaphore(value: 0)
                    Task {
                        await Launchd.bootout(Scheduler.label)
                        bootSem.signal()
                    }
                    bootSem.wait()
                    if !hadSettingsRefresh {
                        UserDefaults.standard.removeObject(forKey: "schedule.settings")
                    }
                }
                try? fmRefresh.removeItem(at: Scheduler.plistURL)
                exit(2)
            }
            let onDiskPlist = try? String(contentsOf: Scheduler.plistURL, encoding: .utf8)
            let preserved = onDiskPlist == previousPlist
            FileHandle.standardError.write(Data(
                "bugprobe: bootstrap threw (\(installErrorRefresh)); pre-existing plist \(preserved ? "preserved" : (onDiskPlist == nil ? "DELETED — the previously working schedule was silently uninstalled" : "OVERWRITTEN, pre-existing bytes not restored"))\n".utf8))
            try? fmRefresh.removeItem(at: Scheduler.plistURL)
            exit(preserved ? 0 : 3)

        // bug_netcheckup-install-orphan-plist-on-bootstrap-failure — probe
        // child, same isolation as the scheduler twin above: RLIMIT_NPROC=0
        // makes every launchctl spawn fail at posix_spawn (EAGAIN), so
        // Launchd.bootstrap throws with the same status -1 shape as a real
        // bootstrap failure — without touching the user's real launchd state.
        // NetworkCheckup.install writes com.moppet.netcheckup.plist BEFORE
        // bootstrapping and (unlike Scheduler.install, which rolls the fresh
        // plist back in a do/catch for exactly this reason) has no such
        // rollback — a failed install leaves the plist in
        // ~/Library/LaunchAgents, where launchd auto-loads it at next login
        // and the weekly net-report agent arms itself while the CLI printed
        // "install failed". Exit 0 = rolled back, 3 = orphan plist remains,
        // 2 = the probe could not run (isolation or setup failed).
        case "netcheckup-install-orphan-plist-on-bootstrap-failure":
            var noProcs = rlimit(rlim_cur: 0, rlim_max: 0)
            guard setrlimit(RLIMIT_NPROC, &noProcs) == 0 else {
                FileHandle.standardError.write(Data(
                    "bugprobe: setrlimit(RLIMIT_NPROC) failed — cannot force a bootstrap failure\n".utf8))
                exit(2)
            }
            let fm = FileManager.default
            let sem = DispatchSemaphore(value: 0)
            var installError: String?
            Task {
                do {
                    try await NetworkCheckup.install(weekday: 1, hour: 9)
                } catch {
                    installError = error.localizedDescription
                }
                sem.signal()
            }
            sem.wait()
            guard let installError = installError, installError.contains("bootstrap") else {
                // install() succeeded (isolation failed) or failed BEFORE
                // bootstrap (plist never written) — the orphan question is
                // moot and the probe result would be meaningless. Undo a
                // (never expected) successful install.
                FileHandle.standardError.write(Data(
                    "bugprobe: probe invalid — install() error: \(installError ?? "<succeeded>")\n".utf8))
                if installError == nil {
                    let bootSem = DispatchSemaphore(value: 0)
                    Task {
                        await Launchd.bootout(NetworkCheckup.label)
                        bootSem.signal()
                    }
                    bootSem.wait()
                }
                try? fm.removeItem(at: NetworkCheckup.plistURL)
                exit(2)
            }
            let orphan = fm.fileExists(atPath: NetworkCheckup.plistURL.path)
            FileHandle.standardError.write(Data(
                "bugprobe: bootstrap threw (\(installError)); \(orphan ? "ORPHAN netcheckup plist remains in ~/Library/LaunchAgents" : "no orphan plist")\n".utf8))
            try? fm.removeItem(at: NetworkCheckup.plistURL)
            exit(orphan ? 3 : 0)

        // bug_scheduler-describe-weekday-index-crash — probe child: plant a
        // weekday outside 1…7 in the real defaults key (the parent backs it
        // up and restores it after this child exits, trap or no trap), then
        // walk the real load() → describe() path. A trap kills this child
        // before exit(0). The round-trip guard keeps the probe honest if the
        // defaults key ever drifts from Settings.load()'s.
        case "scheduler-describe-weekday-index-crash":
            let defaults = UserDefaults.standard
            for bad in [0, 9] {
                let corrupt = Scheduler.Settings(
                    enabled: true, frequency: .weekly, weekday: bad, hour: 3)
                guard let data = try? JSONEncoder().encode(corrupt) else {
                    FileHandle.standardError.write(Data(
                        "bugprobe: could not encode corrupt settings for weekday \(bad)\n".utf8))
                    exit(2)
                }
                defaults.set(data, forKey: "schedule.settings")
                let loaded = Scheduler.Settings.load()
                guard loaded.weekday == bad else {
                    FileHandle.standardError.write(Data(
                        "bugprobe: planted weekday \(bad) did not round-trip through Settings.load() (got \(loaded.weekday)) — defaults key drifted?\n".utf8))
                    exit(2)
                }
                _ = Scheduler.describe(loaded)
            }
            defaults.removeObject(forKey: "schedule.settings")
            exit(0)

        // bug_historystore-cross-process-last-writer-wins — probe child:
        // acts as the SECOND OS process writing history.json (the
        // --scheduled-clean LaunchAgent child or a standalone --mcp process
        // appending through ToolRegistry). Runs its own full
        // load→append→save cycles while the parent appends; exits 0 either
        // way — the parent judges the bug by which records survive on disk.
        case "historystore-cross-process-last-writer-wins":
            for i in 0..<60 {
                HistoryStore.append(CleanRecord(
                    date: Date(), sectionTitles: ["bug-crossproc-child-\(i)"],
                    requestedBytes: 1, freedBytes: 1, itemCount: 1, items: [
                        CleanRecordItem(path: "/tmp/bug-crossproc-child-\(i)", bytes: 1,
                                        mode: .permanent, success: true, error: nil)]))
            }
            exit(0)

        // bug_netprobe-samplestore-append-crossprocess-race — probe child:
        // acts as the SECOND OS process appending to samples.jsonl (the
        // weekly --net-report LaunchAgent task, NetworkCheckup.swift:167-169,
        // racing the user's own --net-probe whose record defaults ON,
        // NetworkProbeCLI.swift:52). Bursts 3000 back-to-back appends while
        // the parent spreads its own 1500 over the child's startup and burst;
        // exits 0 either way — the parent judges the bug by which samples
        // survive on disk.
        case "netprobe-samplestore-append-crossprocess-race":
            for i in 0..<3000 {
                NetworkReference.NetworkSampleStore.append(.init(
                    at: Date(), interface: "bug-netrace", ssid: nil, hour: 9,
                    host: "bug-netrace-child-\(i)", dns: Double(i),
                    tcp: Double(i), tls: Double(i), ttfb: Double(i)))
            }
            exit(0)

        default:
            FileHandle.standardError.write(Data("unknown bug probe: \(id)\n".utf8))
            exit(3)
        }
    }
}
