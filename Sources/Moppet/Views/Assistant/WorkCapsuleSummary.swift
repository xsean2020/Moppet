import Foundation

/// Pure presentation values for capsule rows and their expanded details.
/// Task state remains owned by AssistantWorkspaceStore.
enum WorkCapsulePresentation {
    static func needsAttention(_ task: AssistantWorkspaceStore.WorkTask,
                               awaitingTaskIDs: Set<String>) -> Bool {
        switch task.status {
        case .paused, .partial, .interrupted:
            return true
        case .pending, .running:
            return awaitingTaskIDs.contains(task.id)
        case .success, .cancelled:
            return false
        }
    }

    /// Attention first, then active/queued tasks, then ended tasks.
    static func group(_ task: AssistantWorkspaceStore.WorkTask,
                      awaitingTaskIDs: Set<String>) -> Int {
        if needsAttention(task, awaitingTaskIDs: awaitingTaskIDs) { return 0 }
        return WorkCapsuleReducer.isTerminal(task.status) ? 2 : 1
    }

    /// A failed or cancelled step is terminal, but has not completed its work.
    static func completedSteps(_ task: AssistantWorkspaceStore.WorkTask) -> Int {
        task.steps.filter { $0.status == .success }.count
    }

    /// An empty change list is conclusive only when both captures completed.
    static func snapshotIsComplete(_ task: AssistantWorkspaceStore.WorkTask) -> Bool {
        task.changeBaselineComplete && task.changeSnapshotComplete
    }

    static func preview(_ task: AssistantWorkspaceStore.WorkTask) -> String {
        let error = task.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = error.isEmpty ? task.response : error
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text.count > 180 else { return text }
        return String(text.prefix(179)) + "…"
    }
}

/// Pure, UI-free summary of one Work session's tasks. The capsule renders
/// this value instead of rebuilding status ordering and dot state in the view.
struct WorkCapsuleSummary: Equatable {
    enum Mode: Equatable {
        case hidden
        case single
        case multi
        case allDone
    }

    enum DotKind: Equatable {
        case running
        case queued
        case paused
        case attention
        case done
        case cancelled
    }

    struct Dot: Identifiable, Equatable {
        let id: String
        let kind: DotKind
        let isFocus: Bool
    }

    var mode: Mode = .hidden
    var total = 0
    var running = 0
    var queued = 0
    var paused = 0
    /// Approval/question waits plus paused tasks (paused needs the user).
    var awaitingUser = 0
    /// `partial` + `interrupted`.
    var failed = 0
    /// `success` + `cancelled`.
    var finished = 0
    var focusTaskID: String?
    /// At most `WorkCapsuleReducer.maxDots`, priority-ordered.
    var dots: [Dot] = []
    var overflow = 0
    /// All task ids in attention-first display order (running, queued, paused,
    /// finished). The expanded capsule list follows this order.
    var orderedTaskIDs: [String] = []
}

enum WorkCapsuleReducer {
    static let maxDots = 8

    static func summarize(tasks: [AssistantWorkspaceStore.WorkTask],
                          awaitingTaskIDs: Set<String>,
                          focusID: String?) -> WorkCapsuleSummary {
        var summary = WorkCapsuleSummary()
        guard !tasks.isEmpty else { return summary }

        summary.total = tasks.count
        let tasksByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let liveAwaitingTaskIDs = Set(awaitingTaskIDs.filter { id in
            guard let task = tasksByID[id] else { return false }
            return !isTerminal(task.status)
        })
        for task in tasks {
            switch task.status {
            case .running: summary.running += 1
            case .pending: summary.queued += 1
            case .paused: summary.paused += 1
            case .success, .cancelled: summary.finished += 1
            case .partial, .interrupted: summary.failed += 1
            }

            if liveAwaitingTaskIDs.contains(task.id) {
                summary.awaitingUser += 1
            } else if task.status == .paused {
                summary.awaitingUser += 1
            }
        }

        let indexed = Array(tasks.enumerated())
        let ordered = indexed.sorted { lhs, rhs in
            let leftGroup = group(lhs.element, awaiting: liveAwaitingTaskIDs)
            let rightGroup = group(rhs.element, awaiting: liveAwaitingTaskIDs)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            return lhs.offset < rhs.offset
        }.map(\.element)

        summary.orderedTaskIDs = ordered.map(\.id)
        summary.focusTaskID = resolveFocus(tasks: tasks, ordered: ordered,
                                           awaiting: liveAwaitingTaskIDs, focusID: focusID)

        if tasks.count == 1 {
            summary.mode = .single
        } else if tasks.allSatisfy({ isTerminal($0.status) }) {
            summary.mode = .allDone
        } else {
            summary.mode = .multi
        }

        var dotTasks = Array(ordered.prefix(maxDots))
        if let focus = summary.focusTaskID,
           !dotTasks.contains(where: { $0.id == focus }),
           let focusTask = tasks.first(where: { $0.id == focus }) {
            if dotTasks.count == maxDots { dotTasks.removeLast() }
            dotTasks.append(focusTask)
        }
        summary.dots = dotTasks.map { task in
            .init(id: task.id,
                  kind: dotKind(task, awaiting: liveAwaitingTaskIDs),
                  isFocus: task.id == summary.focusTaskID)
        }
        summary.overflow = max(0, tasks.count - summary.dots.count)
        return summary
    }

    /// The expanded list follows the same attention-first order as the dots.
    static func orderedTasks(_ tasks: [AssistantWorkspaceStore.WorkTask],
                             awaitingTaskIDs: Set<String>) -> [AssistantWorkspaceStore.WorkTask] {
        tasks.enumerated().sorted { lhs, rhs in
            let leftGroup = group(lhs.element, awaiting: awaitingTaskIDs)
            let rightGroup = group(rhs.element, awaiting: awaitingTaskIDs)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func isTerminal(_ status: AssistantWorkspaceStore.TaskStatus) -> Bool {
        switch status {
        case .success, .partial, .cancelled, .interrupted: true
        case .pending, .running, .paused: false
        }
    }

    private static func resolveFocus(tasks: [AssistantWorkspaceStore.WorkTask],
                                     ordered: [AssistantWorkspaceStore.WorkTask],
                                     awaiting: Set<String>,
                                     focusID: String?) -> String? {
        if let focusID, tasks.contains(where: { $0.id == focusID }) { return focusID }
        if let attention = ordered.first(where: { isAttention($0, awaiting: awaiting) }) {
            return attention.id
        }
        if let running = ordered.first(where: { $0.status == .running }) {
            return running.id
        }
        return ordered.last?.id
    }

    private static func isAttention(_ task: AssistantWorkspaceStore.WorkTask,
                                    awaiting: Set<String>) -> Bool {
        awaiting.contains(task.id)
            || task.status == .paused
            || task.status == .partial
            || task.status == .interrupted
    }

    private static func group(_ task: AssistantWorkspaceStore.WorkTask,
                              awaiting: Set<String>) -> Int {
        if isAttention(task, awaiting: awaiting) { return 0 }
        switch task.status {
        case .running: return 1
        case .pending: return 2
        case .paused: return 3
        case .success, .cancelled: return 4
        case .partial, .interrupted: return 0
        }
    }

    private static func dotKind(_ task: AssistantWorkspaceStore.WorkTask,
                                awaiting: Set<String>) -> WorkCapsuleSummary.DotKind {
        if awaiting.contains(task.id) { return .attention }
        switch task.status {
        case .running: return .running
        case .pending: return .queued
        case .paused: return .paused
        case .partial, .interrupted: return .attention
        case .success: return .done
        case .cancelled: return .cancelled
        }
    }
}