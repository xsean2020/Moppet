import SwiftUI

/// Assistant 侧栏的会话列表（从巨型 AssistantView 拆出，A5 后续）。
///
/// 输入的全部是可比较的数据 + 回调；唯一被观察的父状态变化（草稿、流式
/// token）不会改变这些数据，因此 `.equatable()` 会让 SwiftUI 直接跳过整
/// 棵列表的 body 求值——这是打字/流式期间侧栏仍被反复构建的根源。
///
/// 行为与拆分前逐项一致：探针 action id、任务开合、批量选择、删除确认、
/// 锚点跳转都保持原样。
struct ChatHistoryPane: View, Equatable {
    let sessions: [ChatSessionStore.SessionInfo]
    let totalSessions: Int
    let currentSessionID: String?
    let isRunning: Bool
    let search: String
    let selectedIDs: Set<String>
    let managing: Bool
    let expandedTaskIDs: Set<String>
    let hairline: Color
    let probe: AssistantNavigationProbe?

    let onSearchChange: (String) -> Void
    let onManage: () -> Void
    let onSelect: (ChatSessionStore.SessionInfo) -> Void
    let onToggleSelect: (String) -> Void
    let onToggleTasks: (String) -> Void
    let onRequestDelete: (ChatSessionStore.SessionInfo) -> Void
    let onJump: (_ anchor: String, _ sessionID: String) -> Void
    let onSelectAll: () -> Void
    let onDone: () -> Void
    let onDeleteSelected: ([String]) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessions == rhs.sessions
            && lhs.totalSessions == rhs.totalSessions
            && lhs.currentSessionID == rhs.currentSessionID
            && lhs.isRunning == rhs.isRunning
            && lhs.search == rhs.search
            && lhs.selectedIDs == rhs.selectedIDs
            && lhs.managing == rhs.managing
            && lhs.expandedTaskIDs == rhs.expandedTaskIDs
        // Callbacks and theme colors are stable for the view's lifetime.
    }

    private var filteredSessions: [ChatSessionStore.SessionInfo] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sessions }
        return sessions.filter { $0.title.localizedStandardContains(query) }
    }

    @ViewBuilder
    private func paneAction<Label: View>(_ id: String, action: @escaping () -> Void,
                                         @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .onAppear { probe?.actions[id] = action }
            #if DEBUG
            .onChange(of: self) { _, _ in probe?.actions[id] = action }
            #endif
            .onDisappear { probe?.actions.removeValue(forKey: id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(PrototypeShell.text("Conversations", "聊天记录"))
                    .font(Airi.footnoteFont.weight(.medium))
                Text("\(totalSessions)")
                    .font(Airi.captionFont.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !managing {
                    paneAction("assistant.history.manage", action: onManage) {
                        Text(PrototypeShell.text("Manage", "管理"))
                            .font(Airi.captionFont.weight(.medium))
                            .foregroundStyle(PrototypeShell.muted)
                            .padding(.horizontal, 6)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .disabled(sessions.isEmpty)
                    .accessibilityLabel(PrototypeShell.text("Manage chat history", "管理聊天记录"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            if !sessions.isEmpty { sessionSearchField }
            if totalSessions > sessions.count {
                Text(PrototypeShell.text("Showing latest \(sessions.count)",
                                         "仅显示最近 \(sessions.count) 条"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    if sessions.isEmpty {
                        Text(PrototypeShell.text("Your conversations appear here", "聊天记录会保存在这里"))
                            .font(Airi.footnoteFont)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else if filteredSessions.isEmpty {
                        Text(PrototypeShell.text("No matching chats", "没有匹配的聊天记录"))
                            .font(Airi.footnoteFont)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                    ForEach(filteredSessions, id: \.id) { info in historyRow(info) }
                }
                .padding(.horizontal, 10)
            }
            if managing { historySelectionFooter }
        }
        .accessibilityIdentifier("assistant.history")
    }

    /// 会话搜索框（opencode 的 recent-session 搜索等价物）：窄栏里只占一行。
    private var sessionSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
            TextField(PrototypeShell.text("Search chats", "搜索聊天记录"),
                      text: Binding(get: { search }, set: onSearchChange))
                .textFieldStyle(.plain)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.ink)
                .accessibilityLabel(Text(PrototypeShell.text("Search chats", "搜索聊天记录")))
            if !search.isEmpty {
                Button { onSearchChange("") } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PrototypeShell.muted)
                }
                .buttonStyle(.plain)
                .help(PrototypeShell.text("Clear search", "清除搜索"))
                .accessibilityLabel(Text(PrototypeShell.text("Clear search", "清除搜索")))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(PrototypeShell.surface,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func historyRow(_ info: ChatSessionStore.SessionInfo) -> some View {
        let checked = selectedIDs.contains(info.id)
        let active = managing ? checked : info.id == currentSessionID
        let running = !managing && info.id == currentSessionID && isRunning
        let attention = TaskLedger.shared.attentionCount(for: info.id)
        let tasks = managing ? [] : TaskLedger.shared.records(for: info.id)
        let tasksExpanded = expandedTaskIDs.contains(info.id)
        return VStack(spacing: 2) {
            HStack(spacing: 0) {
                paneAction("assistant.history.row.\(info.id)", action: {
                    if managing { onToggleSelect(info.id) }
                    else { onSelect(info) }
                }) {
                    HStack(spacing: 8) {
                        if managing {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(checked ? Color.accentColor : Color.clear)
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(checked ? Color.accentColor : PrototypeShell.muted.opacity(0.6), lineWidth: 1)
                                if checked { PrototypeIcon(name: .check, size: 12).foregroundStyle(.white) }
                            }
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                        } else {
                            PrototypeIcon(name: .chat, size: 14)
                                .foregroundStyle(active ? Color.accentColor : PrototypeShell.muted)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title)
                                .font(Airi.captionFont)
                                .foregroundStyle(active ? PrototypeShell.ink : PrototypeShell.muted)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(L10n.relativeDate(info.date))
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                                if attention > 0, !managing {
                                    Text("\(attention)")
                                        .font(Airi.caption2Font.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Airi.danger))
                                        .help(PrototypeShell.text("Unfinished questions in this chat",
                                                                  "此会话有未完成的问题"))
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        if running {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.7)
                                .frame(width: 12, height: 12)
                                .help(PrototypeShell.text("Replying…", "正在回复…"))
                                .accessibilityLabel(Text(PrototypeShell.text("Replying", "正在回复")))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(managing
                    ? PrototypeShell.text("Select chat: \(info.title)", "选择聊天记录：\(info.title)") : info.title)
                .accessibilityValue(managing
                    ? (checked ? PrototypeShell.text("Selected", "已选择") : PrototypeShell.text("Not selected", "未选择")) : "")

                if !tasks.isEmpty, !managing {
                    paneAction("assistant.history.tasks.\(info.id)", action: {
                        // 从当前状态派生，而不是闭包捕获的开合值。
                        onToggleTasks(info.id)
                    }) {
                        HStack(spacing: 2) {
                            Text("\(tasks.count)")
                                .font(Airi.caption2Font.weight(.medium))
                                .monospacedDigit()
                            Image(systemName: tasksExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(PrototypeShell.muted)
                        .frame(minWidth: 22, minHeight: 22)
                        .contentShape(Rectangle())
                    }
                    .help(PrototypeShell.text("Show this chat's tasks", "展开此会话的任务"))
                    .accessibilityLabel(Text(PrototypeShell.text("Tasks in this chat", "此会话的任务")))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(active ? Color.accentColor.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            if tasksExpanded {
                ForEach(tasks) { record in sessionTaskRow(record, sessionID: info.id) }
            }
        }
        .contextMenu {
            if !managing {
                Button(PrototypeShell.text("Delete chat history", "删除聊天记录"), role: .destructive) {
                    onRequestDelete(info)
                }
            }
        }
    }

    private func sessionTaskRow(_ record: TaskRecord, sessionID: String) -> some View {
        Button {
            onJump(ChatDeepLink.taskAnchor(record.id), sessionID)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: Self.taskStatusSymbol(record))
                    .font(.system(size: 10))
                    .foregroundStyle(Self.taskStatusColor(record))
                    .frame(width: 12)
                Text(record.title.isEmpty ? PrototypeShell.text("(image)", "（图片）") : record.title)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(Self.jumpAvailability(record))
                    .font(.caption2)
                    .foregroundStyle(PrototypeShell.muted.opacity(0.7))
            }
            .padding(.leading, 30)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(PrototypeShell.text("Jump to this task's result", "跳到此任务的结果位置"))
        .accessibilityLabel(Text(record.title))
    }

    private static func jumpAvailability(_ record: TaskRecord) -> String {
        switch record.outcome {
        case "completed", "failed", "cancelled": return PrototypeShell.text("view", "查看")
        default: return PrototypeShell.text("open", "打开")
        }
    }

    private static func taskStatusSymbol(_ record: TaskRecord) -> String {
        if record.isLive { return "arrow.triangle.2.circlepath" }
        switch record.outcome {
        case "completed": return "checkmark.circle.fill"
        case "failed": return "xmark.octagon.fill"
        case "cancelled", "interrupted", "dropped": return "exclamationmark.triangle.fill"
        default: return "circle"
        }
    }

    private static func taskStatusColor(_ record: TaskRecord) -> Color {
        if record.isLive { return Airi.primary }
        switch record.outcome {
        case "completed": return Airi.success
        case "failed": return Airi.danger
        case "cancelled", "interrupted", "dropped": return Airi.warning
        default: return PrototypeShell.muted
        }
    }

    private var historySelectionFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                paneAction("assistant.history.all", action: onSelectAll) {
                    Text(selectedIDs.isEmpty
                         ? PrototypeShell.text("Select all", "全选")
                         : PrototypeShell.text("Deselect all", "取消全选"))
                }
                .disabled(sessions.isEmpty)
                .accessibilityLabel(selectedIDs.isEmpty
                    ? PrototypeShell.text("Select all displayed chats", "全选当前显示的聊天记录")
                    : PrototypeShell.text("Deselect all chats", "取消全选聊天记录"))
                Spacer(minLength: 0)
                paneAction("assistant.history.cancel", action: onDone) {
                    Text(PrototypeShell.text("Done", "完成"))
                }
                .accessibilityLabel(PrototypeShell.text("Finish managing history", "完成管理聊天记录"))
            }
            .foregroundStyle(Color.accentColor)
            paneAction("assistant.history.delete", action: {
                let ids = sessions.map(\.id).filter { selectedIDs.contains($0) }
                onDeleteSelected(ids)
            }) {
                HStack(spacing: 6) {
                    PrototypeIcon(name: .trash, size: 13)
                    Text(PrototypeShell.text("Delete \(selectedIDs.count) chats", "删除 \(selectedIDs.count) 条"))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Airi.danger.opacity(selectedIDs.isEmpty ? 0.04 : 0.1),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .foregroundStyle(selectedIDs.isEmpty ? PrototypeShell.muted : Airi.danger)
            .disabled(selectedIDs.isEmpty)
            .accessibilityLabel(PrototypeShell.text("Delete \(selectedIDs.count) selected chats", "删除选中的 \(selectedIDs.count) 条聊天记录"))
        }
        .font(Airi.captionFont)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }
}
