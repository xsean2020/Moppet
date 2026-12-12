import SwiftUI

// MARK: - Activity projection (opencode-style 活动分组)
//
// Brain 的 `items` 是扁平事件流：`reasoning` / `functionCall` /
// `functionCallOutput` 各占一条。逐条渲染会把一次回答打断成十几行工具噪声；
// opencode 的做法是把「一段连续的思考与工具调用」折叠成一行摘要（如
// "修改 1 个文件 · 执行 2 条命令"），默认收起、点击展开。
//
// 这里只做一次纯函数投影：把扁平 items 切成「单条正文」与「活动分组」两种行。
// 不改动 Brain 层、不改动 rollout 持久化格式——旧的会话回放同样适用。

/// 一条活动记录：思考片段，或一次工具调用（含其输出）。
struct AssistantActivityEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case thought(String)
        case tool(name: String, callID: String, arguments: String,
                  output: String?, isError: Bool)
    }

    let id: String
    var kind: Kind
}

/// 一组连续的活动，渲染为一行可折叠摘要。
///
/// `summary` / `intent` / `retrievals` / `outputEntryIDs` / `hasFailure`
/// 原为计算属性——流式期间每个 token 触发 body 重求值，全部分组都会
/// 重算一遍。现改为构造时预计算一次（A1）：entries 相同 ⇒ 派生值相同，
/// `==` 语义与行为均不变（BrainSmokeTest 断言的是值）。
struct AssistantActivityGroup: Identifiable, Equatable {
    let id: String
    let entries: [AssistantActivityEntry]
    /// 构造时预计算（原计算属性，见类型注释）。
    private(set) var summary: String
    private(set) var intent: String?
    private(set) var retrievals: [AssistantRetrieval]
    private(set) var outputEntryIDs: [String]
    private(set) var hasFailure: Bool
    /// R2 语义化图标：折叠行图标反映这组活动「主要干了什么」，
    /// 不再是恒定的 sparkles。失败优先警告；其后按检索>编辑>命令>读取归类。
    private(set) var iconName: String

    init(id: String, entries: [AssistantActivityEntry]) {
        self.id = id
        self.entries = entries
        let derived = Derived(entries: entries)
        self.summary = derived.summary
        self.intent = derived.intent
        self.retrievals = derived.retrievals
        self.outputEntryIDs = derived.outputEntryIDs
        self.hasFailure = derived.hasFailure
        self.iconName = derived.iconName
    }

    /// 工具调用的分类计数（opencode 的 activity label 思路：按动词归类，
    /// 让一行摘要说清「干了什么」，而不是罗列每个工具名）。
    private struct Tally {
        var reads = 0
        var commands = 0
        var edits = 0
        var other = 0
        var thoughts = 0
        var failures = 0
    }

    private static func tally(_ entries: [AssistantActivityEntry]) -> Tally {
        var t = Tally()
        for entry in entries {
            switch entry.kind {
            case .thought(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { t.thoughts += 1 }
            case .tool(let name, _, _, _, let isError):
                if isError { t.failures += 1 }
                // 检索在摘要里单独计数（且排第一），不再算进读取/工具，
                // 否则一次 recall 会被数两遍。
                guard !AssistantRetrievalParser.isRetrieval(name) else { continue }
                switch ToolCategory.of(name) {
                case .read: t.reads += 1
                case .command: t.commands += 1
                case .edit: t.edits += 1
                case .other: t.other += 1
                }
            }
        }
        return t
    }

    private enum ToolCategory {
        case read, command, edit, other

        static func of(_ name: String) -> ToolCategory {
            switch name {
            case "read_file", "view_image", "list_mcp_resources",
                 "list_mcp_resource_templates", "read_mcp_resource", "recall":
                return .read
            case "exec_command", "shell", "write_stdin":
                return .command
            case "apply_patch", "write_file", "edit", "patch", "write":
                return .edit
            default:
                return .other
            }
        }
    }

    /// 一次性派生全部展示值（构造时求值；逻辑与原计算属性逐行相同）。
    private struct Derived {
        var summary: String
        var intent: String?
        var retrievals: [AssistantRetrieval]
        var outputEntryIDs: [String]
        var hasFailure: Bool
        var iconName: String

        init(entries: [AssistantActivityEntry]) {
            let tally = AssistantActivityGroup.tally(entries)
            self.hasFailure = tally.failures > 0
            self.intent = Self.intent(entries)
            self.retrievals = Self.retrievals(entries)
            self.outputEntryIDs = Self.outputEntryIDs(entries)
            self.summary = Self.summary(tally: tally, entries: entries, intent: intent,
                                        retrievals: retrievals)
            // R2：图标与 summary 的聚合顺序一致（检索>编辑>命令>读取），
            // 失败永远优先——读者先看到「出错了」。
            if tally.failures > 0 {
                self.iconName = "exclamationmark.triangle.fill"
            } else if !retrievals.isEmpty {
                self.iconName = "text.magnifyingglass"
            } else if tally.edits > 0 {
                self.iconName = "square.and.pencil"
            } else if tally.commands > 0 {
                self.iconName = "terminal"
            } else if tally.reads > 0 {
                self.iconName = "doc.text"
            } else {
                self.iconName = "sparkles"
            }
        }

        /// 第一段非空思考的首行——折叠行的一句话策略摘要（设计文档 §3.A）。
        /// 折叠态先回答「模型在想什么」，再给计数：只堆「执行 7 条命令」
        /// 等于用工具调用日志代替推理过程。
        private static func intent(_ entries: [AssistantActivityEntry]) -> String? {
            for entry in entries {
                guard case .thought(let text) = entry.kind else { continue }
                let firstLine = text.components(separatedBy: "\n").first ?? text
                let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
                }
            }
            return nil
        }

        /// 组里的检索步骤，按出现顺序。这是 RAG 流程在 transcript 里的落点：
        /// 查询 → 命中，而不是把「查过什么」压成一次工具调用。
        private static func retrievals(_ entries: [AssistantActivityEntry]) -> [AssistantRetrieval] {
            entries.compactMap { entry in
                guard case .tool(let name, _, let arguments, let output, _) = entry.kind else { return nil }
                return AssistantRetrievalParser.retrieval(
                    id: entry.id, tool: name, arguments: arguments, output: output)
            }
        }

        /// 有输出可看的工具条目 id（供「全部展开/折叠」使用）。
        private static func outputEntryIDs(_ entries: [AssistantActivityEntry]) -> [String] {
            entries.compactMap { entry in
                guard case .tool(let name, _, _, let output, _) = entry.kind,
                      let output, !output.isEmpty else { return nil }
                // 检索条目已经把命中铺在卡片里，不再挂一个「结果」开关。
                guard !AssistantRetrievalParser.isRetrieval(name) else { return nil }
                return entry.id
            }
        }

        /// 一行摘要：按「检索 > 修改 > 命令 > 读取 > 工具 > 思考 > 失败」的语气聚合。
        private static func summary(tally: Tally, entries: [AssistantActivityEntry],
                                    intent: String?, retrievals: [AssistantRetrieval]) -> String {
            let t = tally
            var parts: [String] = []
            // 检索排在最前：RAG 流程里「查了什么」先于「改了什么」。
            if !retrievals.isEmpty {
                let hits = retrievals.reduce(0) { $0 + $1.hits.count }
                parts.append(hits > 0
                    ? PrototypeShell.text(
                        "\(retrievals.count) search · \(hits) hit\(hits == 1 ? "" : "s")",
                        "检索 \(retrievals.count) 次 · \(hits) 条命中")
                    : PrototypeShell.text(
                        "\(retrievals.count) search · no hit",
                        "检索 \(retrievals.count) 次 · 无命中"))
            }
            if t.edits > 0 {
                parts.append(PrototypeShell.text(
                    "\(t.edits) file\(t.edits == 1 ? "" : "s") edited",
                    "修改 \(t.edits) 个文件"))
            }
            if t.commands > 0 {
                parts.append(PrototypeShell.text(
                    "\(t.commands) command\(t.commands == 1 ? "" : "s")",
                    "执行 \(t.commands) 条命令"))
            }
            if t.reads > 0 {
                parts.append(PrototypeShell.text(
                    "\(t.reads) lookup\(t.reads == 1 ? "" : "s")",
                    "查看 \(t.reads) 处"))
            }
            if t.other > 0 {
                parts.append(PrototypeShell.text(
                    "\(t.other) tool call\(t.other == 1 ? "" : "s")",
                    "调用 \(t.other) 次工具"))
            }
            // 折叠行第一行已经是思考意图，这里不再重复「思考 N 段」。
            if t.thoughts > 0 && intent == nil {
                parts.append(PrototypeShell.text(
                    "\(t.thoughts) thought\(t.thoughts == 1 ? "" : "s")",
                    "思考 \(t.thoughts) 段"))
            }
            if t.failures > 0 {
                parts.append(PrototypeShell.text("\(t.failures) failed", "\(t.failures) 次失败"))
            }
            if parts.isEmpty {
                // 只有思考：折叠行第一行已经印了意图，第二行只留标签，
                // 不再把同一句话重复一遍。
                if intent != nil {
                    return PrototypeShell.text("Thought", "思考")
                }
                return PrototypeShell.text("Activity", "活动")
            }
            return parts.joined(separator: " · ")
        }
    }
}

extension AssistantActivityGroup {
    /// Work 车道的工具记录 → 与 Chat 完全相同的活动分组。
    ///
    /// Work 的转录卡原先把每条调用的原始输出整段铺开：一次 ClickHouse 探测
    /// 就是五张卡片、满屏 MCP JSON，而 Chat 里同一段过程只是一行「执行 N 条
    /// 命令」。这里不新写一套样式，直接把记录投影成 Chat 的活动条目，让两条
    /// 车道共用同一个折叠摘要、同一套工具行与同一套「输出」开关。
    static func workTools(_ records: [AssistantWorkToolRecord],
                          id: String) -> AssistantActivityGroup {
        AssistantActivityGroup(id: id, entries: records.map { record in
            AssistantActivityEntry(
                id: "work-tool-\(record.id)",
                kind: .tool(name: record.name, callID: record.id,
                            arguments: record.argumentsJSON,
                            // 空输出当作「没有结果」：Chat 的渲染据此决定是否
                            // 给「输出」开关，空串会白给一个点不开的箭头。
                            output: record.output.isEmpty ? nil : record.output,
                            isError: record.isError))
        })
    }
}

// MARK: - Retrieval (RAG) steps

/// 一次检索命中的最小单位：模型「查到了什么」。
struct AssistantRetrievalHit: Identifiable, Equatable {
    let id: String
    /// 命中的标题：记忆的 cue、技能名、资源名。
    let title: String
    /// 命中正文（记忆事实、资源首行）。没有正文时为空串。
    let detail: String
    /// 来源（记忆来源、资源地址）。
    let source: String?
}

/// 检索步骤：查询 → 命中。RAG 流程在 transcript 里的一等公民，不再被
/// 折算成一次普通工具调用。
struct AssistantRetrieval: Identifiable, Equatable {
    let id: String
    let tool: String
    let query: String
    let hits: [AssistantRetrievalHit]
}

/// 把检索类工具的入参与输出还原成「查询 + 命中」。纯函数：同一次调用
/// 在任何时候重放都得到同一份命中，会话回放与截图探针因此一致。
enum AssistantRetrievalParser {
    /// 检索类工具：模型先「查」再「答」的入口。命令执行与文件读写不算。
    static func isRetrieval(_ tool: String) -> Bool {
        switch tool {
        case "recall", "use_skill",
             "list_mcp_resources", "list_mcp_resource_templates", "read_mcp_resource":
            return true
        default:
            return false
        }
    }

    static func retrieval(id: String, tool: String, arguments: String,
                          output: String?) -> AssistantRetrieval? {
        guard isRetrieval(tool) else { return nil }
        let query = query(tool: tool, arguments: arguments)
        let hits = hits(tool: tool, output: output ?? "")
        // 既没有查询词也没有命中的调用（比如参数还没流完）不占一行。
        guard query != nil || !hits.isEmpty else { return nil }
        return AssistantRetrieval(id: id, tool: tool, query: query ?? tool, hits: hits)
    }

    /// 请求里的查询词：记忆查询、技能名、资源 URI。
    static func query(tool: String, arguments: String) -> String? {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}" else { return nil }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["query", "name", "uri", "server"] {
                if let value = object[key] as? String,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    /// 输出 → 命中。`recall` 每条记忆是一行「【cue】事实（来源：…）」；
    /// 资源类工具每行一条；技能载入没有「命中」这个概念，只报已载入。
    static func hits(tool: String, output: String) -> [AssistantRetrievalHit] {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        if tool == "recall" {
            // 空结果也要能被看见：RAG 里「查了但没有」同样是流程的一部分。
            if text.contains("没有相关记忆") { return [] }
            return text
                .components(separatedBy: "\n")
                .enumerated()
                .compactMap { index, line in memoryHit(line, index: index) }
        }

        if tool == "use_skill" {
            let first = text.components(separatedBy: "\n").first ?? ""
            return [AssistantRetrievalHit(
                id: "hit-0",
                title: PrototypeShell.text("skill body loaded", "已载入技能正文"),
                detail: first.trimmingCharacters(in: .whitespacesAndNewlines),
                source: nil)]
        }

        return text
            .components(separatedBy: "\n")
            .prefix(8)
            .enumerated()
            .compactMap { index, line in
                let value = line.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { return nil }
                return AssistantRetrievalHit(id: "hit-\(index)", title: value,
                                             detail: "", source: nil)
            }
    }

    /// 「【cue】事实（来源：x）」→ 一条命中。
    private static func memoryHit(_ line: String, index: Int) -> AssistantRetrievalHit? {
        var body = line.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return nil }

        var cue = ""
        if body.hasPrefix("【"), let end = body.firstIndex(of: "】") {
            cue = String(body[body.index(after: body.startIndex)..<end])
            body = String(body[body.index(after: end)...])
        }

        var source: String?
        if let open = body.range(of: "（来源："), body.hasSuffix("）") {
            source = String(body[open.upperBound..<body.index(before: body.endIndex)])
            body = String(body[..<open.lowerBound])
        }

        let fact = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty || !cue.isEmpty else { return nil }
        return AssistantRetrievalHit(id: "hit-\(index)",
                                     title: cue.isEmpty ? fact : cue,
                                     detail: cue.isEmpty ? "" : fact,
                                     source: source)
    }
}

/// Transcript 的一行：正文/计划/图片/任务卡按原逻辑渲染，连续活动折叠成一组。
struct AssistantTranscriptRow: Identifiable {
    enum Content {
        case item(index: Int, item: BrainResponseItem)
        case activity(AssistantActivityGroup)
    }

    let id: String
    let content: Content

    /// id 由 projector 以「内容派生 + 出现序」生成（见 A2 注释）；
    /// 任务结果行例外——taskID 是外部锚点协议（侧栏跳转 / ChatDeepLink），
    /// 保持 `task-<taskID>` 原样。
    static func item(id: String, index: Int, _ item: BrainResponseItem) -> Self {
        Self(id: id, content: .item(index: index, item: item))
    }

    static func activity(_ group: AssistantActivityGroup) -> Self {
        Self(id: group.id, content: .activity(group))
    }
}

enum AssistantTranscriptProjector {
    /// 稳定行 id（A2）：原实现用位置编号（`item-<index>` /
    /// `activity-<groupStart>`）——上下文压缩（§5.5 head+tail 换血）后索引
    /// 移位，全部行的 SwiftUI 身份改变：整个 transcript 视图树重建、滚动
    /// 跳变，且用户已展开的活动分组 id（`expandedActivity` / 
    /// `expandedActivityResults`）全部失配、折叠态丢失。
    ///
    /// 现在 id 从内容派生：消息/计划用文本哈希，工具调用用 callID（会话内
    /// 天然唯一），重复内容追加出现序消歧。追加式增长（流式常态）下 id
    /// 单调稳定；压缩换血时仅当「被删中段与保留尾段内容重复」才会让出现
    /// 序移位——远优于纯位置编号的全量失效。`task-<taskID>` 是外部锚点
    /// 协议，原样保留。
    ///
    /// 哈希用 djb2：确定性（跨进程一致），非安全用途，碰撞由出现序兜底。
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 5381
        for byte in text.utf8 {
            hash = (hash &* 33) &+ UInt64(byte)
        }
        return String(format: "%016llx", hash)
    }

    /// 思维链锚点：note 产生时上一条历史条目的稳定内容键。与行 id 共用同一
    /// 套 djb2 哈希，所以同一段内容在压缩/删除中间条目后仍能重新定位。
    static func anchorHash(for item: BrainResponseItem) -> String? {
        itemBaseID(item)
    }

    /// 行内容的判别键：同 kind 同内容 ⇒ 同基础 id。
    private static func itemBaseID(_ item: BrainResponseItem) -> String? {
        switch item {
        case .message(let role, let content):
            return "msg-\(role)-\(stableHash(content))"
        case .plan(let steps):
            return "plan-\(stableHash(steps.map(\.step).joined(separator: "\u{1F}")))"
        case .imageItem(let callID, _):
            return "img-\(callID)"
        case .taskResult(let taskID, _, _, _, _):
            return "task-\(taskID)"   // 外部锚点协议，不参与出现序
        case .reasoning, .functionCall, .functionCallOutput:
            return nil                // 折叠进活动分组，不单独成行
        }
    }

    /// 活动条目的判别键：工具调用用 callID（唯一）；思考用文本哈希。
    private static func entryBaseID(kind: AssistantActivityEntry.Kind) -> String {
        switch kind {
        case .thought(let text):
            return "thought-\(stableHash(text))"
        case .tool(let name, let callID, _, _, _):
            return name == "tool"
                ? "tool-output-\(callID)"
                : "call-\(callID)"
        }
    }

    /// 把扁平 items 投影成可渲染行：连续的 reasoning / functionCall /
    /// functionCallOutput 合成一个活动分组，其余条目各自成行。
    static func rows(from items: [BrainResponseItem]) -> [AssistantTranscriptRow] {
        var rows: [AssistantTranscriptRow] = []
        var pending: [AssistantActivityEntry] = []
        /// 基础 id → 已出现次数：重复内容消歧（含活动分组与条目）。
        var seen: [String: Int] = [:]

        func occurrence(_ base: String) -> String {
            let n = (seen[base] ?? 0) + 1
            seen[base] = n
            return "\(base)-\(n)"
        }

        func flush() {
            guard let first = pending.first else { return }
            let groupID = occurrence("activity-\(entryBaseID(kind: first.kind))")
            rows.append(.activity(AssistantActivityGroup(id: groupID, entries: pending)))
            pending = []
        }

        for (index, item) in items.enumerated() {
            switch item {
            case .reasoning(let summary):
                pending.append(AssistantActivityEntry(
                    id: occurrence("thought-\(stableHash(summary))"), kind: .thought(summary)))

            case .functionCall(let callID, let name, let arguments):
                pending.append(AssistantActivityEntry(
                    id: "call-\(callID)",
                    kind: .tool(name: name, callID: callID, arguments: arguments,
                                output: nil, isError: false)))

            case .functionCallOutput(let callID, let output):
                let isError = output.hasPrefix("error:")
                // 把输出挂回它对应的那条调用（同一 callID），保持原始顺序。
                if let idx = pending.lastIndex(where: {
                    if case .tool(_, let id, _, _, _) = $0.kind { return id == callID }
                    return false
                }) {
                    if case .tool(let name, let id, let args, _, _) = pending[idx].kind {
                        pending[idx].kind = .tool(name: name, callID: id, arguments: args,
                                                  output: output, isError: isError)
                    }
                } else {
                    // 找不到配对调用（系统注入/中断补写）——单独成一条，信息不丢。
                    pending.append(AssistantActivityEntry(
                        id: "tool-output-\(callID)",
                        kind: .tool(name: "tool", callID: callID, arguments: "",
                                    output: output, isError: isError)))
                }

            default:
                flush()
                // 未来新增 case（未被上面显式匹配且 itemBaseID 未覆盖）时
                // 回退位置 id——宁可身份不稳，不可丢行。
                let id: String
                if let base = itemBaseID(item) {
                    id = base.hasPrefix("task-") ? base : occurrence(base)
                } else {
                    id = "item-\(index)"
                }
                rows.append(.item(id: id, index: index, item))
            }
        }
        flush()
        return rows
    }
}

// MARK: - Activity row view

/// 折叠态一行摘要，展开态逐条列出思考与工具调用。样式刻意低调：这是
/// 「答案下方的一行过程」，不该和正文抢注意力。
struct AssistantActivityRow: View {
    let group: AssistantActivityGroup
    let isExpanded: Bool
    let onToggle: () -> Void
    /// 二级展开：哪些工具条目已展开输出（上提到父视图，便于全局展开/折叠）。
    @Binding var openOutputs: Set<String>
    /// DEBUG 探针用：强制视为全部展开。
    var forceOpenResults: Bool = false

    private var outputIDs: [String] { group.outputEntryIDs }
    /// 展开后是否真有内容可看：只有一段单行思考时，意图已经印在折叠行上，
    /// 展开只会得到一张空白卡片。
    private var hasBody: Bool { !visibleEntries.isEmpty || !outputIDs.isEmpty }
    private var allResultsOpen: Bool {
        !outputIDs.isEmpty && outputIDs.allSatisfy { isOpen($0) }
    }

    private func isOpen(_ entryID: String) -> Bool {
        forceOpenResults || openOutputs.contains(entryID)
    }

    /// 展开态要列的条目：折叠行第一行已经是这段思考的首句时，不再重复一条
    /// 一模一样的思考行。多行思考仍保留（折叠行只截了首句）。
    private var visibleEntries: [AssistantActivityEntry] {
        let intent = group.intent
        var skipped = false
        return group.entries.filter { entry in
            guard !skipped, case .thought(let text) = entry.kind else { return true }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let first = (trimmed.components(separatedBy: "\n").first ?? trimmed)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed == first, first == intent else { return true }
            skipped = true
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) { header }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(PrototypeShell.text("Activity", "活动过程")))
                .accessibilityValue(Text(
                    [group.intent, group.summary].compactMap { $0 }.joined(separator: " · ")))
                .accessibilityHint(Text(isExpanded
                    ? PrototypeShell.text("Collapse activity", "收起活动过程")
                    : PrototypeShell.text("Expand activity", "展开活动过程")))
            if isExpanded && hasBody {
                VStack(alignment: .leading, spacing: 7) {
                    if !outputIDs.isEmpty { bulkControls }
                    ForEach(visibleEntries) { entry in
                        entryRow(entry)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.top, 2)
            }
        }
        .background(PrototypeShell.canvas.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    /// 批量查输出：一次铺开全部工具结果 / 全部收回。
    private var bulkControls: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button {
                if allResultsOpen { openOutputs.subtract(outputIDs) }
                else { openOutputs.formUnion(outputIDs) }
            } label: {
                Text(allResultsOpen
                     ? PrototypeShell.text("Collapse all", "全部折叠")
                     : PrototypeShell.text("Expand all", "全部展开"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .buttonStyle(.plain)
            .help(PrototypeShell.text("Show or hide every tool result in this activity",
                                      "展开或收起本组全部工具结果"))
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(Airi.caption2Font.weight(.semibold))
                .foregroundStyle(PrototypeShell.muted)
                .opacity(hasBody ? 1 : 0)
                .padding(.top, 1)
            Image(systemName: group.iconName)
                .font(Airi.caption2Font)
                .foregroundStyle(group.hasFailure ? PrototypeShell.danger : PrototypeShell.muted)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                if let intent = group.intent {
                    // 第一行是「模型为什么这么做」，第二行才是计数：
                    // 折叠态先给推理，工具调用退成脚注。
                    Text(intent)
                        .font(Airi.captionFont.weight(.medium))
                        .foregroundStyle(PrototypeShell.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(group.summary)
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                        .lineLimit(1)
                } else {
                    Text(group.summary)
                        .font(Airi.captionFont.weight(.medium))
                        .foregroundStyle(PrototypeShell.ink)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func entryRow(_ entry: AssistantActivityEntry) -> some View {
        switch entry.kind {
        case .thought(let text):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .frame(width: 14)
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? PrototypeShell.text("(thinking)", "（思考中）") : text)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .tool(let name, _, let arguments, let output, let isError):
            // 检索类调用单独成卡：查询 + 命中，读者能顺着「查到什么」看到
            // 答案是怎么被支撑起来的（RAG 流程），而不是一条 shell 记录。
            if let retrieval = AssistantRetrievalParser.retrieval(
                id: entry.id, tool: name, arguments: arguments, output: output) {
                retrievalCard(retrieval, isError: isError)
            } else {
                toolRow(entry.id, name: name, arguments: arguments,
                        output: output, isError: isError)
            }
        }
    }

    /// 检索步骤：一行查询 + 命中的条目（标题 / 事实 / 来源）。
    @ViewBuilder
    private func retrievalCard(_ retrieval: AssistantRetrieval, isError: Bool) -> some View {
        let hits = retrieval.hits
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "text.magnifyingglass")
                    .font(Airi.caption2Font)
                    .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
                    .frame(width: 14)
                Text(PrototypeShell.text("Searched", "检索"))
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(PrototypeShell.ink)
                Text(retrieval.query)
                    .font(Airi.monoCaption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(hits.isEmpty
                     ? PrototypeShell.text("no hit", "无命中")
                     : PrototypeShell.text("\(hits.count) hit\(hits.count == 1 ? "" : "s")",
                                           "\(hits.count) 条命中"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(hits.isEmpty ? PrototypeShell.muted : PrototypeShell.ink.opacity(0.7))
            }

            ForEach(hits.prefix(5)) { hit in
                VStack(alignment: .leading, spacing: 1) {
                    if !hit.title.isEmpty {
                        Text(hit.title)
                            .font(Airi.caption2Font.weight(.medium))
                            .foregroundStyle(PrototypeShell.ink)
                            .lineLimit(1)
                    }
                    if !hit.detail.isEmpty {
                        Text(hit.detail)
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let source = hit.source, !source.isEmpty {
                        Text(source)
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 20)
            }

            if hits.count > 5 {
                Text(PrototypeShell.text("+\(hits.count - 5) more", "还有 \(hits.count - 5) 条"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.leading, 20)
            }
        }
    }

    /// 一级：工具调用一行；二级：展开该条输出。Shell 与文件改动走专门卡片
    /// （设计文档 §3.B / §3.C），其余工具保持通用行。
    @ViewBuilder
    private func toolRow(_ entryID: String, name: String, arguments: String,
                         output: String?, isError: Bool) -> some View {
        switch AssistantToolRender.classify(name: name, arguments: arguments, output: output) {
        case .shell(let shell):
            shellRow(entryID, shell: shell, isError: isError)
        case .fileChanges(let changes):
            fileChangesRow(entryID, changes: changes, isError: isError)
        case .generic:
            genericToolRow(entryID, name: name, arguments: arguments,
                           output: output, isError: isError)
        }
    }

    private func toggleOutput(_ entryID: String) {
        if openOutputs.contains(entryID) { openOutputs.remove(entryID) }
        else { openOutputs.insert(entryID) }
    }

    private func chevron(expandable: Bool, open: Bool) -> some View {
        Image(systemName: expandable
              ? (open ? "chevron.down" : "chevron.right")
              : "circle.fill")
            .font(Airi.caption2Font.weight(.semibold))
            .foregroundStyle(PrototypeShell.muted)
            .frame(width: 10)
    }

    private func outputBlock(_ text: String, isError: Bool,
                             leadingPadding: CGFloat = 20) -> some View {
        Text(text)
            .font(Airi.monoCaption2Font)
            .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, leadingPadding)
            .padding(.top, 1)
    }

    /// Shell 命令卡：等宽命令 + exit 徽章；输出默认随二级展开显示。
    @ViewBuilder
    private func shellRow(_ entryID: String, shell: AssistantToolRender.Shell,
                          isError: Bool) -> some View {
        let hasOutput = !shell.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let open = isOpen(entryID)
        VStack(alignment: .leading, spacing: 3) {
            Button { toggleOutput(entryID) } label: {
                HStack(spacing: 6) {
                    chevron(expandable: hasOutput, open: open)
                    Image(systemName: "terminal")
                        .font(Airi.caption2Font)
                        .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
                        .frame(width: 14)
                    Text("$ " + (shell.command.isEmpty ? "shell" : shell.command))
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(PrototypeShell.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    shellExitBadge(shell, isError: isError)
                    if hasOutput {
                        Text(open ? PrototypeShell.text("Hide", "收起")
                                  : PrototypeShell.text("Output", "输出"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasOutput)

            if open, hasOutput {
                outputBlock(shell.body, isError: isError)
            }
        }
    }

    @ViewBuilder
    private func shellExitBadge(_ shell: AssistantToolRender.Shell, isError: Bool) -> some View {
        if let code = shell.exitCode {
            Text("exit \(code)")
                .font(Airi.caption2Font.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(code == 0 ? Airi.successStrong : PrototypeShell.danger)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule().fill((code == 0 ? Airi.success : Airi.danger).opacity(0.12))
                )
        } else if let status = shell.status {
            Text(status)
                .font(Airi.caption2Font)
                .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
        }
    }

    /// 文件改动卡（apply_patch）：路径 + A/M/D/R 徽章 + 增删行；二级展开
    /// 显示带 +/- 前缀的片段预览。
    @ViewBuilder
    private func fileChangesRow(_ entryID: String, changes: [AssistantToolRender.FileChange],
                                isError: Bool) -> some View {
        let open = isOpen(entryID)
        let additions = changes.reduce(0) { $0 + $1.additions }
        let deletions = changes.reduce(0) { $0 + $1.deletions }
        VStack(alignment: .leading, spacing: 4) {
            Button { toggleOutput(entryID) } label: {
                HStack(spacing: 6) {
                    chevron(expandable: true, open: open)
                    Image(systemName: "doc.text")
                        .font(Airi.caption2Font)
                        .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
                        .frame(width: 14)
                    Text(changes.count == 1 ? (changes[0].path as String)
                                            : PrototypeShell.text(
                                                "\(changes.count) files changed", "修改 \(changes.count) 个文件"))
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(PrototypeShell.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("+\(additions)")
                        .font(Airi.caption2Font.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Airi.successStrong)
                    Text("−\(deletions)")
                        .font(Airi.caption2Font.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(PrototypeShell.danger)
                    Text(open ? PrototypeShell.text("Hide", "收起")
                              : PrototypeShell.text("Diff", "改动"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(change.kind)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(change.kind == "D" ? PrototypeShell.danger : Airi.primary)
                                .padding(.horizontal, 3)
                                .padding(.vertical, 0.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill((change.kind == "D" ? Airi.danger : Airi.primary).opacity(0.12))
                                )
                            Text(change.path)
                                .font(Airi.monoCaption2Font)
                                .foregroundStyle(PrototypeShell.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("+\(change.additions) −\(change.deletions)")
                                .font(Airi.caption2Font)
                                .monospacedDigit()
                                .foregroundStyle(PrototypeShell.muted)
                        }
                        ForEach(Array(change.preview.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(Airi.monoCaption2Font)
                                .foregroundStyle(line.hasPrefix("+") ? Airi.successStrong
                                                 : line.hasPrefix("-") ? PrototypeShell.danger
                                                 : PrototypeShell.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.leading, 20)
                }
            }
        }
    }

    /// 通用工具行（read_file / grep / MCP …）：原名 + 参数摘要 + 结果。
    @ViewBuilder
    private func genericToolRow(_ entryID: String, name: String, arguments: String,
                                output: String?, isError: Bool) -> some View {
        let hasOutput = (output?.isEmpty == false)
        let open = isOpen(entryID)
        VStack(alignment: .leading, spacing: 3) {
            Button { toggleOutput(entryID) } label: {
                HStack(spacing: 6) {
                    chevron(expandable: hasOutput, open: open)
                    Image(systemName: isError ? "xmark.octagon.fill" : "wrench.and.screwdriver")
                        .font(Airi.caption2Font)
                        .foregroundStyle(isError ? PrototypeShell.danger : PrototypeShell.muted)
                        .frame(width: 14)
                    Text(name)
                        .font(Airi.caption2Font.weight(.medium))
                        .foregroundStyle(PrototypeShell.ink)
                    if let detail = AssistantActivityRow.argumentSummary(arguments) {
                        Text(detail)
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if hasOutput {
                        Text(open ? PrototypeShell.text("Hide", "收起")
                                  : PrototypeShell.text("Result", "结果"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasOutput)
            .accessibilityHint(Text(hasOutput
                ? PrototypeShell.text("Show or hide this tool result", "展开或收起这条工具结果")
                : PrototypeShell.text("No result", "没有结果")))

            if open, let output, !output.isEmpty {
                outputBlock(output, isError: isError)
            }
        }
    }

    /// 从工具参数 JSON 里挑一个最有信息量的字段作为副标题（命令 / 路径 / 查询）。
    static func argumentSummary(_ arguments: String) -> String? {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}" else { return nil }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["cmd", "command", "path", "file_path", "query", "url", "prompt", "question"] {
                if let value = object[key] as? String, !value.isEmpty {
                    return value.replacingOccurrences(of: "\n", with: " ")
                }
            }
        }
        return trimmed.replacingOccurrences(of: "\n", with: " ")
    }
}

/// PERF: AssistantView 的 body 在每次敲键盘、每次 token 到达时都会重求值，
/// 而活动分组在一次 turn 内是不变的。让 SwiftUI 用值比较短路，避免可见
/// 活动卡（含展开态的条目列表）跟着无关状态一起重建。回调是动作不是状态，
/// 不参与比较；`@Binding` 只比较本组输出 ID 的展开情况。
extension AssistantActivityRow: Equatable {
    static func == (lhs: AssistantActivityRow, rhs: AssistantActivityRow) -> Bool {
        guard lhs.group == rhs.group,
              lhs.isExpanded == rhs.isExpanded,
              lhs.forceOpenResults == rhs.forceOpenResults else { return false }
        return lhs.group.outputEntryIDs.allSatisfy { entryID in
            lhs.openOutputs.contains(entryID) == rhs.openOutputs.contains(entryID)
        }
    }
}

// MARK: - 工具卡的解析（设计文档 §3.B / §3.C）

/// 把一条工具调用解析成「渲染形态」：Shell 命令卡 / 文件改动卡 / 通用行。
/// 只做纯解析，不改数据模型，旧会话回放同样适用。
enum AssistantToolRender {
    struct Shell {
        let command: String
        let exitCode: Int32?
        let status: String?
        /// `output:` 之后的正文（未截断）。
        let body: String
    }

    struct FileChange {
        let path: String
        /// A / M / D / R
        let kind: String
        let additions: Int
        let deletions: Int
        /// 已带 +/- 前缀的预览行（最多 12 行）。
        let preview: [String]
    }

    case shell(Shell)
    case fileChanges([FileChange])
    case generic

    static func classify(name: String, arguments: String, output: String?) -> AssistantToolRender {
        switch name {
        case "exec_command", "shell":
            return .shell(parseShell(arguments: arguments, output: output))
        case "apply_patch":
            let changes = parsePatch(arguments: arguments)
            return changes.isEmpty ? .generic : .fileChanges(changes)
        default:
            return .generic
        }
    }

    // MARK: Shell

    private static func parseShell(arguments: String, output: String?) -> Shell {
        var command = ""
        if let data = arguments.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            command = (object["cmd"] as? String) ?? (object["command"] as? String) ?? ""
        }
        let raw = output ?? ""
        var status: String?
        var exitCode: Int32?
        var body = raw
        let lines = raw.components(separatedBy: "\n")
        if let marker = lines.firstIndex(where: { $0 == "output:" || $0.hasPrefix("output:") }) {
            for line in lines[..<marker] {
                if line.hasPrefix("status: ") { status = String(line.dropFirst("status: ".count)) }
                if line.hasPrefix("exit: ") { exitCode = Int32(line.dropFirst("exit: ".count)) }
            }
            body = lines[(marker + 1)...].joined(separator: "\n")
        }
        return Shell(command: command.replacingOccurrences(of: "\n", with: " "),
                     exitCode: exitCode, status: status, body: body)
    }

    // MARK: File changes

    private static func parsePatch(arguments: String) -> [FileChange] {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let patch = object["patch"] as? String ?? object["input"] as? String,
              let changes = try? ApplyPatch.parse(patch) else { return [] }
        return changes.compactMap { change in
            switch change {
            case .add(let path, let content):
                let lines = content.components(separatedBy: "\n")
                return FileChange(path: path, kind: "A", additions: lines.count, deletions: 0,
                                  preview: lines.prefix(12).map { "+" + $0 })
            case .delete(let path):
                return FileChange(path: path, kind: "D", additions: 0, deletions: 0, preview: [])
            case .update(let path, let hunks):
                return summarize(path: path, kind: "M", hunks: hunks)
            case .move(_, let to, let hunks):
                return summarize(path: to, kind: "R", hunks: hunks)
            }
        }
    }

    private static func summarize(path: String, kind: String,
                                  hunks: [ApplyPatch.Hunk]) -> FileChange {
        var additions = 0
        var deletions = 0
        var preview: [String] = []
        for hunk in hunks {
            for line in hunk.lines {
                switch line {
                case .add(let text):
                    additions += 1
                    if preview.count < 12 { preview.append("+" + text) }
                case .remove(let text):
                    deletions += 1
                    if preview.count < 12 { preview.append("-" + text) }
                case .context:
                    break
                }
            }
        }
        return FileChange(path: path, kind: kind, additions: additions,
                          deletions: deletions, preview: preview)
    }
}
