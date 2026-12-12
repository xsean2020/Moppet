import Foundation

struct BrainNativeContext: Codable, Equatable {
    let itemsJSON: Data
    let identity: String
}

/// Only adapters with a verified Responses replay contract implement this boundary.
protocol BrainNativeContextModel: BrainModel {
    var contextModelIdentity: String { get }
    var supportsNativeCompaction: Bool { get }
    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget) async throws -> BrainNativeContext
    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget, previousContext: BrainNativeContext?) async throws -> BrainNativeContext
    func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                    specs: [BrainTools.Spec], nativeContext: BrainNativeContext) async throws
        -> AsyncThrowingStream<BrainStreamEvent, Error>
}

extension BrainNativeContextModel {
    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget, previousContext: BrainNativeContext?) async throws -> BrainNativeContext {
        guard previousContext == nil else { throw BrainNativeCompactionError.unsupported }
        return try await compactContext(system: system, developer: developer, history: history, budget: budget)
    }
}

enum BrainNativeCompactionError: Error {
    case unsupported
}

/// Builds a bounded request while the original transcript remains intact.
enum BrainContextPreparation {
    static func streamTurn(model: BrainModel, history: [BrainResponseItem], currentStart: Int,
                           query: String, budget: BrainContextBudget, system: String,
                           developer: String, specs: [BrainTools.Spec], mode: BrainChatContext.Mode,
                           sessionID: String, isCurrent: @escaping () -> Bool) async throws
        -> AsyncThrowingStream<BrainStreamEvent, Error> {
        try checkCurrent(isCurrent)
        let projected = projectToolOutputs(history)
        let plan = try BrainChatContext.plan(
            history: projected, currentStart: currentStart, query: query, budget: budget,
            system: system, developer: developer, specs: specs, mode: mode,
            hasUnresolvedActionableCards: A2UICardState.hasUnresolvedActionableCards)
        guard plan.needsSummary else {
            try checkCurrent(isCurrent)
            return try await model.streamTurn(system: system, developer: developer,
                                              history: plan.history, specs: specs)
        }
        let native = model as? any BrainNativeContextModel
        let identity: String
        if let native { identity = native.contextModelIdentity }
        else if let sdk = model as? SDKChatModel {
            identity = "\(sdk.settings.vendor.rawValue):\(sdk.settings.activeProfileID ?? ""):\(sdk.settings.baseURL):\(sdk.settings.model)"
        } else { identity = String(reflecting: type(of: model)) }
        // Fingerprint original evidence, including card decisions, not just its
        // truncated tool projection. Entries never survive a content revision.
        let source = plan.omittedSummaryIndices.map { history[$0] }
        let key = BrainContextCache.key(history: source, indices: plan.omittedSummaryIndices,
                                        identity: identity, system: system, developer: developer,
                                        specs: specs, budget: budget)
        let cached = BrainContextCache.entry(sessionID: sessionID, key: key)
        if let native, native.supportsNativeCompaction {
            do {
                let compacted: BrainNativeContext
                if let existing = cached?.nativeContext, existing.identity == identity {
                    compacted = existing
                } else {
                    compacted = try await compactNative(
                        native, history: plan.omittedSummaryCandidates, budget: budget,
                        system: system, developer: developer, isCurrent: isCurrent)
                    try checkCurrent(isCurrent)
                    BrainContextCache.save(.init(key: key, summary: nil, nativeContext: compacted), sessionID: sessionID)
                }
                try checkCurrent(isCurrent)
                // Opaque bytes need room too; never assume compaction guarantees
                // a particular reduction ratio or truncate encrypted payloads.
                let size = BrainContextBudget.adding(plan.estimatedInputTokens,
                                                     BrainContextBudget.textTokens(String(decoding: compacted.itemsJSON, as: UTF8.self)))
                guard size <= budget.inputLimit else {
                    throw BrainContextError.requiredContextTooLarge(estimated: size, limit: budget.inputLimit)
                }
                return try await native.streamTurn(system: system, developer: developer,
                                                   history: plan.history, specs: specs, nativeContext: compacted)
            } catch BrainNativeCompactionError.unsupported {
                // The adapter proved the endpoint unavailable. Other failures
                // (authentication, network, invalid payload) keep their meaning.
            }
        }
        let summary: String
        if let existing = cached?.summary { summary = existing }
        else {
            do {
                summary = try await BrainContextSummarizer.summarize(
                    model: model, history: plan.omittedSummaryCandidates, budget: budget)
            } catch {
                try checkCurrent(isCurrent)
                if mode == .work { throw error }
                // Chat may proceed with the already bounded relevant selection.
                return try await model.streamTurn(system: system, developer: developer,
                                                  history: plan.history, specs: specs)
            }
            try checkCurrent(isCurrent)
            BrainContextCache.save(.init(key: key, summary: summary, nativeContext: nil), sessionID: sessionID)
        }
        let result = try BrainChatContext.plan(
            history: projected, currentStart: currentStart, query: query, budget: budget,
            system: system, developer: developer, specs: specs, mode: mode, summary: summary,
            hasUnresolvedActionableCards: A2UICardState.hasUnresolvedActionableCards)
        try checkCurrent(isCurrent)
        return try await model.streamTurn(system: system, developer: developer,
                                          history: result.history, specs: specs)
    }

    static func compactForStorage(model: BrainModel, history: [BrainResponseItem], budget: BrainContextBudget,
                                  sessionID: String, system: String, developer: String,
                                  isCurrent: @escaping () -> Bool) async throws -> String {
        try checkCurrent(isCurrent)
        let projected = projectToolOutputs(history)
        let native = model as? any BrainNativeContextModel
        let identity = native?.contextModelIdentity ?? String(reflecting: type(of: model))
        let key = BrainContextCache.key(history: history, indices: Array(history.indices), identity: identity,
                                        system: system, developer: developer, specs: [], budget: budget)
        if let native, native.supportsNativeCompaction {
            do {
                let compacted = try await compactNative(native, history: projected, budget: budget,
                                                        system: system, developer: developer, isCurrent: isCurrent)
                try checkCurrent(isCurrent)
                guard BrainContextCache.save(.init(key: key, summary: nil, nativeContext: compacted), sessionID: sessionID)
                else { throw BrainError("Context metadata could not be saved; the transcript is unchanged.") }
                return "native context prepared; full transcript retained"
            } catch BrainNativeCompactionError.unsupported {}
        }
        let summary = try await BrainContextSummarizer.summarize(model: model, history: projected, budget: budget)
        try checkCurrent(isCurrent)
        guard BrainContextCache.save(.init(key: key, summary: summary, nativeContext: nil), sessionID: sessionID)
        else { throw BrainError("Context metadata could not be saved; the transcript is unchanged.") }
        return "context summary prepared (\(summary.count) characters); full transcript retained"
    }

    private static func compactNative(_ model: any BrainNativeContextModel, history: [BrainResponseItem],
                                      budget: BrainContextBudget, system: String, developer: String,
                                      isCurrent: () -> Bool) async throws -> BrainNativeContext {
        var groups: [[BrainResponseItem]] = []
        var group: [BrainResponseItem] = []
        var openCalls: Set<String> = []
        for item in history {
            if case .message("user", _) = item, !group.isEmpty, openCalls.isEmpty {
                groups.append(group)
                group = []
            }
            group.append(item)
            if case .functionCall(let id, _, _) = item { openCalls.insert(id) }
            if case .functionCallOutput(let id, _) = item { openCalls.remove(id) }
            if case .imageItem(let id, _) = item, id != "user" { openCalls.remove(id) }
        }
        if !group.isEmpty { groups.append(group) }
        var previous: BrainNativeContext?
        var pending: [BrainResponseItem] = []
        var calls = 0
        func estimate(_ items: [BrainResponseItem]) -> Int {
            let opaque = previous.map { BrainContextBudget.textTokens(String(decoding: $0.itemsJSON, as: UTF8.self)) } ?? 0
            return BrainContextBudget.adding(opaque, BrainContextBudget.estimate(
                system: system, developer: developer, history: items, specs: []))
        }
        for group in groups {
            if estimate(pending + group) > budget.inputLimit, !pending.isEmpty {
                try checkCurrent(isCurrent)
                guard calls < 24 else { throw BrainContextError.summaryCallLimit }
                previous = try await model.compactContext(system: system, developer: developer,
                    history: pending, budget: budget, previousContext: previous)
                calls += 1
                pending = []
            }
            guard estimate(pending + group) <= budget.inputLimit else {
                throw BrainContextError.summaryRequestTooLarge(estimated: estimate(pending + group), limit: budget.inputLimit)
            }
            pending += group
        }
        if !pending.isEmpty {
            try checkCurrent(isCurrent)
            guard calls < 24 else { throw BrainContextError.summaryCallLimit }
            previous = try await model.compactContext(system: system, developer: developer,
                history: pending, budget: budget, previousContext: previous)
        }
        try checkCurrent(isCurrent)
        guard let previous else { throw BrainContextError.emptySummary }
        return previous
    }

    static func projectToolOutputs(_ history: [BrainResponseItem]) -> [BrainResponseItem] {
        let outputs = BrainContextWindow.outputPlan(history) { BrainOutputCompactor.shared.summary(forStored: $0) }
        return history.enumerated().map { index, item in
            if case .functionCallOutput(let id, _) = item, let output = outputs[index] {
                return .functionCallOutput(callID: id, output: output)
            }
            return item
        }
    }

    private static func checkCurrent(_ isCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }
}
