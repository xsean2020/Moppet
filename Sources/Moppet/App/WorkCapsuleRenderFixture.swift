import SwiftUI

/// A standalone, in-memory canvas for the Work capsule components. It does not
/// construct or mutate Assistant stores, projects, or conversations.
@MainActor
struct WorkCapsuleRenderFixture: View {
    let page: String

    private var singleTask: Bool { page == "assistant-capsule-single" }
    private var allDone: Bool { page == "assistant-capsule-ended" }
    private var showProgress: Bool { page != "assistant-capsule-directory" }
    private var showDirectory: Bool { page != "assistant-capsule-progress" }

    private var tasks: [AssistantWorkspaceStore.WorkTask] {
        let fixtures = Self.makeTasks()
        if singleTask { return [fixtures[0]] }
        if allDone {
            return fixtures.map { task in
                var ended = task
                if task.id == "capsule-partial" {
                    ended.status = .partial
                    ended.steps = task.steps.map { step in
                        var endedStep = step
                        if endedStep.status == .running || endedStep.status == .paused {
                            endedStep.status = .pending
                        }
                        return endedStep
                    }
                    ended.stepIndex = ended.steps.firstIndex { $0.status != .success } ?? ended.steps.count
                    ended.response = "任务已部分结束。失败步骤和待执行步骤仍保留，文件快照也仍标记为不完整。"
                } else {
                    ended.status = .success
                    ended.steps = task.steps.map { step in
                        var endedStep = step
                        endedStep.status = .success
                        return endedStep
                    }
                    ended.stepIndex = ended.steps.count
                    ended.response = "任务已完成。所有步骤均已结束，结果与已记录的文件变更可供查看。"
                }
                return ended
            }
        }
        return fixtures
    }

    private var awaitingTaskIDs: Set<String> {
        singleTask || allDone ? [] : ["capsule-running"]
    }

    private var summary: WorkCapsuleSummary {
        WorkCapsuleReducer.summarize(
            tasks: tasks, awaitingTaskIDs: awaitingTaskIDs, focusID: tasks.first?.id)
    }

    private var selectedTask: AssistantWorkspaceStore.WorkTask {
        tasks.first { $0.id == summary.focusTaskID } ?? tasks[0]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Work Capsule · \(page.replacingOccurrences(of: "assistant-capsule-", with: ""))")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(PrototypeShell.ink)
                    Text("独立渲染画布 · 内存演示任务，不连接会话或工作区")
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }

                WorkCapsuleHeader(
                    summary: summary,
                    tasks: tasks,
                    awaitingTaskIDs: awaitingTaskIDs,
                    actions: { task in
                        HStack(spacing: 10) {
                            Button("查看结果") { }
                                .buttonStyle(.link)
                            Button("重试") { }
                                .buttonStyle(.link)
                        }
                        .font(Airi.captionFont)
                        .help(task.title)
                    },
                    onSelect: { _ in },
                    onShowDetails: { _ in },
                    onShowChanges: { _ in },
                    onShowDirectory: { })

                if showProgress {
                    sectionTitle("任务进度 / Task progress")
                    WorkProgressPanel(task: selectedTask, actions: { _ in
                        Button("打开工作目录") { }
                            .buttonStyle(.link)
                    }, onShowDetails: { })
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PrototypeShell.surface, in: RoundedRectangle(cornerRadius: 14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                        }
                }

                if showDirectory {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("全部任务 / Task directory")
                        WorkTaskDirectory(
                            tasks: tasks,
                            selectedTaskID: summary.focusTaskID,
                            awaitingTaskIDs: awaitingTaskIDs,
                            actions: { task in
                                Button("查看结果") { }
                                    .buttonStyle(.link)
                                    .help(task.response)
                            },
                            onSelect: { _ in },
                            onShowDetails: { _ in })
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("任务结果 / Response")
                    Text(selectedTask.response)
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(PrototypeShell.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Airi.pageBackground)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Airi.captionFont.weight(.semibold))
            .foregroundStyle(PrototypeShell.muted)
    }

    private static func makeTasks() -> [AssistantWorkspaceStore.WorkTask] {
        typealias Store = AssistantWorkspaceStore
        let longTitle = "修复 Work 胶囊在窄窗口下的任务状态展示，并补充目录排序、结果摘要与不完整文件快照的说明"
        let longStep = "检查会话任务状态与等待用户响应的标记，确认暂停、失败、排队和运行中任务在胶囊与目录中的分组顺序\n同时核对窄窗口自动换行、长中文标题折行，以及多行步骤说明在进度面板中的垂直布局"
        let config = Store.WorkTask.Config(
            sessionID: "capsule-fixture-session", projectID: "capsule-fixture-project",
            model: "offline-fixture", depth: "low", workspaceName: "演示工作区",
            projectName: "Work 胶囊 UI", rootCount: 1)

        func task(id: String, title: String, status: Store.TaskStatus,
                  steps: [Store.Step], response: String,
                  changedFiles: [Store.WorkDiff] = [],
                  baselineComplete: Bool = false, snapshotComplete: Bool = false,
                  snapshotNote: String? = nil) -> Store.WorkTask {
            Store.WorkTask(
                id: id, title: title, prompt: title, status: status,
                steps: steps, stepIndex: steps.count, response: response,
                config: config, snapshotRoots: ["/demo/WorkCapsule"],
                capabilitySnapshot: nil,
                changeBaselineComplete: baselineComplete,
                changeSnapshotComplete: snapshotComplete,
                changeSnapshotNote: snapshotNote,
                changedFiles: changedFiles)
        }

        return [
            task(
                id: "capsule-running", title: longTitle, status: .running,
                steps: [
                    .init(id: "run-read", label: "读取胶囊、任务摘要和目录组件的当前实现", detail: "检查真实组件布局。", status: .success),
                    .init(id: "run-layout", label: longStep, detail: "关注长中文文本换行和混合状态。", status: .running),
                    .init(id: "run-verify", label: "整理窄窗口与宽窗口的静态验收画面", detail: "等待布局调整完成。", status: .pending),
                    .init(id: "run-failed", label: "检查变更快照提示文案", detail: "保留失败状态用于行样式验收。", status: .failed)
                ],
                response: "正在整理胶囊布局。\n\n已确认长标题与多行步骤会由真实组件自然换行；文件快照仍在采集中，当前列表只代表已记录的变更。",
                changedFiles: [
                    .init(path: "Sources/Moppet/Views/Assistant/WorkCapsuleHeader.swift", before: "旧摘要布局", after: "新的胶囊与目录布局"),
                    .init(path: "Sources/Moppet/Views/Assistant/WorkCapsuleSummary.swift", before: "旧状态归类", after: "当前状态摘要")
                ],
                baselineComplete: true, snapshotComplete: false,
                snapshotNote: "文件快照尚未完成；以下只列出目前已记录的变更。"),
            task(
                id: "capsule-paused", title: "等待确认后继续检查多行结果摘要", status: .paused,
                steps: [
                    .init(id: "pause-review", label: "复核待确认状态与暂停提示", detail: "等待用户响应。", status: .paused),
                    .init(id: "pause-next", label: "确认后继续检查长文本排版", detail: "尚未执行。", status: .pending)
                ],
                response: "需要确认后继续。\n\n此响应包含第二行说明，用来观察目录摘要的多行内容。"),
            task(
                id: "capsule-success", title: "完成目录状态与变更摘要检查", status: .success,
                steps: [
                    .init(id: "done-read", label: "检查目录中的已完成任务", detail: "确认完成状态图标。", status: .success),
                    .init(id: "done-response", label: "核对任务结果摘要", detail: "结果已保存。", status: .success)
                ],
                response: "检查完成。\n\n目录按任务状态分组，已完成项目保留可读的结果摘要。",
                changedFiles: [
                    .init(path: "Sources/Moppet/Views/Assistant/AssistantViewWorkspace.swift", before: "旧调用参数", after: "当前调用参数")
                ],
                baselineComplete: true, snapshotComplete: true),
            task(
                id: "capsule-partial", title: "校验失败任务与不完整快照提示", status: .partial,
                steps: [
                    .init(id: "partial-run", label: "执行静态状态样式检查", detail: "演示任务已部分完成。", status: .success),
                    .init(id: "partial-fail", label: "保留失败步骤用于状态对比", detail: "演示失败状态。", status: .failed),
                    .init(id: "partial-next", label: "后续检查等待重试", detail: "尚未执行。", status: .pending)
                ],
                response: "部分完成：有一步检查失败。\n\n已记录的结果和文件变更仍可查看；快照完整性标记保持为未完成。",
                changedFiles: [
                    .init(path: "Sources/Moppet/Views/Assistant/WorkCapsuleSummary.swift", before: "未完成前", after: "当前内容")
                ],
                baselineComplete: false, snapshotComplete: false,
                snapshotNote: "基线与变更快照均未完整捕获；这些条目仅供演示。")
        ]
    }
}
