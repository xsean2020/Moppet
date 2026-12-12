import SwiftUI

/// Session controls share the selected task; popovers contain summaries, not transcripts.
struct WorkCapsuleHeader<Actions: View>: View {
    let summary: WorkCapsuleSummary
    let tasks: [AssistantWorkspaceStore.WorkTask]
    var awaitingTaskIDs: Set<String> = []
    @ViewBuilder let actions: (AssistantWorkspaceStore.WorkTask) -> Actions
    let onSelect: (AssistantWorkspaceStore.WorkTask) -> Void
    let onShowDetails: (AssistantWorkspaceStore.WorkTask) -> Void
    let onShowChanges: (AssistantWorkspaceStore.WorkTask) -> Void
    let onShowDirectory: () -> Void

    @State private var progressPresented = false
    @State private var changesPresented = false
    @State private var tasksPresented = false

    private var selectedTask: AssistantWorkspaceStore.WorkTask? {
        tasks.first { $0.id == summary.focusTaskID }
    }

    var body: some View {
        WorkCapsuleFlow(spacing: 8) {
            if let task = selectedTask {
                Button { progressPresented.toggle() } label: {
                    pill(progressLabel(task), icon: "checklist", tint: task.status == .success ? Airi.success : Airi.primary)
                }
                .help(PrototypeShell.text("View task progress", "查看任务进度"))
                .popover(isPresented: $progressPresented, arrowEdge: .top) {
                    WorkProgressPanel(task: task, actions: actions) {
                        progressPresented = false
                        onShowDetails(task)
                    }
                }

                Button { changesPresented.toggle() } label: {
                    pill(changeLabel(task), icon: "doc.badge.gearshape", tint: PrototypeShell.muted)
                }
                .help(PrototypeShell.text("View recorded file changes", "查看已记录的文件变更"))
                .popover(isPresented: $changesPresented, arrowEdge: .top) {
                    changesPanel(task)
                }
            }

            Button { tasksPresented.toggle() } label: {
                pill(taskLabel, icon: summary.awaitingUser > 0 ? "exclamationmark.circle" : "square.stack.3d.up",
                     tint: summary.awaitingUser > 0 || summary.failed > 0 ? Airi.warning : Airi.primary)
            }
            .help(PrototypeShell.text("View session tasks", "查看会话任务"))
            .popover(isPresented: $tasksPresented, arrowEdge: .top) {
                tasksPanel
            }
        }
        .buttonStyle(WorkCapsuleButtonStyle())
    }

    private var taskLabel: String {
        if summary.awaitingUser > 0 {
            return PrototypeShell.text("Needs attention \(summary.awaitingUser)", "待处理 \(summary.awaitingUser)")
        }
        let active = summary.running + summary.queued + summary.paused
        if active > 0 { return PrototypeShell.text("Active \(active)", "活跃中 \(active)") }
        return PrototypeShell.text("\(summary.total) tasks", "\(summary.total) 个任务")
    }

    private func progressLabel(_ task: AssistantWorkspaceStore.WorkTask) -> String {
        guard !task.steps.isEmpty else { return task.status.label }
        let count = "\(WorkCapsulePresentation.completedSteps(task))/\(task.steps.count)"
        return "\(task.status.label) \(count)"
    }

    private func changeLabel(_ task: AssistantWorkspaceStore.WorkTask) -> String {
        let count = task.changedFiles.count
        if WorkCapsulePresentation.snapshotIsComplete(task) {
            return PrototypeShell.text("\(count) files changed", "\(count) 个文件变更")
        }
        return count > 0
            ? PrototypeShell.text("\(count) recorded changes", "已记录 \(count) 个变更")
            : PrototypeShell.text("File changes", "文件变更")
    }

    private func pill(_ title: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(title).foregroundStyle(PrototypeShell.ink)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PrototypeShell.muted)
        }
        .font(Airi.captionFont.weight(.medium).monospacedDigit())
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .fixedSize()
        .contentShape(Capsule())
    }

    private func changesPanel(_ task: AssistantWorkspaceStore.WorkTask) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("File changes", "文件变更"))
                .font(.system(size: 14, weight: .semibold))
            if !WorkCapsulePresentation.snapshotIsComplete(task) {
                Text(task.changeSnapshotNote ?? PrototypeShell.text(
                    "The snapshot is incomplete. Only recorded changes are listed.",
                    "文件快照尚不完整，以下仅展示已记录的变更。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if task.changedFiles.isEmpty {
                Text(PrototypeShell.text("No recorded file changes", "暂无已记录的文件变更"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(task.changedFiles.indices, id: \.self) { index in
                            Button {
                                changesPresented = false
                                onShowChanges(task)
                            } label: {
                                Label(task.changedFiles[index].path, systemImage: "doc.text")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(PrototypeShell.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button(PrototypeShell.text("View changes", "查看变更详情")) {
                changesPresented = false
                onShowChanges(task)
            }
            .buttonStyle(.link)
        }
        .padding(16)
        .frame(width: 400, alignment: .leading)
        .foregroundStyle(PrototypeShell.ink)
    }

    private var tasksPanel: some View {
        let ordered = WorkCapsuleReducer.orderedTasks(tasks, awaitingTaskIDs: awaitingTaskIDs)
        let active = ordered.filter { !WorkCapsuleReducer.isTerminal($0.status) || WorkCapsulePresentation.needsAttention($0, awaitingTaskIDs: awaitingTaskIDs) }
        let visible = Array((active.isEmpty ? Array(ordered.reversed()) : active).prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(PrototypeShell.text("Session tasks", "会话任务"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(taskLabel).font(Airi.captionFont).foregroundStyle(PrototypeShell.muted)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(visible) { task in
                        WorkTaskSummaryRow(task: task, selected: task.id == summary.focusTaskID,
                                           awaiting: WorkCapsulePresentation.needsAttention(task, awaitingTaskIDs: awaitingTaskIDs),
                                           actions: actions, onSelect: { onSelect(task) }, onShowDetails: {
                            tasksPresented = false
                            onShowDetails(task)
                        })
                    }
                }
            }
            .frame(maxHeight: 330)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            Button {
                tasksPresented = false
                onShowDirectory()
            } label: {
                HStack {
                    Text(PrototypeShell.text("All tasks · \(summary.total)", "全部任务 · \(summary.total)"))
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .font(Airi.captionFont.weight(.medium))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Airi.primary)
        }
        .padding(16)
        .frame(width: 400)
        .foregroundStyle(PrototypeShell.ink)
    }
}

struct WorkProgressPanel<Actions: View>: View {
    let task: AssistantWorkspaceStore.WorkTask
    @ViewBuilder let actions: (AssistantWorkspaceStore.WorkTask) -> Actions
    let onShowDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(PrototypeShell.text("Task progress", "任务进度"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(WorkCapsulePresentation.completedSteps(task))/\(task.steps.count)")
                    .font(Airi.captionFont.monospacedDigit())
                    .foregroundStyle(PrototypeShell.muted)
            }
            Text(task.title)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .fixedSize(horizontal: false, vertical: true)
            if task.steps.isEmpty {
                Text(task.status.label)
                    .font(Airi.captionFont)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(task.steps) { step in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: glyph(step.status))
                                    .foregroundStyle(step.status == .success ? Airi.success : step.status == .running ? Airi.primary : PrototypeShell.muted)
                                    .frame(width: 16, height: 18)
                                    .accessibilityLabel(step.status.label)
                                Text(step.label)
                                    .font(.system(size: 13, weight: step.status == .running ? .semibold : .regular))
                                    .foregroundStyle(step.status == .pending ? PrototypeShell.muted : PrototypeShell.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(PrototypeShell.text("View details", "查看详情"), action: onShowDetails)
                    .buttonStyle(.link)
                Spacer()
                actions(task)
            }
        }
        .padding(16)
        .frame(width: 400, alignment: .leading)
        .foregroundStyle(PrototypeShell.ink)
    }

    private func glyph(_ status: AssistantWorkspaceStore.StepStatus) -> String {
        switch status {
        case .success: "checkmark.circle.fill"
        case .running: "arrow.right.circle.fill"
        case .failed: "exclamationmark.circle"
        case .cancelled: "xmark.circle"
        case .paused: "pause.circle"
        case .pending: "circle"
        }
    }
}

struct WorkTaskDirectory<Actions: View>: View {
    let tasks: [AssistantWorkspaceStore.WorkTask]
    let selectedTaskID: String?
    let awaitingTaskIDs: Set<String>
    @ViewBuilder let actions: (AssistantWorkspaceStore.WorkTask) -> Actions
    let onSelect: (AssistantWorkspaceStore.WorkTask) -> Void
    let onShowDetails: (AssistantWorkspaceStore.WorkTask) -> Void

    var body: some View {
        let ordered = WorkCapsuleReducer.orderedTasks(tasks, awaitingTaskIDs: awaitingTaskIDs)
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<3) { group in
                let members = ordered.filter { WorkCapsulePresentation.group($0, awaitingTaskIDs: awaitingTaskIDs) == group }
                if !members.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(groupTitle(group)) · \(members.count)")
                            .font(Airi.captionFont.weight(.semibold))
                            .foregroundStyle(PrototypeShell.muted)
                        ForEach(members) { task in
                            WorkTaskSummaryRow(task: task, selected: task.id == selectedTaskID,
                                               awaiting: WorkCapsulePresentation.needsAttention(task, awaitingTaskIDs: awaitingTaskIDs),
                                               actions: actions, onSelect: { onSelect(task) },
                                               onShowDetails: { onShowDetails(task) })
                        }
                    }
                }
            }
            if tasks.isEmpty {
                Text(PrototypeShell.text("No tasks in this session", "此会话暂无任务"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupTitle(_ group: Int) -> String {
        switch group {
        case 0: PrototypeShell.text("Needs attention", "需要处理")
        case 1: PrototypeShell.text("In progress", "进行中")
        default: PrototypeShell.text("Finished", "已结束")
        }
    }
}

private struct WorkTaskSummaryRow<Actions: View>: View {
    let task: AssistantWorkspaceStore.WorkTask
    let selected: Bool
    let awaiting: Bool
    @ViewBuilder let actions: (AssistantWorkspaceStore.WorkTask) -> Actions
    let onSelect: () -> Void
    let onShowDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: selected ? "record.circle" : "circle")
                            .foregroundStyle(selected ? Airi.primary : PrototypeShell.muted)
                        Text(task.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PrototypeShell.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(awaiting && !WorkCapsuleReducer.isTerminal(task.status)
                         ? PrototypeShell.text("Needs your attention", "需要你处理") : task.status.label)
                        .font(Airi.caption2Font)
                        .foregroundStyle(awaiting ? Airi.warning : PrototypeShell.muted)
                    let preview = WorkCapsulePresentation.preview(task)
                    if !preview.isEmpty {
                        Text(.init(preview))
                            .font(Airi.captionFont)
                            .foregroundStyle(PrototypeShell.muted)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            HStack {
                Button(PrototypeShell.text("View details", "查看详情"), action: onShowDetails)
                    .buttonStyle(.link)
                Spacer(minLength: 4)
                actions(task)
            }
            .font(Airi.captionFont)
        }
        .padding(12)
        .background(selected ? Airi.primary.opacity(0.08) : PrototypeShell.surface,
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Airi.primary.opacity(0.35) : PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
    }
}

private struct WorkCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered || configuration.isPressed ? Airi.primary.opacity(0.08) : PrototypeShell.surface, in: Capsule())
            .overlay {
                Capsule().strokeBorder(hovered ? Airi.primary.opacity(0.35) : PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

/// Wrap controls without shrinking their labels when the center column narrows.
private struct WorkCapsuleFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in layout.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                  anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), points)
    }
}
