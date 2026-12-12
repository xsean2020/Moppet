import Foundation

/// Request-capture fixtures; no provider, credentials, or external transport.
enum BrainContextIntegrationSmoke {
    private final class Model: BrainNativeContextModel {
        var contextModelIdentity = "offline-native-model"
        var supportsNativeCompaction = true
        var unavailable = false
        var nativeCalls = 0
        var replayCalls = 0
        var ordinaryCalls = 0
        var summaryCalls = 0
        var onCompact: (() -> Void)?
        var requests: [[BrainResponseItem]] = []

        func compactContext(system: String, developer: String, history: [BrainResponseItem],
                            budget: BrainContextBudget) async throws -> BrainNativeContext {
            nativeCalls += 1
            if unavailable { throw BrainNativeCompactionError.unsupported }
            onCompact?()
            return .init(itemsJSON: Data(#"[{"type":"compaction","encrypted_content":"opaque-offline"}]"#.utf8),
                         identity: contextModelIdentity)
        }

        func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                        specs: [BrainTools.Spec], nativeContext: BrainNativeContext) async throws
            -> AsyncThrowingStream<BrainStreamEvent, Error> {
            guard nativeContext.identity == contextModelIdentity else { throw BrainError("wrong identity") }
            replayCalls += 1
            requests.append(history)
            return response("native result")
        }

        func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                        specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
            ordinaryCalls += 1
            requests.append(history)
            if system == BrainContextSummarizer.systemPrompt { summaryCalls += 1; return response("sharedtopic historical decision") }
            return response("ordinary result")
        }

        private func response(_ text: String) -> AsyncThrowingStream<BrainStreamEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(.completed(finalMessage: text, usage: nil))
                continuation.finish()
            }
        }
    }

    @MainActor
    static func run() async -> [String] {
        var failures: [String] = []
        func expect(_ value: Bool, _ name: String) { if !value { failures.append(name) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("context-integration-\(UUID().uuidString)")
        let previousRoot = BrainRollout.rootOverride
        let previousHarness = HarnessStore.rootOverride
        let previousGrowth = GrowthPaths.rootOverride
        let previousCompactor = BrainOutputCompactor.shared.isEnabled
        BrainRollout.rootOverride = root
        HarnessStore.rootOverride = root.appendingPathComponent("harness")
        GrowthPaths.rootOverride = root.appendingPathComponent("growth")
        BrainOutputCompactor.shared.isEnabled = false
        defer {
            BrainRollout.rootOverride = previousRoot
            HarnessStore.rootOverride = previousHarness
            GrowthPaths.rootOverride = previousGrowth
            BrainOutputCompactor.shared.isEnabled = previousCompactor
            try? FileManager.default.removeItem(at: root)
        }
        let budget = BrainContextBudget(windowTokens: 32768)
        var history: [BrainResponseItem] = []
        for index in 0..<20 {
            history.append(.message(role: "user", content: "sharedtopic decision \(index) " + String(repeating: "evidence ", count: 600)))
            history.append(.message(role: "assistant", content: "sharedtopic confirmed \(index)"))
        }
        history += [.message(role: "user", content: "recent question"), .message(role: "assistant", content: "recent reply")]
        let currentStart = history.count
        history.append(.message(role: "user", content: "sharedtopic decisions"))
        let original = history
        func request(_ model: Model, session: String, current: @escaping () -> Bool = { true }) async throws {
            let stream = try await BrainContextPreparation.streamTurn(
                model: model, history: history, currentStart: currentStart, query: "sharedtopic decisions",
                budget: budget, system: "test system", developer: "", specs: [], mode: .chat,
                sessionID: session, isCurrent: current)
            for try await _ in stream {}
        }
        do {
            let native = Model()
            try await request(native, session: "native")
            expect(native.nativeCalls == 1 && native.replayCalls == 1 && native.summaryCalls == 0,
                   "Native compact precedes summary and replays opaque output")
            try await request(native, session: "native")
            expect(native.nativeCalls == 1 && native.replayCalls == 2, "Native cache survives independent preparation")
            let unavailable = Model()
            unavailable.unavailable = true
            try await request(unavailable, session: "unsupported")
            expect(unavailable.nativeCalls == 1 && unavailable.summaryCalls > 0 && unavailable.replayCalls == 0,
                   "Summary fallback only after native unavailable")
            let plain = Model()
            plain.supportsNativeCompaction = false
            let stream = try await BrainContextPreparation.streamTurn(
                model: plain, history: [.message(role: "user", content: "hello")], currentStart: 0, query: "hello",
                budget: budget, system: "", developer: "", specs: [], mode: .chat, sessionID: "small", isCurrent: { true })
            for try await _ in stream {}
            expect(plain.nativeCalls == 0 && plain.summaryCalls == 0 && plain.ordinaryCalls == 1,
                   "Small context sends directly without compaction")
            var current = true
            let stale = Model()
            stale.onCompact = { current = false }
            do { try await request(stale, session: "cancelled", current: { current }); failures.append("Stale compaction accepted") }
            catch is CancellationError {}
            expect(stale.replayCalls == 0, "Stale compaction cannot send replay")
            expect(history == original, "Request preparation preserves full transcript")

            let runtimeHistory: [BrainResponseItem] = [
                .message(role: "user", content: "lunar poetry anthology"), .message(role: "assistant", content: "poetry recorded"),
                .message(role: "user", content: "engine.swift cache decision"), .message(role: "assistant", content: "cache is bounded"),
                .message(role: "user", content: "weather"), .message(role: "assistant", content: "sunny"),
                .message(role: "user", content: "meeting"), .message(role: "assistant", content: "noon"),
            ]
            let runtimeID = UUID().uuidString
            let writer = BrainRollout.Writer(meta: .init(id: runtimeID, timestamp: Date(), cwd: root.path,
                originator: "context-smoke", cliVersion: "test", instructions: nil))
            runtimeHistory.forEach { writer.append(item: $0) }
            let runtimeModel = ScriptedModel(scripted: [
                [.toolCall(.init(callID: "context-plan", name: "update_plan", argumentsJSON: #"{"plan":["verify cache"]}"#)),
                 .completed(finalMessage: nil, usage: nil)],
                [.completed(finalMessage: "cache verified", usage: nil)],
            ])
            var runtimeSettings = AISettings()
            runtimeSettings.contextWindowOverride = 128_000
            let runtime = BrainAgent(model: runtimeModel, settings: runtimeSettings)
            runtime.mcpEnabled = false
            runtime.announcesToPet = false
            runtime.resume(sessionID: runtimeID)
            await runtime.submit("engine.swift cache decision")
            expect(runtimeModel.receivedHistories.count == 2, "Actual run loop prepares every tool round")
            expect(runtimeModel.receivedHistories.allSatisfy { $0.contains(runtimeHistory[2]) && !$0.contains(runtimeHistory[0]) },
                   "Actual requests retrieve relevant evidence and omit old unrelated history")
            expect(runtimeModel.receivedHistories.last?.contains(where: {
                if case .functionCallOutput("context-plan", _) = $0 { return true }; return false
            }) == true, "Next-round request retains the current tool exchange")
            expect(runtimeModel.receivedInputEstimates.allSatisfy {
                $0 <= BrainContextBudget(windowTokens: 128_000).inputLimit
            }, "Every captured runtime request includes instructions and schemas within budget")
            expect(runtime.items.starts(with: runtimeHistory)
                && BrainRollout.load(sessionID: runtimeID)?.items == runtime.items,
                   "Runtime projection preserves full memory and replay history")
            let smallModel = ScriptedModel(scripted: [])
            runtimeSettings.contextWindowOverride = 64
            let small = BrainAgent(model: smallModel, settings: runtimeSettings)
            small.mcpEnabled = false
            small.announcesToPet = false
            small.cwd = root.path
            await small.submit("hello")
            expect(smallModel.receivedHistories.isEmpty && small.lastError?.contains("input budget") == true,
                   "Small-window runtime rejects fixed overhead before transport")

            let entry = BrainContextCache.Entry(key: "first", summary: "one", nativeContext: nil)
            expect(BrainContextCache.save(entry, sessionID: "backup"), "Context metadata persists")
            expect(BrainContextCache.save(.init(key: "second", summary: "two", nativeContext: nil), sessionID: "backup"),
                   "Context metadata updates")
            let target = root.appendingPathComponent("context")
                .appendingPathComponent(BrainContextCache.fingerprint(Data("backup".utf8)) + ".json")
            expect(FileManager.default.fileExists(atPath: target.appendingPathExtension("bak").path), "Metadata writes back up previous file")
            expect(BrainContextCache.entry(sessionID: "backup", key: "first") == entry, "Metadata reload preserves entries")
            let corrupt = root.appendingPathComponent("context")
                .appendingPathComponent(BrainContextCache.fingerprint(Data("corrupt".utf8)) + ".json")
            try Data("{corrupt".utf8).write(to: corrupt)
            expect(BrainContextCache.entry(sessionID: "corrupt", key: "first") == nil, "Corrupt metadata disables load")
            expect(!BrainContextCache.save(entry, sessionID: "corrupt"), "Corrupt metadata disables writes")
            expect(try Data(contentsOf: corrupt) == Data("{corrupt".utf8), "Corrupt metadata remains intact")
        } catch { failures.append("Context integration: \(error)") }
        return failures
    }
}
