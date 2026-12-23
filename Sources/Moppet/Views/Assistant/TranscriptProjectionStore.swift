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
    /// Chat 时间轴投影（时间轴刻度 + 行→刻度映射）。
    ///
    /// PERF：`AssistantHistoryProjection.chat` 会对每个用户轮次跑一遍
    /// split/prefix、对最后一条回答跑一遍去反引号/折行的预览管线。
    /// 它此前写在 body 里、且同一趟 body 里被算了两遍（transcript 一次、
    /// brainTranscript 一次）——打字、改窗口尺寸这类与消息无关的重绘
    /// 也要重付这份成本。投影只依赖 rows，rows 由本 store 缓存，
    /// 所以在这里一并重算：输入没变时读取即命中。
    private(set) var chatHistory = AssistantHistoryProjection(entries: [], rowEntries: [:])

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
            if resultsOnly { chatHistory = AssistantHistoryProjection.chat(rows: rows) }
        }
        return rows
    }

    /// Chat 时间轴投影的读取入口：先按最新 items 推进 `rows`（命中缓存时
    /// 只是一次数组比较），再返回同一次重算产出的时间轴投影。
    func chatHistory(for items: [BrainResponseItem], isWorking: Bool) -> AssistantHistoryProjection {
        _ = rows(for: items, resultsOnly: true, isWorking: isWorking)
        return chatHistory
    }
}
