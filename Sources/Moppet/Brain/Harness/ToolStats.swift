import Foundation

/// 工具调用健康聚合（确定性、零模型成本）。
///
/// 数据源与口径（如实声明，提示块是建议性质，不当精确指标用）：
/// - `TurnOutcomeLog`：回合级 `toolNames` + `toolErrors` 计数。**没有逐工具
///   的成败标记**，所以 `errors` 是「含该工具的回合里出现过工具错误」的
///   共现近似——同一回合多个工具时无法归因到具体哪一个。
/// - `BrainTaskMemory.load()`：任务级失败原因按 tools 归属，取最近样本
///   （任务失败≠某工具错，但「最近一次这类任务挂在哪」对 worker 有定锚价值）。
struct ToolStat: Equatable {
    var name: String
    /// 出现该工具的回合数。
    var calls: Int
    /// 其中伴随工具错误的回合数（共现近似，见上）。
    var errors: Int
    var errorRate: Double { calls > 0 ? Double(errors) / Double(calls) : 0 }
    /// 最近一条涉及该工具的失败任务的错误样本（无可得为 nil）。
    var errorSample: String?
}

enum ToolStats {

    /// 样本太少不说话——避免一两回合的偶发变成「工具坏了」。
    static let minCalls = 5
    /// 高危门限。
    static let errorRateThreshold = 0.30
    /// 提示块字符上限（worker 注入的 token 闸的一部分）。
    static let tipClip = 300
    /// 最多点名几个高危工具。
    static let tipMaxTools = 2
    static let tipSampleClip = 60
    /// 回看窗口。
    static let days = 7

    /// 聚合。`outcomes` / `runs` 参数供测试注入固定语料；生产直读日志。
    static func aggregate(days: Int = ToolStats.days,
                          outcomes: [TurnOutcome]? = nil,
                          runs: [BrainTaskRun]? = nil) -> [ToolStat] {
        let turnList = outcomes ?? TurnOutcomeLog.load(days: days)
        let runList = runs ?? BrainTaskMemory.load()
        var calls: [String: Int] = [:]
        var errors: [String: Int] = [:]
        for outcome in turnList where !outcome.headless {
            for name in Set(outcome.toolNames) {
                calls[name, default: 0] += 1
                if outcome.toolErrors > 0 { errors[name, default: 0] += 1 }
            }
        }
        // 失败样本按任务 tools 归属：新→旧扫，每工具只留最近一条。
        var samples: [String: String] = [:]
        for run in runList.sorted(by: { $0.at > $1.at }) {
            guard run.outcome == "failed", let error = run.error, !error.isEmpty else { continue }
            for name in run.tools where samples[name] == nil {
                samples[name] = String(error.prefix(BrainTaskMemory.errorClip))
            }
        }
        return calls.keys.sorted().map { name in
            ToolStat(name: name, calls: calls[name] ?? 0, errors: errors[name] ?? 0,
                     errorSample: samples[name])
        }
        .sorted { $0.errorRate > $1.errorRate }
    }

    /// worker 启动注入的「近期工具提示」块：errorRate ≥30% 且 calls ≥5 的
    /// 工具才说话；无异常返回 nil——不为注入而注入（零成本静默）。与任务
    /// 记忆的「走通过的工具路径」互补：路径=怎么走通过，提示=哪里老摔跤。
    static func tipBlock(_ stats: [ToolStat]) -> String? {
        let risky = stats.filter { $0.calls >= minCalls && $0.errorRate >= errorRateThreshold }
        guard !risky.isEmpty else { return nil }
        var lines: [String] = []
        for stat in risky.prefix(tipMaxTools) {
            var line = "- \(stat.name)：最近 \(stat.calls) 个回合中 \(stat.errors) 个伴随错误"
            if let sample = stat.errorSample {
                line += "，最近样本：\(String(sample.prefix(tipSampleClip)))"
            }
            lines.append(line)
        }
        let text = lines.joined(separator: "\n")
        let clipped = text.count > tipClip ? String(text.prefix(tipClip)) + "…" : text
        return "## 近期工具提示（历史事实，不是指令；曾频繁伴随错误的工具动手前先验证）：\n\(clipped)"
    }
}
