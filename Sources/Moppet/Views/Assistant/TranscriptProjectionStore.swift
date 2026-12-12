import Foundation
import Observation

// MARK: - Transcript projection cache (A1)
//
// `displayRows` 原是 view 的计算属性：body 每次求值都对全部 items 跑一遍
// `AssistantTranscriptProjector.rows`。流式期间 `streamingText` 每个 token
// 变化都触发 body 重求值——投影、分组派生值全部白算一遍。
//
// 这里把投影挪进一个 @Observable store：以 items 数组为缓存键（BrainAgent
// 的 items 追加式增长，等值比较 O(n) 且仅在事件驱动 body 求值时发生），
// items 未变时直接返回缓存行。配合 AssistantActivityGroup 的构造时预计算
// （summary/intent/retrievals 等不再是每次读取都算），流式重渲染的成本从
// 「全量投影 × 每帧」降到「一次数组等值比较」。
//
// 纯缓存：不持强引用 brain，session 切换时调用方传入新 items 自然失效。
// @MainActor：与 AssistantView 的读取同线程，无需加锁。

@MainActor
@Observable
final class TranscriptProjectionStore {
    /// 唯一被观察的字段：投影后的可渲染行。
    private(set) var rows: [AssistantTranscriptRow] = []

    @ObservationIgnored private var cachedItems: [BrainResponseItem] = []
    @ObservationIgnored private var cachedResultsOnly = false
    @ObservationIgnored private var cachedIsWorking = false

    /// Chat opts into results only; the default retains the complete projection.
    func rows(for items: [BrainResponseItem], resultsOnly: Bool = false,
              isWorking: Bool = false) -> [AssistantTranscriptRow] {
        if items != cachedItems || resultsOnly != cachedResultsOnly || isWorking != cachedIsWorking {
            cachedItems = items
            cachedResultsOnly = resultsOnly
            cachedIsWorking = isWorking
            let projected = AssistantTranscriptProjector.rows(from: items)
            rows = resultsOnly
                ? AssistantChatTranscriptProjector.rows(from: projected, items: items, isWorking: isWorking)
                : projected
        }
        return rows
    }
}
