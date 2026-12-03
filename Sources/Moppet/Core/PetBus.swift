import Foundation
import Observation

/// Pet visual state, driven by engine events (airi's stage states analogue).
enum PetState: Equatable {
    case idle
    case thinking
    case talking
    case scanning
    case cleaning
    case celebrating
    case sleeping
    /// Brief "oops" pose after an error announcement (drooped ears/tail);
    /// auto-settles to idle like celebrating does.
    case sad
}

/// Shared event bus: engines post progress here, the desktop pet and the
/// chat window observe it. Keeps Core decoupled from UI.
@Observable
final class PetBus {
    static let shared = PetBus()

    var state: PetState = .idle
    var message = ""
    var messageID = UUID()
    /// Seconds the bubble stays visible after a say(); 0 = keep until replaced.
    var autoHideInterval: TimeInterval = 6
    /// Per-message override consumed by the bubble view (0 = keep until
    /// replaced, e.g. streaming answers). Nil = use `autoHideInterval`.
    var messageHideInterval: TimeInterval?
    /// True between `beginStreamingTurn()` and `endStreamingTurn()`: the
    /// quick bar's answer is streaming into the bubble.
    private(set) var streamingTurnActive = false
    /// True when the user tapped the bubble away while its streaming turn
    /// is still running. Further deltas AND the turn's final result stay
    /// hidden — the answer lives on in the chat window — until something
    /// genuinely new speaks (a regular say() or the next turn). Without
    /// this, every token re-opened a bubble the user had just closed.
    private(set) var streamingDismissed = false
    /// 任务车道聚合摘要当前是否占着气泡（并行任务显示优化）：scheduler 的
    /// 任务事件据此决定「原地更新文本」还是「重新弹出」。任何非任务内容
    /// （普通 say / 流式回合）接管气泡时复位；气泡被隐藏（计时 / 点掉）
    /// 时由 PetView 经 noteBubbleHidden() 复位。
    private(set) var taskSummaryOnBubble = false
    /// 用户点掉过任务摘要：普通任务进度不再重开气泡（聊天窗口的任务条
    /// 才是常驻视图），失败与批次收尾仍各突破一次。
    private var taskSummaryDismissed = false

    /// 任务结果队列（并行任务显示优化）：每个任务完成时入队一条，气泡一次
    /// 只显示一条；多条结果用 next/prev 翻看，避免后到的结果把前一条顶掉。
    struct TaskAnswer: Identifiable, Equatable {
        let id: String          // taskID
        let title: String
        let text: String
        let status: String      // completed / failed / cancelled
    }
    private(set) var taskAnswers: [TaskAnswer] = []
    private(set) var taskAnswerIndex = 0
    /// True when the bubble currently shows a task RESULT (not the aggregate
    /// progress line from announceTask).
    private(set) var showingTaskAnswer = false

    var taskAnswerCount: Int { taskAnswers.count }
    var currentTaskAnswer: TaskAnswer? {
        taskAnswers.indices.contains(taskAnswerIndex) ? taskAnswers[taskAnswerIndex] : nil
    }
    var canGoPreviousTaskAnswer: Bool { taskAnswerIndex > 0 }
    var canGoNextTaskAnswer: Bool { taskAnswerIndex + 1 < taskAnswers.count }
    /// Pending auto-settle for one-shot states (celebration loops forever
    /// otherwise — the completion announcement has nothing downstream to
    /// call settle()). Lock-guarded: `say` is called from task-group threads
    /// AND the main thread; an unguarded Task var is a data race.
    private let settleLock = NSLock()
    private var settleTask: Task<Void, Never>?

    /// The bubble is the quick bar's ONLY surface, so a blank message must
    /// never reach it: an empty card reads as a broken bubble. Callers that
    /// genuinely have nothing to say (model returned no text, error without
    /// detail) get this hint instead.
    static var emptyAnswerHint: String { L("The model returned no text — open the chat window for details.") }

    /// Streaming bubble placeholder, shown from `beginStreamingTurn()` until
    /// the first non-blank delta arrives (a slow first token used to sit as
    /// an empty card).
    static let streamingPlaceholder = "…"

    private static func nonBlank(_ text: String, fallback: String = emptyAnswerHint) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : text
    }

    func say(_ text: String, state: PetState? = nil, hideAfter: TimeInterval? = nil) {
        let body = Self.nonBlank(text)
        applyOnMain {
            self.resetTaskAnswers()
            self.streamingDismissed = false
            self.taskSummaryOnBubble = false   // 非任务内容接管气泡
            self.message = body
            self.messageID = UUID()
            self.messageHideInterval = hideAfter
            if let state { self.state = state }
        }
        if state == .celebrating {
            // Celebrate ~two full loops (hop+spin cycle is 1.6s) then fall
            // back to idle.
            scheduleSettle(after: 3.2)
        } else if state == .sad {
            // Sad is a moment, not a mood: droop, hold, recover.
            scheduleSettle(after: 4.0)
        } else if state != nil {
            // Any new activity cancels a pending celebration settle.
            cancelSettle()
        }
    }

    private func cancelSettle() {
        settleLock.lock()
        let task = settleTask
        settleTask = nil
        settleLock.unlock()
        task?.cancel()
    }

    private func scheduleSettle(after seconds: TimeInterval) {
        cancelSettle()
        settleLock.lock()
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
        settleLock.unlock()
    }

    func setState(_ newState: PetState) {
        applyOnMain { self.state = newState }
    }

    // MARK: Streaming turns (quick bar answer → pet bubble)

    /// Opens a streaming turn: shows the bubble once and keeps it on screen;
    /// the deltas that follow update the text only. The bubble opens with a
    /// placeholder rather than "" — a slow first token (or a turn that never
    /// produces text) must not leave an empty card hanging over the pet.
    func beginStreamingTurn(placeholder: String = PetBus.streamingPlaceholder) {
        let body = Self.nonBlank(placeholder, fallback: PetBus.streamingPlaceholder)
        applyOnMain {
            self.resetTaskAnswers()
            self.streamingTurnActive = true
            self.streamingDismissed = false
            self.taskSummaryOnBubble = false   // 流式回答接管气泡
            self.message = body
            self.messageID = UUID()
            self.messageHideInterval = 0
            self.state = .talking
        }
    }

    /// One streaming delta. Text-only on purpose: the bubble content
    /// updates if visible, but messageID does NOT move — re-announcing
    /// every token would re-open a bubble the user just tapped away.
    /// Whitespace-only deltas are ignored: they would blank the bubble while
    /// keeping it on screen.
    func sayStreaming(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        applyOnMain {
            if let body { self.message = body }
            guard !self.streamingDismissed else { return }
            if self.state != .talking { self.state = .talking }
        }
    }

    /// The user tapped the bubble away mid-turn: everything this turn
    /// still says stays hidden. No-op outside a streaming turn, so the
    /// regular tap-to-dismiss of engine messages is unaffected.
    func dismissStreaming() {
        applyOnMain {
            guard self.streamingTurnActive else { return }
            self.streamingDismissed = true
        }
    }

    /// The streaming turn finished. An undismissed turn presents the final
    /// text like a regular say() (persistent bubble, final pose). A turn
    /// the user dismissed ends silently back at idle — unless `breakThrough`
    /// (errors must be seen even if the answer stream was closed).
    /// A blank `final` (model returned nothing / tool-only turn with no
    /// summary) shows the hint instead of an empty bubble, and never poses
    /// as a celebration.
    func endStreamingTurn(final: String, finalState: PetState = .celebrating,
                          breakThrough: Bool = false) {
        let blank = final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let body = Self.nonBlank(final)
        let pose: PetState = (blank && finalState == .celebrating) ? .idle : finalState
        applyOnMain {
            let dismissed = self.streamingDismissed
            self.streamingTurnActive = false
            self.streamingDismissed = false
            self.taskSummaryOnBubble = false   // 回合结果接管气泡
            guard !dismissed || breakThrough else {
                if self.state == .talking { self.state = .idle }
                return
            }
            self.message = body
            self.messageID = UUID()
            self.messageHideInterval = 0
            self.state = pose
        }
        if pose == .celebrating {
            scheduleSettle(after: 3.2)
        } else if pose == .sad {
            scheduleSettle(after: 4.0)
        }
    }

    // MARK: 任务车道聚合气泡（并行任务显示优化）

    /// 任务事件（启动/完成/失败/取消）统一走这里，替代逐条 say() 抢占气泡：
    /// - 气泡正忙（流式回答中 / 有审批待答）→ 完全不打断，人正在看的内容优先；
    /// - 气泡已在显示任务摘要且非 force → 原地更新文本：messageID 不动，
    ///   不重弹、不重置隐藏计时——一批任务事件只弹一次气泡；
    /// - 用户点掉过摘要 → 普通进度保持安静（聊天窗口的任务条才是常驻
    ///   视图）；force（失败 / 批次收尾）突破一次。
    /// 摘要行由 scheduler 组装（计数 + 最近事件），这里只管呈现纪律。
    func announceTask(_ line: String, state: PetState? = nil, force: Bool = false) {
        let pose = state ?? .scanning
        applyOnMain {
            guard !self.streamingTurnActive, ApprovalCenter.shared.pending == nil else { return }
            // 正在看某条任务结果时，进度行让位——结果不能被后到的运行状态顶掉。
            if self.showingTaskAnswer, !force { return }
            if self.taskSummaryOnBubble, !force {
                self.message = line          // 原地更新：气泡不重弹、计时器不重置
                return
            }
            if self.taskSummaryDismissed, !force { return }
            self.showingTaskAnswer = false
            self.taskSummaryOnBubble = true
            self.taskSummaryDismissed = false
            self.streamingDismissed = false
            self.message = line
            self.messageID = UUID()
            self.messageHideInterval = 6
            self.state = pose
            // settle 开关只在闭包真正落穿（改写了 state）时执行：上面的早退
            // 分支（流式/审批占用、结果气泡在展、摘要已点掉）什么都没动，
            // 照旧 cancelSettle() 会杀掉 showCurrentTaskAnswer/say 刚武装的
            // 庆祝/悲伤 settle，而取消后无人重排——姿势 repeatForever 循环
            // 到下一个状态事件。此刻必在主线程，两把锁保证线程安全。
            switch pose {
            case .celebrating: self.scheduleSettle(after: 3.2)
            case .sad: self.scheduleSettle(after: 4.0)
            default: self.cancelSettle()
            }
        }
    }

    /// 任务完成：结果单独入队，气泡一次显示一条。
    ///
    /// - 已在看某条结果：新结果只追加到队列尾部，不抢走当前阅读位置；
    /// - 气泡空闲/已被点掉：显示刚到的结果——新追加的最新一条，或刚被
    ///   就地更新的那条，`next/prev` 可回看队列里的其他结果。
    func enqueueTaskAnswer(taskID: String, title: String, text: String, status: String) {
        let body = Self.nonBlank(text)
        applyOnMain {
            let wasShowing = self.showingTaskAnswer
            let answer = TaskAnswer(id: taskID, title: title, text: body, status: status)
            if let index = self.taskAnswers.firstIndex(where: { $0.id == taskID }) {
                self.taskAnswers[index] = answer
                // 就地替换不改变任何条目下标：正在看别的条目时不得抢走阅读
                // 位置（:254 纪律，与追加路径的 `if !wasShowing` 同向）；只有
                // 正在看的恰好是这条时才原地刷新正文，计数器与内容保持一致。
                if wasShowing, index == self.taskAnswerIndex {
                    self.showCurrentTaskAnswer()
                }
                // 气泡空闲时的就地更新同样是「刚到的结果」：重锚到被更新的
                // 条目——否则下面的落穿展示按残留的旧阅读位置重开气泡，
                // 显示一条旧的、已读过的条目，与 :255 契约矛盾。
                if !wasShowing { self.taskAnswerIndex = index }
            } else {
                self.taskAnswers.append(answer)
                if self.taskAnswers.count > 20 {
                    let dropped = self.taskAnswers.count - 20
                    // 正在展示的恰是被裁掉的最老条目时：下标平移后指向下一
                    // 条，但正文只在 showCurrentTaskAnswer 里写入——补一次
                    // 刷新让正文与计数器重新对齐（与 replace 分支的
                    // index == taskAnswerIndex 刷新守卫同一纪律）。
                    let refreshDisplayed = wasShowing && self.taskAnswerIndex < dropped
                    self.taskAnswers.removeFirst(dropped)
                    self.taskAnswerIndex = max(0, self.taskAnswerIndex - dropped)
                    if refreshDisplayed { self.showCurrentTaskAnswer() }
                }
                if !wasShowing { self.taskAnswerIndex = self.taskAnswers.count - 1 }
            }
            guard !wasShowing else { return }
            self.showCurrentTaskAnswer()
        }
    }

    /// 气泡上的任务结果往前翻。
    func previousTaskAnswer() {
        applyOnMain {
            guard self.taskAnswerIndex > 0 else { return }
            self.taskAnswerIndex -= 1
            self.showCurrentTaskAnswer()
        }
    }

    /// 气泡上的任务结果往后翻。
    func nextTaskAnswer() {
        applyOnMain {
            guard self.taskAnswerIndex + 1 < self.taskAnswers.count else { return }
            self.taskAnswerIndex += 1
            self.showCurrentTaskAnswer()
        }
    }

    private func showCurrentTaskAnswer() {
        guard let answer = currentTaskAnswer else { return }
        // 流式回答 / 审批优先；结果留在队列里，等下一次任务事件或用户翻页再
        // 显示。但审批卡与结果气泡并存（审批到达不清 showingTaskAnswer）：
        // 从翻页或原地刷新进入时已在展示，必须保持展示并让正文跟上当前条目
        // ——把「本次不能展示」放大成「退出结果展示」（翻成 false）会撕掉
        // 导航条（PetView.swift:1404 以本布尔为渲染条件），阅读位置在正文
        // 不动的情况下隐形移动、搁浅到下一个任务事件。气泡空闲时（enqueue
        // 落穿，本就未展示）维持不展示。
        guard showingTaskAnswer
                || (!streamingTurnActive && ApprovalCenter.shared.pending == nil) else {
            return
        }
        showingTaskAnswer = true
        taskSummaryOnBubble = true
        taskSummaryDismissed = false
        streamingDismissed = false
        message = "**\(answer.title)**\n\n\(answer.text)"
        messageID = UUID()
        // 任务结果不自动消失：用户要逐条翻看，消失时机由「点掉」决定。
        messageHideInterval = 0
        if answer.status == "failed" {
            state = .sad
            scheduleSettle(after: 4.0)
        } else if answer.status == "cancelled" {
            state = .idle
            cancelSettle()
        } else {
            state = .celebrating
            scheduleSettle(after: 3.2)
        }
    }

    private func resetTaskAnswers() {
        guard !taskAnswers.isEmpty || showingTaskAnswer else { return }
        taskAnswers.removeAll()
        taskAnswerIndex = 0
        showingTaskAnswer = false
    }

    /// 气泡被隐藏（自动计时 / 用户点掉）时由 PetView 调用：正在显示的若是
    /// 任务摘要，记为「已点掉」——后续普通任务进度不再重开气泡。
    func noteBubbleHidden() {
        applyOnMain {
            if self.taskSummaryOnBubble { self.taskSummaryDismissed = true }
            self.taskSummaryOnBubble = false
            self.showingTaskAnswer = false
        }
    }

    /// End transient activity states — called by the auto-settle timer or a
    /// user tap ("I saw it"). Talking/thinking/sleeping are left alone.
    func settle() {
        applyOnMain {
            switch self.state {
            case .celebrating, .scanning, .cleaning, .sad:
                self.state = .idle
            default:
                break
            }
        }
    }

    /// Tools run on background executors; @Observable state must change on main.
    private func applyOnMain(_ update: @escaping () -> Void) {
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }
}

/// One pending destructive-action approval request.
struct ApprovalRequest: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    /// 成为 pending 的时刻（request() 创建时）；卡片与审计据此显示等待时长。
    /// 有默认值，现有构造点 `ApprovalRequest(title:detail:source:)` 不用改。
    let requestedAt = Date()
    /// 归属标签（设计文档 §5.7）：任务子 agent 传 taskID——「等待你」卡片
    /// 徽标与 scheduler 的 awaitingUser 派生据此查询；主 agent nil。
    var source: String? = nil
    var respond: (Bool) -> Void = { _ in }
}

/// A cancellation-safe, single-completion channel. Cancellation may win before
/// the continuation is installed; installation then receives the saved result.
final class BrainRequestCompletion<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private enum State {
        case waiting(CheckedContinuation<Value, Never>?)
        case finished(Value)
    }
    private var state = State.waiting(nil)

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        let result: Value? = lock.withLock {
            switch state {
            case .waiting:
                state = .waiting(continuation)
                return nil
            case .finished(let value): return .some(value)
            }
        }
        if let result { continuation.resume(returning: result) }
    }

    @discardableResult
    func finish(_ value: Value, beforeResume: () -> Void = {}) -> Bool {
        let winner: (Bool, CheckedContinuation<Value, Never>?) = lock.withLock {
            guard case .waiting(let continuation) = state else { return (false, nil) }
            state = .finished(value)
            return (true, continuation)
        }
        guard winner.0 else { return false }
        beforeResume()
        winner.1?.resume(returning: value)
        return true
    }

    var isFinished: Bool {
        lock.withLock {
            if case .finished = state { return true }
            return false
        }
    }
}

/// User-approval gate for destructive tools called by the in-app AI agent.
/// The chat window / main window present a dialog bound to `pending`.
/// Requests QUEUE: tool calls run in parallel, and a second request used to
/// overwrite `pending` — the first continuation never resumed and its whole
/// turn hung forever. Extra requests present one-by-one as each is answered.
@Observable
final class ApprovalCenter {
    static let shared = ApprovalCenter()
    private(set) var pending: ApprovalRequest?
    private var queued: [ApprovalRequest] = []
    /// 排队可见性（P0-7）：queued 本身保持私有，UI 只读计数与快照——
    /// 之前 UI 只能看到 pending 单值，“还有 N 个待审批”无从显示。
    var queuedCount: Int { queued.count }
    var queuedRequests: [ApprovalRequest] { queued }
    /// 已决审批审计（P0-7）：最近 50 条（批准/拒绝/过期/取消），切会话、
    /// 超时后不再无声消失。审计勘误：报告称“不存在待审批队列”不准确——
    /// 队列一直存在（pending + queued），缺的是状态字段、时间戳、排队
    /// 可见性与留痕，本次补的正是这三样。
    struct ResolvedApproval: Identifiable, Equatable {
        enum Outcome: String { case approved, denied, expired, cancelled }
        let id: UUID
        let title: String
        let source: String?
        let outcome: Outcome
        let resolvedAt: Date
    }
    private(set) var resolvedLog: [ResolvedApproval] = []
    /// 呈现时武装的单一定时器（rev.3 #16）：pending 安装与 presentNext 出队时
    /// armTimeout()（先 cancel 旧 Task），15 分钟从成为 pending 起算——每个
    /// 请求恰好一个生效计时器，排队请求不再永不超时、也不再双计时器并存。
    private var timeoutTask: Task<Void, Never>?
    /// Test seam（--brain-smoke 排队超时用例）：生产默认 15 分钟。
    static var timeoutInterval: TimeInterval = 15 * 60

    /// Headless auto-approval (`--brain-exec --yes`): checked BEFORE the
    /// MainActor request path — in headless modes the main thread is blocked
    /// in App.init, so an @MainActor hop (and the old polling Task) would
    /// never run and a destructive tool would deadlock the whole exec.
    static var headlessAutoApprove = false
    /// Headless WITHOUT --yes: same blocked-main-thread situation, so the
    /// request can never be shown — decline inline instead of hanging.
    static var headlessDeny = false

    @MainActor
    func request(title: String, detail: String, source: String? = nil) async -> Bool {
        let completion = BrainRequestCompletion<Bool>()
        var request = ApprovalRequest(title: title, detail: detail, source: source)
        let id = request.id
        request.respond = { [weak self] approved in
            // 先记审计再恢复 continuation：respond 是单赢通道
            //（BrainRequestCompletion），只有第一次调用会落到这里。
            // Task 跳回 MainActor 再记——respond 可能在任意线程被调，
            // noteResolved 是 @MainActor 方法。
            Task { @MainActor [weak self] in
                self?.noteResolved(id: id, title: title, source: source,
                                   outcome: approved ? .approved : .denied)
            }
            completion.finish(approved) { self?.removeRequest(id: id) }
        }
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completion.install(continuation)
                guard !completion.isFinished, !Task.isCancelled else {
                    completion.finish(false)
                    return
                }
                if pending == nil {
                    pending = request
                    armTimeout()
                } else {
                    queued.append(request)
                }
            }
        } onCancel: {
            // 只有取消真正赢下通道时才记 cancelled；若用户回答已先赢，
            // finish 返回 false，不记（noteResolved 的去重也是第二道门）。
            if completion.finish(false) {
                Task { @MainActor [weak self] in
                    self?.noteResolved(id: id, title: title, source: source, outcome: .cancelled)
                    self?.removeRequest(id: id)
                }
            } else {
                Task { @MainActor [weak self] in self?.removeRequest(id: id) }
            }
        }
        // Also run synchronously before returning: onCancel's actor hop may
        // still be queued, or approval may have won just before cancellation.
        removeRequest(id: id)
        return approved && !Task.isCancelled
    }

    /// 记一条已决审计。按 id 去重：超时路径（expirePending）先记 expired，
    /// 随后 respond(false) 闭包里的 denied 不再重复记；取消与用户回答
    /// 竞争时，输掉的一方也不重复记。
    @MainActor
    private func noteResolved(id: UUID, title: String, source: String?, outcome: ResolvedApproval.Outcome) {
        guard !resolvedLog.contains(where: { $0.id == id }) else { return }
        resolvedLog.append(ResolvedApproval(id: id, title: title, source: source,
                                            outcome: outcome, resolvedAt: Date()))
        if resolvedLog.count > 50 {
            resolvedLog.removeFirst(resolvedLog.count - 50)
        }
    }

    /// 超时过期：先记 expired 审计，再走 respond(false) 否决。
    /// 顺序即去重依据——respond 闭包里的 denied 会被 noteResolved 按 id 挡掉。
    @MainActor
    private func expirePending() {
        guard let current = pending else { return }
        noteResolved(id: current.id, title: current.title, source: current.source, outcome: .expired)
        current.respond(false)
    }

    @MainActor
    private func removeRequest(id: UUID) {
        queued.removeAll { $0.id == id }
        presentNext(ifCurrent: id)
    }

    /// 呈现时武装单一定时器（§5.7 / rev.3 #16）：请求级计时 Task 已删除——
    /// 它只对当前 pending 生效（排队请求永不超时），且与 presentNext 重设
    /// 并存时会让排队后呈示的审批实际预算 < 15 分钟。pending 安装与出队时
    /// 各武装一次（先 cancel 旧 Task）。
    @MainActor
    private func armTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.timeoutInterval * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            // Last-resort timeout: with the pet hidden and the chat window
            // closed no surface can ever answer — deny instead of parking
            // the turn forever (aligned with UserInputCenter's timeout).
            // 走 expirePending 而不是直接 respond(false)：超时与用户拒绝
            // 必须在审计里分得清。
            self.expirePending()
        }
    }

    /// 「等待你」派生查询（§5.7）：扫描 pending+queued 的 source。
    @MainActor
    func hasRequest(source: String) -> Bool {
        if pending?.source == source { return true }
        return queued.contains { $0.source == source }
    }

    @MainActor
    private func presentNext(ifCurrent id: UUID) {
        // 队列推进只由「当前呈示项被响应」驱动；dismissForSource 摘除的排队
        // 项也走 respond(false) 恢复 continuation，但 id 不匹配 → 不推进、
        // 不动无关 pending。
        guard pending?.id == id else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        pending = nil
        if !queued.isEmpty {
            pending = queued.removeFirst()
            armTimeout()   // 出队即呈现：预算从现在起算，单一生效计时器
        }
    }

    /// 任务取消时按 source 清理在途审批（§6 修复）：runLoop 停在不可取消的
    /// 审批 continuation 上时，runTask.cancel/agent.cancel 都到不了它——按
    /// source（任务子 agent 传 taskID）deny 全部 pending+queued 匹配项，让
    /// 挂起的 continuation 以 false 立即返回 → runLoop 下一检查点展开 →
    /// finishTask 结账；僵尸审批不再可被批准执行破坏性动作。
    @MainActor
    func dismissForSource(_ source: String) {
        while let current = pending, current.source == source {
            // Cancellation may already have completed the channel while its
            // MainActor cleanup is queued. Remove first so a losing respond
            // cannot leave this loop spinning on the same card.
            removeRequest(id: current.id)
            current.respond(false)
        }
        while let index = queued.firstIndex(where: { $0.source == source }) {
            let request = queued.remove(at: index)
            request.respond(false)   // 恢复；ifCurrent 守卫跳过推进，不动无关 pending
        }
    }

    /// 会话切换时清理主 agent（source == nil）在途审批（Brain 审计 P0-4）：
    /// retireBrain 只 cancel brain、不碰审批；主 agent 的 source 恒为 nil，
    /// dismissForSource(_:) 入参是非可选 String，覆盖不到它。pending +
    /// queued 里 source == nil 的全部 respond(false) 否决——单赢通道保证
    /// 迟到的用户批准为 no-op；respond 闭包记一条 denied 审计（noteResolved
    /// 按 id 去重，即使取消竞争也不重复记）。任务子 agent（source == taskID）
    /// 的审批不受影响，切会话不杀任务。
    @MainActor
    func dismissMainAgentRequests() {
        while let current = pending, current.source == nil {
            // 与 dismissForSource 同一顺序：先摘除再 respond，输掉的 respond
            // 不能让循环卡在同一张卡上；摘除会把下一条 queued 顶成 pending，
            // 若它也是主 agent 的，循环继续否决。
            removeRequest(id: current.id)
            current.respond(false)
        }
        while let index = queued.firstIndex(where: { $0.source == nil }) {
            let request = queued.remove(at: index)
            request.respond(false)   // 恢复；ifCurrent 守卫跳过推进，不动无关 pending
        }
    }

    /// 主 agent 在途审批查询（P0-4）：pending/queued 里是否有 source == nil。
    /// 单设具名入口，不改 hasRequest(source:) 签名——入参改 String? 会让
    /// 现有调用点（BrainTaskScheduler awaitingUser / hasPendingAsk）的重载
    /// 决议变模糊。注意 pending 为 nil 时 `pending?.source == nil` 恒为真，
    /// 必须先解包 pending 再判 source。
    @MainActor
    func hasMainAgentRequest() -> Bool {
        if let current = pending, current.source == nil { return true }
        return queued.contains { $0.source == nil }
    }

    /// Sheet-dismiss binding path (Esc on the chat approval sheet = deny):
    /// `pending` is private(set) now that requests queue.
    @MainActor
    func dismissPendingAsDenied() {
        guard let current = pending else { return }
        // Same once-only discipline as a button: respond(false) drives
        // resume + presentNext exactly once.
        current.respond(false)
    }
}
