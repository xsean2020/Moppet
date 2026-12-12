import Foundation

/// Focused offline coverage; parent smoke runner owns invocation. Empty is success.
enum BrainContextSmoke {
    static func run() async -> [String] {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append("Context: " + message) }
        }
        let budget = BrainContextBudget(windowTokens: 16_384)
        for window in [0, 64, 512, 4_096, 16_384, 128_000, Int.max] {
            let value = BrainContextBudget(windowTokens: window)
            expect(value.outputTokens <= 4_096 && value.outputTokens <= window / 4,
                   "output reserve exceeds the window quarter")
            expect(value.inputLimit <= window - value.outputTokens && value.target <= value.highWatermark,
                   "budget thresholds are inconsistent")
        }
        let spec = BrainTools.Spec(name: "lookup", description: "fixture",
                                   parametersJSONSchema: ["type": "object", "description": String(repeating: "schema", count: 200)],
                                   risk: .readOnly)
        let base = BrainContextBudget.estimate(system: "", developer: "", history: [], specs: [])
        expect(BrainContextBudget.estimate(system: "system", developer: "developer", history: [], specs: [spec]) > base + 400,
               "whole request failed to count instructions and tool schema")
        expect(BrainContextBudget.estimate(.functionCall(callID: "c", name: "lookup", arguments: String(repeating: "arg", count: 100))) > 140,
               "tool arguments are absent from accounting")
        expect(BrainContextBudget.estimate(.imageItem(callID: "user", dataURL: "data:image/png;base64,AA==")) >= 4_096,
               "image reserve is missing")
        let pixelPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aI1cAAAAASUVORK5CYII="
        expect(BrainContextBudget.imageTokens(dataURL: "data:image/png;base64," + pixelPNG) < 1_024,
               "ImageIO dimensions were not used for a valid small image")
        expect(BrainContextBudget.imageTokens(width: 4_032, height: 3_024) <= 4_608,
               "normal photo accounting should use resized patches/tiles, not base64 length")
        expect(BrainContextBudget.textTokens(String(repeating: "a", count: 300)) == 100
               && BrainContextBudget.textTokens(String(repeating: "中", count: 100)) == 200,
               "mixed ASCII/CJK accounting changed unexpectedly")
        expect(BrainChatContext.isContinuationQuery("继续刚才的分析")
               && BrainChatContext.isContinuationQuery("Continue with that plan")
               && !BrainChatContext.isContinuationQuery("inspect /tmp/new.swift"),
               "explicit continuation cues were not recognized")

        let history: [BrainResponseItem] = [
            .message(role: "user", content: "Remember the lunar poetry anthology"),
            .message(role: "assistant", content: "Poetry anthology saved. ```a2ui\nancient-unrelated\n```"),
            .message(role: "user", content: "Inspect /tmp/project/engine.swift and 修复缓存路径"),
            .functionCall(callID: "old", name: "read", arguments: "{\"path\":\"/tmp/project/engine.swift\"}"),
            .functionCallOutput(callID: "old", output: "缓存路径 uses /tmp/project/engine.swift"),
            .imageItem(callID: "old", dataURL: "data:image/png;base64,AA=="),
            .message(role: "assistant", content: "Relevant read complete; path confirmed."),
            .message(role: "user", content: "Discuss tomorrow's appointment"),
            .message(role: "assistant", content: "Appointment at noon."),
            .message(role: "user", content: "继续修复缓存路径 /tmp/project/engine.swift"),
            .functionCall(callID: "current", name: "read", arguments: "{}"),
            .functionCallOutput(callID: "current", output: "continuation output"),
            .imageItem(callID: "current", dataURL: "data:image/png;base64,AA=="),
            .message(role: "assistant", content: "Still working"),
        ]
        func make(_ mode: BrainChatContext.Mode, _ items: [BrainResponseItem] = history,
                  _ limit: BrainContextBudget = budget, summary: String? = nil) throws -> BrainChatContext.Plan {
            try BrainChatContext.plan(history: items, currentStart: min(9, items.count),
                                      query: "修复缓存路径 /tmp/project/engine.swift", budget: limit,
                                      system: "fixture system", developer: "fixture developer", specs: [spec],
                                      mode: mode, summary: summary,
                                      hasUnresolvedActionableCards: { $0.contains("ancient-unrelated") })
        }
        do {
            let roomy = BrainContextBudget(windowTokens: 64_000)
            let chat = try make(.chat, history, roomy)
            expect(!chat.selectedIndices.contains(0) && !chat.selectedIndices.contains(1),
                   "unrelated ancient turn/card was pinned")
            expect((2...8).allSatisfy(chat.selectedIndices.contains), "relevant tool turn or recent complete turn was lost")
            expect((9..<history.count).allSatisfy(chat.selectedIndices.contains), "current continuation was dropped")
            expect(chat.selectedIndices == chat.selectedIndices.sorted(), "projection reordered source history")
            expect(chat.estimatedInputTokens == BrainContextBudget.estimate(system: "fixture system", developer: "fixture developer",
                                                                           history: chat.history, specs: [spec]),
                   "plan estimate does not match the actual planned request")
            expect(chat.estimatedInputTokens <= roomy.inputLimit, "planned request exceeds input budget")
            let repeatPlan = try make(.chat, history, roomy)
            expect(chat.history == repeatPlan.history, "selection is not deterministic")
            let work = try make(.work, history, roomy)
            expect(work.selectedIndices.contains(0), "Work relevance-dropped old chronological history")
            let constrained = try make(.chat)
            expect(!constrained.selectedIndices.contains(2) && constrained.omittedSummaryIndices.contains(2),
                   "large relevant turn should become an explicit summary candidate")
            expect(constrained.needsSummary, "omitted relevant evidence did not request summary")
            expect((2...6).allSatisfy(constrained.omittedSummaryIndices.contains), "tool call/output/image split across selection")
            let summarized = try make(.chat, history, budget, summary: "engine.swift 缓存路径 read; image unavailable")
            let summaryCount = summarized.history.filter {
                if case .message("user", let text) = $0 { return text.hasPrefix("[Earlier context summary;") }
                return false
            }.count
            expect(!summarized.needsSummary && summaryCount == 1,
                   "supplied summary was not included once in the request")
            let workConstrained = try make(.work)
            expect(workConstrained.omittedSummaryIndices.contains(0), "Work discarded old unrelated evidence instead of summarizing")
        } catch { failures.append("Context plan fixture failed: \(error.localizedDescription)") }

        do {
            let items: [BrainResponseItem] = [
                .message(role: "user", content: "previous"), .message(role: "assistant", content: "done"),
                .functionCall(callID: "cross", name: "read", arguments: "{}"),
                .message(role: "user", content: "continuation"),
                .functionCallOutput(callID: "cross", output: "result"), .imageItem(callID: "cross", dataURL: "data:image/png;base64,AA=="),
            ]
            let result = try BrainChatContext.plan(history: items, currentStart: 3, query: "continue", budget: budget,
                                                   system: "", developer: "", specs: [], mode: .chat)
            expect((2..<items.count).allSatisfy(result.selectedIndices.contains), "cross-boundary dependency did not widen protected suffix")
        } catch { failures.append("Context cross-boundary fixture failed: \(error.localizedDescription)") }

        do {
            let items: [BrainResponseItem] = [
                .message(role: "user", content: "small older evidence"), .message(role: "assistant", content: "done"),
                .message(role: "user", content: String(repeating: "oversized recent evidence ", count: 3_000)),
                .message(role: "assistant", content: "done"), .message(role: "user", content: "continue"),
            ]
            let result = try BrainChatContext.plan(history: items, currentStart: 4, query: "continue", budget: budget,
                                                   system: "", developer: "", specs: [], mode: .work)
            expect(result.selectedIndices == [4] && result.omittedSummaryIndices == [0, 1, 2, 3],
                   "Work must not jump over an oversized recent turn to retain older evidence")
        } catch { failures.append("Context Work suffix fixture failed: \(error.localizedDescription)") }

        do {
            _ = try BrainChatContext.plan(history: [.message(role: "user", content: String(repeating: "huge", count: 16_000))],
                                          currentStart: 0, query: "huge", budget: budget, system: "", developer: "", specs: [], mode: .chat)
            failures.append("Context: huge current input did not fail before sending")
        } catch BrainContextError.requiredContextTooLarge { } catch { failures.append("Context: wrong oversized-input error") }
        do {
            _ = try BrainChatContext.plan(history: [], currentStart: 1, query: "", budget: budget,
                                          system: "", developer: "", specs: [], mode: .chat)
            failures.append("Context: invalid submission boundary accepted")
        } catch BrainContextError.invalidCurrentStart { } catch { failures.append("Context: wrong boundary error") }

        do {
            let long: [BrainResponseItem] = [.message(role: "user", content: String(repeating: "缓存路径 /tmp/project.swift\n", count: 600))]
            let chunks = try BrainContextSummarizer.chunks(history: long, budget: budget)
            expect(chunks.count > 1, "long summary evidence was not chunked")
            for chunk in chunks {
                expect(BrainContextBudget.estimate(system: BrainContextSummarizer.systemPrompt, developer: "", history: chunk, specs: []) <= budget.target,
                       "summary chunk exceeds its target input budget")
            }
            let model = ContextSmokeModel(budget: budget)
            let summary = try await BrainContextSummarizer.summarize(model: model, history: long, budget: budget)
            expect(!summary.isEmpty && model.calls == chunks.count && model.validRequests,
                   "summary did not use bounded specs-free streamTurn chunks")
            let huge: [BrainResponseItem] = [.message(role: "user", content: String(repeating: "x", count: 1_000_000))]
            let callsBefore = model.calls
            do {
                _ = try await BrainContextSummarizer.summarize(model: model, history: huge, budget: budget)
                failures.append("Context: unbounded summary input did not fail")
            } catch BrainContextError.summaryCallLimit { } catch { failures.append("Context: wrong summary-size error") }
            expect(model.calls == callsBefore, "oversized summary called the model before rejecting")
        } catch { failures.append("Context summary fixture failed: \(error.localizedDescription)") }
        return failures
    }
}

private final class ContextSmokeModel: BrainModel {
    let budget: BrainContextBudget
    private(set) var calls = 0
    private(set) var validRequests = true
    init(budget: BrainContextBudget) { self.budget = budget }
    func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                    specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        calls += 1
        validRequests = validRequests && specs.isEmpty
            && BrainContextBudget.estimate(system: system, developer: developer, history: history, specs: specs) <= budget.inputLimit
        return AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("缓存路径 /tmp/project.swift was discussed."))
            continuation.yield(.completed(finalMessage: nil, usage: nil))
            continuation.finish()
        }
    }
}
