import Foundation
import Observation

/// Chat window session management — one Brain session per chat, backed by
/// the rollout store: list / new / switch (resume) / delete. Plus the
/// parallel-task scheduler (设计文档 §5.10): the conversation lane keeps the
/// single live `brain`; the task lane spawns child agents per task.
/// @MainActor（§5.12）：scheduler 是 @MainActor，store 的状态本就只在主线程
/// 变更（refresh 的 MainActor.run）。共享单例（§并行入口）：宠物弹框忙时把
/// 新问题转投任务车道，需要触达与聊天窗口同一个 scheduler——全 app 一份。
@MainActor
@Observable
final class ChatSessionStore {
    static let shared = ChatSessionStore()

    struct SessionInfo: Identifiable, Equatable {
        let id: String
        var title: String
        var date: Date
        var itemCount: Int
        var isBrain: Bool = true
    }

    private(set) var sessions: [SessionInfo] = []
    /// True count of on-disk sessions with content — the list above is the
    /// capped recent window, NOT the total (with 60+ rollouts the footer
    /// read as "delete doesn't work" because it never moved off the cap).
    private(set) var totalSessions = 0
    @ObservationIgnored private var refreshGeneration = 0
    /// The live agent for the active conversation. Swapped on switch/new.
    private(set) var brain: BrainAgent
    private(set) var currentSessionID: String?
    /// 并行任务调度器（§5.10）：任务车道 + 人车道。mainAgent 在每次 swap 后
    /// 由本 store 重绑。
    private(set) var scheduler = BrainTaskScheduler()

    init(isolatedForPreview: Bool = false) {
        #if DEBUG
        if isolatedForPreview {
            var settings = AISettings()
            settings.contextWindowOverride = 128_000
            brain = BrainAgent(model: ScriptedModel(scripted: []), settings: settings)
            scheduler = BrainTaskScheduler()
            wireAgent(brain)
            scheduler.mainAgent = brain
            return
        }
        #endif

        brain = ChatSessionStore.makeAgent()
        wireAgent(brain)
        scheduler.mainAgent = brain
        // §5.6：人消息成功发出后同步侧栏（恢复旧 send() 逐轮
        // syncCurrentSession 的时序——新会话首条人消息落盘建会话后，
        // 会话出现在列表、标题/条数更新，不再滞留到下一次无关 refresh）。
        scheduler.onPersonSubmitted = { [weak self] in self?.syncCurrentSession() }
        // 任务账本启动对账：上一进程遗留的进行中记录（queued/running/
        // analyzing）已不可能完成 → 标 interrupted(relaunch)，横幅与侧栏
        // 徽标据此提醒「上次有 N 个问题未完成」。
        // CLI 模式（--smoke/--brain-smoke/--brain-exec 等）跳过：它们与同机
        // 运行的 app 共用 ~/.moppet 账本，对账会把 app 里正在跑的任务误标中断。
        let cliMode = CommandLine.arguments.contains {
            ["--smoke", "--brain-smoke", "--brain-exec", "--probe-render", "--route-perf"]
                .contains($0)
        }
        if !cliMode {
            TaskLedger.shared.reconcileOnLaunch()
        }
        refresh()
    }

    /// PERF: accept the already-decoded snapshot. The caller loads the rollout
    /// once to reject Work sessions; reloading it here (and again inside
    /// `BrainAgent.resume`) used to decode large JSONL files three times on the
    /// main thread when switching sessions, freezing the whole UI.
    private static func makeAgent(resuming session: BrainRollout.Session? = nil) -> BrainAgent {
        let agent = BrainAgent()
        if let session, session.meta.originator != BrainRollout.workCodingOriginator {
            // Work must only be restored by its runtime, which reapplies scope.
            agent.resume(sessionID: session.meta.id, session: session)
        }
        return agent
    }

    /// 宠物公告接线（原 makeAgent 内联闭包，语义原样）+ 调度器转发（§5.10）：
    /// onEvent 在现有 switch 后追加转发给 scheduler（含 .turnSettled）——
    /// 接线跟随 agent 而不是视图，切换/新建不丢公告。
    private func wireAgent(_ agent: BrainAgent) {
        agent.onEvent = { [weak self] event in
            // §5.12：emit 在非隔离上下文同步调用本闭包（.turnSettled 从非隔离
            // runTask、全局执行器发出）——必须显式跳回主线程再碰 scheduler /
            // PetBus，否则 pendingPerson/tasks/pumping 在后台线程被读写，与
            // SwiftUI 渲染、submitPerson/cancelTask 并发。与 startChild 的
            // 子 agent 接线（Task { @MainActor in … }）同构。
            Task { @MainActor in
                guard let self else { return }
                switch event {
                case .error(let message):
                    // Sad pose, not idle — a failure used to look like nothing
                    // happened (the sad sticker was dead code until now).
                    PetBus.shared.say(L("Oops, error:") + " \(message.prefix(60))", state: .sad)
                case .approvalRequested(let name, _):
                    PetBus.shared.say(L("Needs your approval:") + " \(name)", state: .talking)
                    // P0-7：记下这张审批属于当前会话。ApprovalCenter 本身不持有
                    // 会话 ID——切会话后请求仍在队列里等回答，卡片必须标出它属于
                    // 哪个会话。若 pending 在 MainActor 跳转间隙还没挂上，note
                    // 跳过（缺标注），绝不错标。
                    ApprovalStore.shared.noteRequestedSession(sessionID: self.currentSessionID,
                                                            requestID: ApprovalCenter.shared.pending?.id)
                default:
                    break
                }
                self.scheduler.handleMainEvent(event)
            }
        }
    }

    // MARK: - Session list

    func refresh() {
        refreshGeneration += 1
        let generation = refreshGeneration
        // Rollout enumeration reads every session file (some carry base64
        // images) — that walk used to run synchronously on the main thread
        // on every window open / send / delete.
        Task.detached {
            let (rollouts, total) = BrainRollout.listSessions(limit: 50)
            let infos = rollouts.map { entry in
                SessionInfo(
                    id: entry.id,
                    title: BrainRollout.titleForSession(sessionID: entry.id)
                        ?? "Session \(L10n.date(entry.date))",
                    date: entry.date,
                    itemCount: entry.itemCount
                )
            }
            await MainActor.run {
                guard self.refreshGeneration == generation else { return }
                self.totalSessions = total
                self.sessions = infos
            }
        }
    }

    // MARK: - Actions

    /// Start a brand-new conversation. The rollout file is created lazily by
    /// the first submit (BrainAgent.submit begins the session) — an abandoned
    /// "+" click leaves zero junk on disk.
    func newSession() {
        // 切换不再杀任务（任务不死是「不丢任务」的核心）：运行中/排队的任务
        // 继续跑——taskTargets 快照保证结果仍投回原会话；只有人车道的追问
        // 会被丢弃（逐条记入任务账本，不静默）。停掉的是当前对话主回合。
        scheduler.resumeTasksAcrossSessions()
        retireBrain(brain)
        brain = ChatSessionStore.makeAgent()
        wireAgent(brain)
        scheduler.mainAgent = brain
        currentSessionID = brain.sessionID
        refresh()
    }

    /// 退役一个旧 agent：先否决主 agent 在途的审批与提问，再 cancel 主回合，
    /// 最后失效其 rollout writer。三者缺一不可——审批/提问的 continuation
    /// 是不可取消的，cancel() 到不了它：不先否决，切会话后旧审批卡片仍挂在
    /// 全局单例上，用户事后点批准会恢复旧回合继续执行破坏性动作（P0-4）；
    /// cancel() 只停主回合，取消后展开中的 append 仍会写旧会话文件，产生无
    /// sessionMeta 头的孤儿 JSONL（P0-6）。dismiss 只杀 source == nil 的主
    /// agent 请求，任务子 agent（source == taskID）的审批/提问不受影响，切
    /// 会话不杀任务。invalidateRollout 是幂等的（writer?.invalidate()），
    /// 重复调用安全。shutdownForClose 故意不走这里：关窗后旧 brain 可能复用。
    private func retireBrain(_ retired: BrainAgent) {
        // 先否决再 cancel：审批/提问的 continuation 不可取消，cancel() 到不了
        // 它；否决让 continuation 以 false 恢复，requestApproval 返回 false，
        // 随后 cancel() bump generation，runLoop 在下一检查点退出。
        // 只清 source == nil 的主 agent 请求，任务子 agent 不动。
        ApprovalCenter.shared.dismissMainAgentRequests()
        UserInputCenter.shared.dismissMainAgentRequests()
        if retired.isRunning { retired.cancel() }
        retired.invalidateRollout()
    }

    /// Switch to (resume) an existing rollout session.
    func resume(_ info: SessionInfo) {
        // A stale/direct SessionInfo can bypass the filtered history list.
        // Reject Work before cancelling or replacing the current Chat agent.
        guard let session = BrainRollout.load(sessionID: info.id),
              session.meta.originator != BrainRollout.workCodingOriginator else { return }
        scheduler.resumeTasksAcrossSessions()
        retireBrain(brain)
        brain = ChatSessionStore.makeAgent(resuming: session)
        wireAgent(brain)
        scheduler.mainAgent = brain
        currentSessionID = brain.sessionID
    }

    /// Delete a rollout from disk; if it is the active session start a new one.
    func delete(_ info: SessionInfo) {
        deleteAll([info.id])
    }

    /// Batch-delete rollouts from disk; if the active session is among them
    /// start a new one (single-delete shares this path).
    func deleteAll(_ ids: [String]) {
        // 先取消、后删文件（顺序即修复）：newSession 内 resetForSessionChange
        // 会 cancelAll + 清人队列并换上新 agent。反序（先删后换）时，仍在跑
        // 的旧主 agent/子 agent 会在文件删除后继续 append——Writer 兜底分支
        // 用单条记录重建无 sessionMeta 头的孤儿 JSONL（load() 读到即 nil、
        // listSessions 跳过、侧栏不可见、无删除入口）。
        if let current = currentSessionID, ids.contains(current) {
            let retiredBrain = brain
            newSession()
            // 无任务快照持有时调度器账本触达不了旧 agent——主 turn 取消后
            // 展开中的 append 仍会发生，需单独失效。newSession() 内已调过
            // 一次 retireBrain；invalidateRollout 幂等，这里是双重保险。
            retireBrain(retiredBrain)
        }
        // 全量先失效、再删除（顺序即修复之二）：失效必须先于子文件删除——
        // 否则被取消子 agent 异步展开中的 append（dismissForSource 恢复
        // continuation → runLoop 下一检查点展开 → 收尾的 writer.append）会
        // 落进「子文件已删、Writer 未失效」的窗口，Writer 兜底分支重建无
        // sessionMeta 头的孤儿 JSONL（主文件在失效后重删自愈，子文件不会）。
        // 账本里已结账出场的子 agent 无需失效——其展开已结束、不再 append。
        // 只取消「投递目标是这些会话」的任务：别的会话的任务继续跑（切换
        // 不杀任务），但目标会话已删除的任务无处投递，必须结账并记账。
        for id in ids {
            scheduler.cancelTasks(targetingSession: id, reason: "session-deleted")
        }
        for id in ids {
            scheduler.invalidateWriters(parentSessionID: id)
        }
        // 任务子会话 rollout（§5.9：<parent>-t<8hex>.jsonl）随主会话一并删除：
        // 它们被 listSessions 按 originator 过滤（侧栏不可见、无独立删除入口），
        // 只删主文件会把全部任务子轨迹留成孤儿。"-t" 前缀不会误伤主会话——
        // 主 sessionID 是纯 UUID（十六进制，不含 "-t"）。
        let childPrefixes = ids.map { "\($0)-t" }
        if !childPrefixes.isEmpty,
           let files = try? FileManager.default.contentsOfDirectory(
               at: BrainRollout.directory, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "jsonl"
                && childPrefixes.contains(where: { url.lastPathComponent.hasPrefix($0) }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        for id in ids {
            try? FileManager.default.removeItem(at: BrainRollout.fileURL(for: id))
        }
        refresh()
    }

    /// Called after the first user message of a fresh session so the sidebar
    /// title updates and the session appears in the list.
    func syncCurrentSession() {
        if currentSessionID != brain.sessionID {
            currentSessionID = brain.sessionID
        }
        refresh()
    }

    /// 窗口关闭生命周期（§5.10，评审 #12）：关窗即终止一切在跑工作——
    /// 「切换即取消」同一哲学；app 退出由进程终止兜底。
    /// 顺序与 newSession 相同的理由（rev.3 #6）：先停调度器（清人队列 +
    /// 取消任务），再 brain.cancel()——否则 cancel 的 .turnSettled 会把
    /// 尚未清空的排队人消息立刻发出去。
    func shutdownForClose() {
        scheduler.shutdown()
        if brain.isRunning { brain.cancel() }
    }
}
