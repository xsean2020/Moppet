import Foundation

/// Offline Work-only integration checks. No settings loader, provider, shell,
/// user project, or real rollout directory is used. Empty means success.
enum WorkCodingSmoke {
    @MainActor
    static func run() async -> [String] {
        await run(root: FileManager.default.temporaryDirectory)
    }

    /// `root` is only a fixture parent; always create a unique child rather
    /// than treating the caller's directory as an authorized Work project.
    @MainActor
    static func run(root: URL) async -> [String] {
        let fm = FileManager.default
        let scratch = root.appendingPathComponent("work-offline-\(UUID().uuidString)", isDirectory: true)
        let project = scratch.appendingPathComponent("project", isDirectory: true)
        let rollouts = scratch.appendingPathComponent("rollouts", isDirectory: true)
        let outside = scratch.appendingPathComponent("outside.txt")
        var failures: [String] = []
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
            try fm.createDirectory(at: project, withIntermediateDirectories: false)
            try fm.createDirectory(at: rollouts, withIntermediateDirectories: false)
            try "fixture contents\n".write(to: project.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
            try "outside sentinel\n".write(to: outside, atomically: true, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: scratch)
            return ["Work smoke fixture setup failed: \(error.localizedDescription)"]
        }
        let savedRollouts = BrainRollout.rootOverride
        let savedHarness = HarnessStore.rootOverride
        let savedGrowth = GrowthPaths.rootOverride
        let savedEnabled = GrowthSettings.enabledOverride
        let savedEvolve = GrowthSettings.evolveOverride
        BrainRollout.rootOverride = rollouts
        HarnessStore.rootOverride = scratch.appendingPathComponent("harness", isDirectory: true)
        GrowthPaths.rootOverride = scratch.appendingPathComponent("growth", isDirectory: true)
        GrowthSettings.enabledOverride = false
        GrowthSettings.evolveOverride = false
        defer {
            BrainRollout.rootOverride = savedRollouts
            HarnessStore.rootOverride = savedHarness
            GrowthPaths.rootOverride = savedGrowth
            GrowthSettings.enabledOverride = savedEnabled
            GrowthSettings.evolveOverride = savedEvolve
            try? fm.removeItem(at: scratch)
        }

        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        func call(_ id: String, _ name: String, _ arguments: [String: Any]) throws -> BrainStreamEvent {
            let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
            return .toolCall(BrainToolCall(callID: id, name: name,
                                          argumentsJSON: String(decoding: data, as: UTF8.self)))
        }
        // Explicit empty settings: neither AISettings.load nor a vendor switch
        // (which reads the credential store) is permitted in this suite.
        let emptySettings = AISettings(vendor: .glm, baseURL: "", model: "", apiKey: "", activeProfileID: nil)
        let syntheticKey = "work-smoke-synthetic-\(UUID().uuidString)"
        var settings = emptySettings
        settings.apiKey = syntheticKey
        let scope = WorkCodingScope(id: "smoke", roots: [project])
        let names = Set(BrainTools.allSpecs(
            mcpTools: [(server: "fixture", name: "forbidden", description: "fixture", schema: [:])],
            mcpConnected: true, workScope: scope).map(\.name))
        expect(names == WorkCodingScope.allowedToolNames, "Work tool listing did not exactly match its allowlist")
        expect(!scope.contains(outside), "Work scope authorized a sibling fixture")

        var runtimes: [WorkCodingRuntime] = []
        do {
            let patch = "*** Begin Patch\n*** Add File: created.txt\n+created by offline smoke\n+\n*** End Patch"
            let scripted = ScriptedModel(scripted: [
                [try call("read", "read_file", ["path": "fixture.txt"]),
                 try call("patch", "apply_patch", ["patch": patch]),
                 try call("outside", "read_file", ["path": outside.path]),
                 try call("forbidden", "request_user_input", [:]),
                 try call("workdir", "exec_command", ["cmd": "false", "workdir": scratch.path]),
                 .completed(finalMessage: nil, usage: nil)],
                [.textDelta("draft"), .completed(finalMessage: "Work smoke final", usage: nil)],
            ])
            let runtime = WorkCodingRuntime(model: scripted)
            runtimes.append(runtime)
            var completed: WorkCodingRuntime.Snapshot?
            var completions = 0
            var snapshots: [WorkCodingRuntime.Snapshot] = []
            try runtime.start(prompt: "Exercise only the supplied offline fixture.", settings: settings,
                              roots: [project], approvalPolicy: .never,
                              onUpdate: { snapshots.append($0) },
                              onComplete: { completed = $0; completions += 1 })
            expect(runtime.snapshot?.isRunning == true, "Work initial snapshot appeared idle before submission")
            for _ in 0..<250 {
                if completed != nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            if let completed {
                expect(completed.text == "Work smoke final", "Work lost or duplicated the authoritative final text")
                expect(!completed.isRunning && !completed.cancelled && completed.error == nil,
                       "Work scripted turn did not settle successfully")
                expect(completions == 1, "Work completion was delivered more than once")
                expect(snapshots.allSatisfy { $0.settings.apiKey.isEmpty }, "Work snapshot exposed the synthetic API key")
                let tools = Dictionary(completed.tools.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                expect(tools["read"]?.output.contains("fixture contents") == true && tools["read"]?.isError == false,
                       "Work read_file did not execute against the fixture")
                expect(tools["patch"]?.isError == false &&
                       (try? String(contentsOf: project.appendingPathComponent("created.txt"), encoding: .utf8)) == "created by offline smoke\n",
                       "Work apply_patch did not create the fixture file")
                for id in ["outside", "forbidden", "workdir"] {
                    expect(tools[id]?.isError == true, "Work did not reject \(id)")
                }
                expect(tools["outside"]?.output.contains("outside sentinel") == false,
                       "Work leaked the outside fixture contents")
                expect((try? String(contentsOf: outside, encoding: .utf8)) == "outside sentinel\n",
                       "Work modified the outside fixture")
                let url = BrainRollout.fileURL(for: completed.sessionID)
                let persisted = try String(contentsOf: url, encoding: .utf8)
                expect(url.deletingLastPathComponent().standardizedFileURL == rollouts.standardizedFileURL,
                       "Work rollout escaped its temporary root")
                expect(!persisted.contains(syntheticKey), "Work rollout exposed the synthetic API key")
                expect(BrainRollout.load(sessionID: completed.sessionID)?.meta.originator == BrainRollout.workCodingOriginator,
                       "Work rollout did not preserve its isolated originator")
                let observed = scripted.receivedSystems + scripted.receivedDevelopers + scripted.receivedUserTexts
                expect(observed.allSatisfy { !$0.contains(syntheticKey) }, "Work model input exposed the synthetic API key")
            } else {
                failures.append("Work runtime timed out in offline smoke")
            }

            // Stop in the same actor turn before the queued submit can execute;
            // then reuse immediately to catch stale tasks/callbacks crossing turns.
            let cancelledModel = ScriptedModel(scripted: [[.completed(finalMessage: "restart final", usage: nil)]])
            let cancelledRuntime = WorkCodingRuntime(model: cancelledModel)
            runtimes.append(cancelledRuntime)
            var cancelledCount = 0
            var restarted: WorkCodingRuntime.Snapshot?
            try cancelledRuntime.start(prompt: "must never submit", settings: emptySettings, roots: [project],
                                       approvalPolicy: .never, onUpdate: { _ in },
                                       onComplete: { value in
                                           cancelledCount += 1
                                           expect(value.cancelled && !value.isRunning, "Work immediate stop did not settle cancelled")
                                       })
            let cancelledID = cancelledRuntime.snapshot?.sessionID ?? ""
            cancelledRuntime.stop()
            cancelledRuntime.stop()
            try cancelledRuntime.start(prompt: "restart", settings: emptySettings, roots: [project],
                                       approvalPolicy: .never, onUpdate: { _ in },
                                       onComplete: { restarted = $0 })
            for _ in 0..<250 {
                if restarted != nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            expect(cancelledCount == 1, "Work stop completion was not exactly once")
            expect(cancelledModel.receivedUserTexts == ["restart"], "Work submitted a cancelled/stale prompt")
            expect(restarted?.text == "restart final" && restarted?.cancelled == false,
                   "Work restart lost its final-only response or inherited cancellation")
            expect(!fm.fileExists(atPath: BrainRollout.fileURL(for: cancelledID).path),
                   "Work stop-before-start created a late rollout")
        } catch {
            failures.append("Work offline smoke failed: \(error.localizedDescription)")
        }
        for runtime in runtimes { await runtime.stopAndWait() }
        return failures
    }
}
