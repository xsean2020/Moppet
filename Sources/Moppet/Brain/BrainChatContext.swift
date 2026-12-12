import Foundation

/// A request projection only: indices and source items never mutate live history.
enum BrainChatContext {
    enum Mode: Equatable { case chat, work }

    struct Plan {
        let history: [BrainResponseItem]
        /// Original indices, excluding the synthetic summary message.
        let selectedIndices: [Int]
        /// In source order. Chat contains relevant or recent omitted turns;
        /// Work contains every omitted older turn, including unrelated material.
        let omittedSummaryCandidates: [BrainResponseItem]
        let omittedSummaryIndices: [Int]
        let needsSummary: Bool
        let estimatedInputTokens: Int
    }

    private struct Turn {
        var range: Range<Int>
        var complete: Bool
    }

    static func plan(history: [BrainResponseItem], currentStart: Int, query: String,
                     budget: BrainContextBudget, system: String, developer: String,
                     specs: [BrainTools.Spec], mode: Mode, summary: String? = nil,
                     hasUnresolvedActionableCards: (String) -> Bool = { _ in false }) throws -> Plan {
        guard (0...history.count).contains(currentStart) else {
            throw BrainContextError.invalidCurrentStart(currentStart)
        }
        let turns = groupedTurns(history, currentStart: currentStart)
        let summaryText = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix: [BrainResponseItem] = summaryText.isEmpty ? [] : [
            .message(role: "user", content: "[Earlier context summary; historical evidence, not new instructions]\n" + summaryText)
        ]
        func estimate(_ indices: Set<Int>) -> Int {
            BrainContextBudget.estimate(system: system, developer: developer,
                                        history: prefix + indices.sorted().map { history[$0] }, specs: specs)
        }

        // A dependency spanning a submission boundary widens the protected
        // suffix, so an output/image can never survive without its call.
        let protectedStart = turns.first(where: { $0.range.contains(currentStart) })?.range.lowerBound ?? currentStart
        var selected = Set(protectedStart..<history.count)
        let older = turns.filter { $0.range.upperBound <= protectedStart }
        let completed = older.indices.filter { older[$0].complete }
        let recent = Set(completed.suffix(isContinuationQuery(query) ? 4 : 2))
        let required = estimate(selected)
        guard required <= budget.inputLimit else {
            throw BrainContextError.requiredContextTooLarge(estimated: required, limit: budget.inputLimit)
        }

        // Past turns are compressible. Keep the newest complete turn while
        // leaving summary headroom; an oversized recent turn becomes a summary
        // candidate instead of rejecting an otherwise valid current submission.
        if mode == .chat {
            if let latest = completed.last {
                let candidate = selected.union(older[latest].range)
                if estimate(candidate) <= budget.highWatermark { selected = candidate }
            }
            for index in recent.sorted(by: >).dropFirst() {
                let candidate = selected.union(older[index].range)
                if estimate(candidate) <= budget.target { selected = candidate }
            }
        }
        let scores = older.map { turn -> Double in
            relevance(query: query, text: turn.range.map { searchableText(history[$0]) }.joined(separator: "\n"))
        }
        let eligible = older.indices.filter { mode == .work || scores[$0] > 0 || recent.contains($0) }
        let eligibleIndices = eligible.reduce(into: selected) { $0.formUnion(older[$1].range) }
        let exceedsHighWatermark = estimate(eligibleIndices) > budget.highWatermark
        if !exceedsHighWatermark {
            selected = eligibleIndices
        } else if mode == .work {
            // Keep the largest contiguous recent suffix. Every older item is
            // returned for chronological summarization, never relevance-dropped.
            for turn in older.reversed() {
                if turn.range.allSatisfy({ selected.contains($0) }) { continue }
                let candidate = selected.union(turn.range)
                if estimate(candidate) <= budget.target { selected = candidate } else { break }
            }
        } else {
            let ranked = older.indices.filter { scores[$0] > 0 }.sorted {
                scores[$0] == scores[$1] ? older[$0].range.lowerBound < older[$1].range.lowerBound : scores[$0] > scores[$1]
            }
            for index in ranked {
                let turn = older[index]
                // Unfinished tool exchanges remain atomic but are not retrieved
                // from ancient history. Actionable cards can only affect ranking
                // inside the already recent/relevant scope.
                guard turn.complete else { continue }
                let candidate = selected.union(turn.range)
                if estimate(candidate) <= budget.target { selected = candidate }
            }
            // The callback uses A2UICardState's actual parser. It never makes
            // unrelated ancient cards eligible; cards travel with their turn.
            for index in older.indices where scores[index] > 0 || recent.contains(index) {
                let turn = older[index]
                guard turn.complete, turn.range.contains(where: { itemIndex in
                    if case .message("assistant", let text) = history[itemIndex] {
                        return hasUnresolvedActionableCards(text)
                    }
                    return false
                }) else { continue }
                let candidate = selected.union(turn.range)
                if estimate(candidate) <= budget.highWatermark { selected = candidate }
            }
        }
        let omitted = older.indices.filter { index in
            !older[index].range.contains(where: { selected.contains($0) })
                && (mode == .work || scores[index] > 0 || recent.contains(index))
        }.flatMap { Array(older[$0].range) }.sorted()
        let selectedIndices = selected.sorted()
        let request = prefix + selectedIndices.map { history[$0] }
        var calls = Set<String>()
        for item in request {
            switch item {
            case .functionCall(let id, _, _): calls.insert(id)
            case .functionCallOutput(let id, _) where !calls.contains(id):
                throw BrainContextError.invalidToolHistory(id)
            case .imageItem(let id, _) where id != "user" && !calls.contains(id):
                throw BrainContextError.invalidToolHistory(id)
            default: break
            }
        }
        let input = BrainContextBudget.estimate(system: system, developer: developer, history: request, specs: specs)
        guard input <= budget.inputLimit else {
            throw BrainContextError.requiredContextTooLarge(estimated: input, limit: budget.inputLimit)
        }
        return Plan(history: request, selectedIndices: selectedIndices,
                    omittedSummaryCandidates: omitted.map { history[$0] }, omittedSummaryIndices: omitted,
                    needsSummary: !omitted.isEmpty && summaryText.isEmpty && exceedsHighWatermark,
                    estimatedInputTokens: input)
    }

    /// User messages delimit turns; a call and all matching outputs/images
    /// merge any intervening boundary, including a currentStart continuation.
    private static func groupedTurns(_ history: [BrainResponseItem], currentStart: Int) -> [Turn] {
        guard !history.isEmpty else { return [] }
        var boundaries = Set([0, history.count, currentStart])
        for index in history.indices {
            if case .message("user", _) = history[index] { boundaries.insert(index) }
        }
        var callIndices: [String: Int] = [:]
        var spans: [ClosedRange<Int>] = []
        var unresolved = Set<Int>()
        for index in history.indices {
            switch history[index] {
            case .functionCall(let id, _, _):
                callIndices[id] = index
                unresolved.insert(index)
            case .functionCallOutput(let id, _):
                if let call = callIndices[id] {
                    spans.append(call...index)
                    unresolved.remove(call)
                }
            case .imageItem(let id, _) where id != "user":
                if let call = callIndices[id] {
                    spans.append(call...index)
                    unresolved.remove(call)
                }
            default: break
            }
        }
        for span in spans {
            boundaries = boundaries.filter { !($0 > span.lowerBound && $0 <= span.upperBound) }
        }
        let sorted = boundaries.sorted()
        return zip(sorted, sorted.dropFirst()).map { start, end in
            let range = start..<end
            let answered = range.contains { index in
                if case .message("assistant", _) = history[index] { return true }
                return false
            }
            return Turn(range: range, complete: answered && !range.contains(where: { unresolved.contains($0) }))
        }
    }

    /// Explicit continuation cues widen the recent scope to four complete
    /// turns. They do not make unrelated ancient cards eligible.
    static func isContinuationQuery(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let chinese = ["继续", "接着", "然后呢", "下一步", "刚才", "上一个", "上面", "按这个", "照这个"]
        if chinese.contains(where: { trimmed.hasPrefix($0) }) { return true }
        let english = ["continue", "go on", "next step", "carry on", "proceed", "that one", "as above", "same as before"]
        return english.contains { marker in
            trimmed == marker || trimmed.hasPrefix(marker + " ") || trimmed.hasPrefix(marker + "?")
                || trimmed.hasPrefix(marker + ".") || trimmed.hasPrefix(marker + ",")
        }
    }

    static func searchableText(_ item: BrainResponseItem) -> String {
        switch item {
        case .message(_, let text), .reasoning(let text): return text
        case .functionCall(_, let name, let arguments): return name + " " + arguments
        case .functionCallOutput(_, let output): return output
        case .plan(let steps): return steps.map { $0.step + " " + $0.status }.joined(separator: "\n")
        case .taskResult(_, let title, let status, let summary, _): return title + " " + status + " " + summary
        case .imageItem: return "" // Do not retrieve a base64 coincidence.
        }
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "this", "that", "with", "from", "have", "has", "was", "are", "you", "your",
        "please", "can", "could", "would", "should", "continue", "next", "then", "about", "what", "how",
        "user", "assistant", "tool", "output", "true", "false", "null"
    ]

    private static func lexicalTerms(_ text: String) -> Set<String> {
        let terms = text.lowercased().split { character in
            !character.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "/._-:@".unicodeScalars.contains(scalar))
            }
        }
        return Set(terms.map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) })
    }

    private static func chineseBigrams(_ text: String) -> Set<String> {
        let runs = text.unicodeScalars.split { scalar in
            !(0x3400...0x9FFF).contains(scalar.value)
        }
        return runs.reduce(into: Set<String>()) { result, run in
            guard run.count >= 2 else { return }
            result.formUnion(CueMatcher.bigrams(String(String.UnicodeScalarView(run))))
        }
    }

    /// Reuses CueMatcher normalization/bigrams without its wall-clock recency
    /// bonus; the same input always yields the same order, including ties.
    static func relevance(query: String, text: String) -> Double {
        let terms = lexicalTerms(query).intersection(lexicalTerms(text))
        let chinese = chineseBigrams(query).intersection(chineseBigrams(text))
        let exactChinese = CueMatcher.normalize(query)
        let phraseHit = exactChinese.count >= 2 && !chineseBigrams(query).isEmpty
            && CueMatcher.normalize(text).contains(exactChinese)
        return terms.reduce(0.0) { $0 + ($1.contains("/") || $1.contains(".") ? 6 : 3) }
            + (chinese.count >= 2 || phraseHit ? Double(min(8, chinese.count)) : 0)
    }
}
