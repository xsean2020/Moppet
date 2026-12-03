import SwiftUI
import AppKit

/// 任务记录页（Insights 组，与 History 并列）。
///
/// 定位：**会话是主角，任务只是会话里的锚点**。本页按会话分组列出账本里的
/// 全部提问记录（成功/失败/取消/中断/丢弃都查得到），点任意一条就打开聊天
/// 窗口并滚到该会话中对应结果卡的位置——不做「任务为中心的第二个导航」。
struct TaskRecordsView: View {
    var onClose: (() -> Void)?

    @State private var ledger = TaskLedger.shared
    @State private var sessionTitles: [String: String] = [:]
    @State private var onlyUnfinished = false
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: PrototypeShell.text("Task Records", "任务记录"),
                       subtitle: PrototypeShell.text(
                        "Every question the assistant ran, grouped by the chat it belongs to",
                        "助手处理过的每条提问，按所属会话分组"),
                       onBack: onClose)
            Divider().overlay(Airi.neutral200.opacity(0.5))
            content
        }
        .task { loadSessionTitles() }
    }

    // MARK: - Data

    private var visibleRecords: [TaskRecord] {
        let all = ledger.records
        return onlyUnfinished ? all.filter { !$0.acknowledged && $0.outcome != "completed" } : all
    }

    /// 按会话分组，组内保持账本的新→旧顺序；组之间按首条记录时间排序。
    private var groups: [(id: String, records: [TaskRecord])] {
        var order: [String] = []
        var buckets: [String: [TaskRecord]] = [:]
        for record in visibleRecords {
            if buckets[record.sessionID] == nil {
                buckets[record.sessionID] = []
                order.append(record.sessionID)
            }
            buckets[record.sessionID]?.append(record)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    private var unfinishedCount: Int {
        ledger.records.filter { !$0.acknowledged && $0.outcome != "completed" }.count
    }

    // MARK: - Layout

    @ViewBuilder
    private var content: some View {
        if ledger.records.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Airi.space3) {
                    summaryBar
                    ForEach(groups, id: \.id) { group in
                        sessionSection(group.id, records: group.records)
                    }
                }
                .padding(Airi.space4)
                .frame(maxWidth: 780)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var summaryBar: some View {
        HStack(spacing: Airi.space2) {
            Text("\(ledger.records.count) " + PrototypeShell.text("records", "条记录"))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
            if unfinishedCount > 0 {
                Text("· \(unfinishedCount) " + PrototypeShell.text("unfinished", "条未完成"))
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(Airi.warningStrong)
            }
            Spacer(minLength: 0)
            Button {
                onlyUnfinished.toggle()
            } label: {
                Label(PrototypeShell.text("Unfinished only", "只看未完成"),
                      systemImage: onlyUnfinished ? "line.3.horizontal.decrease.circle.fill"
                                                  : "line.3.horizontal.decrease.circle")
                    .font(Airi.captionFont)
                    .foregroundStyle(onlyUnfinished ? Airi.primary : Airi.neutral500)
            }
            .buttonStyle(.plain)
            .help(PrototypeShell.text("Hide completed tasks", "隐藏已完成的任务"))
        }
    }

    private func sessionSection(_ sessionID: String, records: [TaskRecord]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.primary)
                Text(sessionTitle(sessionID))
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(Airi.neutral900)
                    .lineLimit(1)
                Text("\(records.count)")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                Spacer(minLength: 0)
                Button {
                    // 会话级入口：跳到该会话末尾（无特定任务锚点时）。
                    openSession(sessionID)
                } label: {
                    Text(PrototypeShell.text("Open chat", "打开会话"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)

            VStack(spacing: 3) {
                ForEach(records) { record in
                    recordRow(record)
                }
            }
        }
        .padding(.bottom, 4)
        .background(PrototypeShell.surface.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Airi.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func recordRow(_ record: TaskRecord) -> some View {
        let isExpanded = expanded.contains(record.id)
        return Button {
            open(record)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: statusSymbol(record))
                    .font(.system(size: 11))
                    .foregroundStyle(statusColor(record))
                    .frame(width: 14)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(record.title.isEmpty
                             ? PrototypeShell.text("(image message)", "（图片消息）")
                             : record.title)
                            .font(Airi.captionFont.weight(.medium))
                            .foregroundStyle(Airi.neutral800)
                            .lineLimit(1)
                        laneBadge(record)
                        Spacer(minLength: 0)
                        Text(L10n.relativeDate(record.endedAt ?? record.submittedAt))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                            .monospacedDigit()
                    }
                    if let summary = record.summaryClip, !summary.isEmpty {
                        Text(summary)
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                            .lineLimit(isExpanded ? nil : 2)
                    }
                    HStack(spacing: 6) {
                        Text(outcomeLabel(record))
                            .font(Airi.caption2Font)
                            .foregroundStyle(statusColor(record))
                        if let reason = record.reason, !reason.isEmpty {
                            Text("· " + reasonLabel(reason))
                                .font(Airi.caption2Font)
                                .foregroundStyle(Airi.neutral500)
                        }
                        Spacer(minLength: 0)
                        Text(PrototypeShell.text("Jump to result", "跳到结果"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.primary)
                        Image(systemName: "arrow.down.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Airi.primary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(PrototypeShell.text("Open this chat at the task's result",
                                  "打开该会话并定位到此任务的结果"))
        .accessibilityLabel(Text(record.title))
        .accessibilityHint(Text(PrototypeShell.text(
            "Opens the chat and scrolls to this task", "打开聊天并滚动到此任务")))
        .onHover { hovering in
            // 悬停即可展开长摘要，不必先点开（点行是跳转）。
            if hovering { expanded.insert(record.id) } else { expanded.remove(record.id) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Airi.space3) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(PrototypeShell.text("No task records yet", "还没有任务记录"))
                .font(Airi.emphasisFont)
            Text(PrototypeShell.text(
                "Questions you ask in chat and the work the assistant does will show up here, grouped by chat.",
                "你在聊天里提出的问题与助手执行的工作会按会话分组显示在这里。"))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Airi.space4)
    }

    // MARK: - Actions

    private func open(_ record: TaskRecord) {
        ChatDeepLink.request(anchor: ChatDeepLink.taskAnchor(record.id),
                             sessionID: record.sessionID)
        WindowRouter.shared.showChat()
    }

    private func openSession(_ sessionID: String) {
        ChatDeepLink.request(anchor: "brain-bottom", sessionID: sessionID)
        WindowRouter.shared.showChat()
    }

    private func loadSessionTitles() {
        let ids = Set(ledger.records.map(\.sessionID))
        var titles: [String: String] = [:]
        for id in ids {
            titles[id] = BrainRollout.titleForSession(sessionID: id)
                ?? PrototypeShell.text("Chat \(id.prefix(8))", "会话 \(id.prefix(8))")
        }
        sessionTitles = titles
    }

    private func sessionTitle(_ sessionID: String) -> String {
        if let cached = sessionTitles[sessionID] { return cached }
        // 缓存由 .task 预热；未命中时同步读一次，避免首帧（尤其离屏渲染）
        // 先闪出 ID 片段再跳成标题。
        return BrainRollout.titleForSession(sessionID: sessionID)
            ?? PrototypeShell.text("Chat \(sessionID.prefix(8))", "会话 \(sessionID.prefix(8))")
    }

}

#if DEBUG
extension TaskRecordsView {
    /// 隔离存储里种子会话 + 账本记录，供 `--probe-render tasks` 截图。
    /// 只写临时目录（prepareIsolatedStores 已把 GrowthPaths/BrainRollout 指过去）。
    @MainActor
    static func debugSeed(in root: URL) {
        let sessions: [(id: String, title: String, ago: TimeInterval)] = [
            ("seed-task-session-a", "检查网关鉴权与超时配置", 3600),
            ("seed-task-session-b", "为设置页补充键盘导航", 86_400),
        ]
        for session in sessions {
            let writer = BrainRollout.Writer(meta: BrainRollout.SessionMeta(
                id: session.id,
                timestamp: Date().addingTimeInterval(-session.ago),
                cwd: "/Users/example/project",
                originator: "task-records-probe",
                cliVersion: "probe",
                instructions: nil))
            writer.append(item: .message(role: "user", content: session.title))
            writer.append(item: .message(role: "assistant", content: "已处理。"))
        }

        func seed(_ id: String, _ sessionID: String, _ title: String, _ lane: String,
                  stage: String, outcome: String?, reason: String?, summary: String?,
                  minutesAgo: Double) {
            TaskLedger.shared.submit(
                id: id, sessionID: sessionID, lane: lane, title: title,
                prompt: title, hasImages: false, stage: stage,
                submittedAt: Date().addingTimeInterval(-minutesAgo * 60))
            if outcome != nil || stage != "running" {
                TaskLedger.shared.update(id: id, stage: stage, outcome: outcome,
                                         reason: reason, summary: summary)
            }
        }

        seed("task-seed-a1", "seed-task-session-a", "检查鉴权中间件是否放行 OPTIONS",
             "task", stage: "ended", outcome: "completed", reason: nil,
             summary: "发现 OPTIONS 预检被中间件拦截，已在 router.go 放行并补了回归测试。",
             minutesAgo: 12)
        seed("task-seed-a2", "seed-task-session-a", "把超时从 5s 调到 3s 并跑测试",
             "task", stage: "ended", outcome: "failed", reason: nil,
             summary: "go test ./... 有两个集成用例依赖 5s 超时，调整后失败。",
             minutesAgo: 34)
        seed("task-seed-a3", "seed-task-session-a", "顺便补一个 nil 判空（排队追问）",
             "person", stage: "ended", outcome: "dropped", reason: "session-switch",
             summary: nil, minutesAgo: 40)
        seed("task-seed-b1", "seed-task-session-b", "给设置页加上 ⌘↑/⌘↓ 切换",
             "task", stage: "ended", outcome: "completed", reason: nil,
             summary: "已用键盘快捷键覆盖设置分区切换。", minutesAgo: 60 * 26)
    }
}
#endif

extension TaskRecordsView {
    // MARK: - Labels

    private func laneBadge(_ record: TaskRecord) -> some View {
        Text(record.lane == "person"
             ? PrototypeShell.text("Follow-up", "追问")
             : PrototypeShell.text("Task", "任务"))
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(Airi.neutral500)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(Airi.neutral100))
    }

    private func statusSymbol(_ record: TaskRecord) -> String {
        if record.isLive { return "arrow.triangle.2.circlepath" }
        switch record.outcome {
        case "completed": return "checkmark.circle.fill"
        case "failed": return "xmark.octagon.fill"
        case "cancelled": return "stop.circle.fill"
        case "interrupted": return "exclamationmark.triangle.fill"
        case "dropped": return "tray.and.arrow.down.fill"
        default: return "circle"
        }
    }

    private func statusColor(_ record: TaskRecord) -> Color {
        if record.isLive { return Airi.primary }
        switch record.outcome {
        case "completed": return Airi.success
        case "failed": return Airi.danger
        case "cancelled", "interrupted", "dropped": return Airi.warning
        default: return Airi.neutral500
        }
    }

    private func outcomeLabel(_ record: TaskRecord) -> String {
        if record.isLive {
            return PrototypeShell.text("Running", "进行中")
        }
        switch record.outcome {
        case "completed": return PrototypeShell.text("Completed", "已完成")
        case "failed": return PrototypeShell.text("Failed", "失败")
        case "cancelled": return PrototypeShell.text("Cancelled", "已取消")
        case "interrupted": return PrototypeShell.text("Interrupted", "已中断")
        case "dropped": return PrototypeShell.text("Dropped", "已丢弃")
        case "delivered": return PrototypeShell.text("Delivered", "已送达")
        default: return record.outcome ?? PrototypeShell.text("Recorded", "已记录")
        }
    }

    private func reasonLabel(_ reason: String) -> String {
        switch reason {
        case "relaunch": return PrototypeShell.text("app quit / relaunch", "应用退出/重启")
        case "session-switch": return PrototypeShell.text("chat switched", "切换会话")
        case "session-deleted": return PrototypeShell.text("chat deleted", "会话已删除")
        case "app-close": return PrototypeShell.text("window closed", "窗口关闭")
        case "user-stop": return PrototypeShell.text("stopped by you", "你已停止")
        case "user-recalled": return PrototypeShell.text("recalled by you", "你已撤回")
        case "dependency-cancelled": return PrototypeShell.text("prerequisite stopped", "前置任务已停止")
        case "analyzer-timeout": return PrototypeShell.text("analyzer timed out", "分析超时")
        case "with-data": return PrototypeShell.text("with attachments", "含附件")
        default: return reason
        }
    }
}