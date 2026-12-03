import Foundation

/// 请求上下文裁剪：历史里每一条工具输出都原样进 prompt，是 token 消耗的
/// 主因——一次「找配置文件」的 7 次探测会留下 7 段几乎为空的输出，之后
/// 每一轮都要重复付费。这里只做「不丢信息」的压缩：
///
/// 1. 空输出压成一行标记；
/// 2. 与更早结果完全相同的输出折叠成一句；
/// 3. 最近 `recentOutputs` 条保留全文（单条另有上限），更早的只留开头；
/// 4. 工具输出总量设预算，用尽后更早的只留一行标记；
/// 5. 思考与调用参数各有上限，思考是过程而不是结论，不需要全文进请求。
///
/// 纯函数：同样的历史永远得到同样的请求，便于断言与回放。
enum BrainContextWindow {

    // MARK: - Budgets

    /// 保留全文的工具输出条数（从最新往前数）。
    static let recentOutputs = 4
    /// 一条保留全文的输出最多带多少字符。
    static let recentOutputChars = 2_000
    /// 更早的输出只留开头，够模型认出「这条是什么」即可。
    static let olderOutputChars = 240
    /// 所有工具输出的字符预算。
    static let outputBudget = 8_000
    /// 一段思考最多带多少字符。
    static let reasoningChars = 400
    /// 一次工具调用的参数最多带多少字符。参数只是「调过什么」的说明，真正
    /// 的结果在输出里；补丁参数可能很长，留 800 够模型认出这次改动。
    static let callChars = 800

    static let emptyOutput = "(no output)"

    /// 历史压缩里用 `called name(args) id=call_…` 表示工具调用；模型有时
    /// 会把这行**压缩记录**当成正文复述（Work 转录里成段的 `called mcp__…`
    /// 噪音就是这么来的）。真正的回答里不该出现这种格式——入库/投影前过滤。
    static func strippingToolCallEchoes(_ text: String) -> String {
        guard text.contains(" id=call") else { return text }
        let kept = text
            .components(separatedBy: "\n")
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !(trimmed.hasPrefix("called ") && trimmed.contains(" id=call"))
            }
        var out = kept.joined(separator: "\n")
        while out.contains("\n\n\n") {
            out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let duplicateOutput = "(same result as an earlier call)"

    /// 请求里的一条消息。工具调用与工具输出都按 user/assistant 角色投递，
    /// 与原先的投影保持一致（跨厂商恢复会话时模型仍看得懂这段历史）。
    enum Item: Equatable {
        case assistant(String)
        case user(String)
        case image(callID: String, dataURL: String, note: String)
    }

    /// 把历史投影成请求消息：developer 说明在前，其余按原顺序。
    /// `summary` 是模型压缩过的输出（BrainOutputCompactor）：有摘要就用摘要，
    /// 它保留事实且比首尾截断短得多；没有才退回首尾预算。
    static func items(developer: String, history: [BrainResponseItem],
                      summary: (String) -> String? = { _ in nil }) -> [Item] {
        var items: [Item] = []
        if !developer.isEmpty { items.append(.user(developer)) }

        let outputs = outputPlan(history, summary: summary)

        for (index, entry) in history.enumerated() {
            switch entry {
            case .message(let role, let content):
                if role == "assistant" {
                    // 复述的压缩记录行不进请求：模型会越学越像，越像越复述。
                    let cleaned = strippingToolCallEchoes(content)
                    if !cleaned.isEmpty { items.append(.assistant(cleaned)) }
                } else if !content.isEmpty {
                    items.append(.user(content))
                }

            case .functionCall(let callID, let name, let arguments):
                // 用一条 assistant 说明代替原始 tool_call 结构：模型恢复跨
                // 厂商会话时仍知道「调过什么、带什么参数」。
                items.append(.assistant(
                    "called \(name)(\(clamp(arguments, to: callChars))) id=\(callID)"))

            case .functionCallOutput(_, _):
                items.append(.user("tool output: \(outputs[index] ?? emptyOutput)"))

            case .reasoning(let summary):
                if !summary.isEmpty {
                    items.append(.assistant("reasoning: \(clamp(summary, to: reasoningChars))"))
                }

            case .plan:
                break

            case .imageItem(let callID, let dataURL):
                items.append(.image(
                    callID: callID,
                    dataURL: dataURL,
                    note: callID == "user"
                        ? "(the user attached an image)"
                        : "(tool result image for call \(callID))"))

            case .taskResult(_, let title, let status, let summary, _):
                items.append(.user("[task \(status): \(title)]\n\(summary)"))
            }
        }

        return items
    }

    /// 每条工具输出在请求里的样子，按历史下标索引。从最新往前数：最近几条
    /// 留全文，更早的只留开头，预算用尽后压成一行标记。空输出与重复输出不
    /// 占预算，所以先处理。模型压缩过的摘要优先，它不占多少预算却保住了事实。
    static func outputPlan(_ history: [BrainResponseItem],
                           summary: (String) -> String? = { _ in nil }) -> [Int: String] {
        var plan: [Int: String] = [:]
        var seen = Set<String>()
        var recent = 0
        var budget = outputBudget

        for (index, entry) in history.enumerated().reversed() {
            guard case .functionCallOutput(_, let output) = entry else { continue }

            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)

            if text.isEmpty {
                plan[index] = emptyOutput
                continue
            }

            if seen.contains(text) {
                plan[index] = duplicateOutput
                continue
            }
            seen.insert(text)

            // 摘要已经过精度校验（路径/数字/退出码都在），直接用。
            if let compact = summary(text), !compact.isEmpty {
                plan[index] = compact
                budget = max(0, budget - compact.count)
                continue
            }

            if recent < recentOutputs {
                recent += 1
                plan[index] = clamp(text, to: max(0, min(recentOutputChars, budget)))
                budget -= min(text.count, recentOutputChars)
                continue
            }

            guard budget > 0 else {
                plan[index] = "(earlier output omitted: \(text.count) chars)"
                continue
            }

            let limit = min(olderOutputChars, budget)
            plan[index] = clamp(text, to: limit)
            budget -= min(text.count, limit)
        }

        return plan
    }

    /// 超长文本留开头并标出被省略的长度：模型知道「还有内容」就不会把它当
    /// 成全部事实。
    static func clamp(_ text: String, to limit: Int) -> String {
        guard limit > 0 else { return "(omitted: \(text.count) chars)" }
        guard text.count > limit else { return text }
        let head = text.prefix(limit).trimmingCharacters(in: .whitespacesAndNewlines)
        return head + "…(+\(text.count - limit) chars)"
    }
}
