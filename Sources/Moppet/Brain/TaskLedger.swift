import Foundation
import Observation

/// 一条用户提问的可查记录——「任务收件箱」的最小单元。
///
/// 与 `BrainTaskMemory.BrainTaskRun`（学习信号，只记真实成败）分工不同：
/// 本记录是**用户问责账本**，记一切离场方式，包括被取消、被中断、被丢弃。
/// 任何一条用户提问在这一层都必然有一个终态，杜绝「不知道处理没有」。
struct TaskRecord: Codable, Equatable, Identifiable {
    /// "task-…"（任务车道）| "person-…"（人车道）。
    let id: String
    /// 归属会话：侧栏徽标与「在原会话出结果」的依据。
    var sessionID: String
    /// "task" | "person"。
    var lane: String
    var title: String
    /// 重新提交用的原文裁剪。
    var promptClip: String
    /// 原消息带图（重新提交需重新附图，账本不存图片数据）。
    var hasImages: Bool
    /// submitted | analyzing | queued | running | delivered | ended。
    var stage: String
    /// completed | failed | cancelled | interrupted | dropped（stage == ended 之外，
    /// person 车道用 delivered 表示已成功发出）。
    var outcome: String?
    /// user-stop | session-switch | session-deleted | app-close | relaunch |
    /// analyzer-timeout | dependency-cancelled | with-data。
    var reason: String?
    var submittedAt: Date
    var endedAt: Date?
    var summaryClip: String?
    var lastError: String?
    /// 用户已确认（不再在横幅/徽标里提醒）。
    var acknowledged: Bool

    /// 需要用户关注：已结束但没完成、且尚未确认。
    var needsAttention: Bool {
        guard !acknowledged else { return false }
        switch outcome {
        case "cancelled", "interrupted", "dropped": return true
        default: return false
        }
    }
    /// 仍在进行（未到任何终态）。
    var isLive: Bool { stage == "ended" ? false : (outcome == nil) }
}

/// 任务账本——三级存储架构里的「磁盘层」问责副本：整文件 JSON，写点只在
/// 状态迁移处（数条/任务），读点在 UI 与启动对账，均不在热路径上，因此
/// 不进 BrainMemoryCache（那是学习台账的 RAM 层），自带根感知失效。
///
/// 三条纪律：
/// 1. **写全**：提交即在账，取消/中断/丢弃都有 reason——静默丢失视为 bug；
/// 2. **写小**：prompt/summary/error 全部裁剪，明细分文不落入账本；
/// 3. **不喂学习**：账本只面向用户问责，不参与 briefing/ToolStats 打分
///    （取消不构成「这类任务怎么做」的证据）。
@MainActor
@Observable
final class TaskLedger {

    static let shared = TaskLedger()

    /// 保留策略：全部未确认记录 + 最新已确认，合计上限。
    static let cap = 300
    static let titleClip = 80
    static let promptClip = 400
    static let summaryClip = 200
    static let errorClip = 200

    /// 新→旧。
    private(set) var records: [TaskRecord] = []

    @ObservationIgnored private var rootStamp = ""

    static var file: URL {
        GrowthPaths.subdir("tasks").appendingPathComponent("ledger.json")
    }

    // MARK: - 读

    /// 需要用户处理的记录（未确认的取消/中断/丢弃），新→旧。
    func unacknowledged() -> [TaskRecord] {
        ensureRoot()
        return records.filter(\.needsAttention)
    }

    var unacknowledgedCount: Int { unacknowledged().count }

    /// 某会话的未确认条数（侧栏徽标）。
    func attentionCount(for sessionID: String) -> Int {
        ensureRoot()
        return records.filter { $0.sessionID == sessionID && $0.needsAttention }.count
    }

    /// 某会话的全部记录（`/tasks` 分段展示用）。
    func records(for sessionID: String? = nil) -> [TaskRecord] {
        ensureRoot()
        guard let sessionID else { return records }
        return records.filter { $0.sessionID == sessionID }
    }

    /// 按 id 取（retry / 结果卡补救）。
    func record(id: String) -> TaskRecord? {
        ensureRoot()
        return records.first { $0.id == id }
    }

    // MARK: - 写（每次迁移一次整写；文件极小）

    /// 提交即在账：这是「不静默丢」的第一道保证——即便紧接着进程崩溃，
    /// 重启后对账也会把它标成 interrupted 并提醒用户。
    func submit(id: String, sessionID: String, lane: String, title: String,
                prompt: String, hasImages: Bool, stage: String,
                submittedAt: Date = Date()) {
        ensureRoot()
        // 幂等：同 id 重入（retry 复用 taskID 不可能，防御性保留）
        guard !records.contains(where: { $0.id == id }) else { return }
        let record = TaskRecord(
            id: id,
            sessionID: sessionID,
            lane: lane,
            title: String(title.prefix(Self.titleClip)),
            promptClip: String(prompt.prefix(Self.promptClip)),
            hasImages: hasImages,
            stage: stage,
            outcome: nil,
            reason: nil,
            submittedAt: submittedAt,
            endedAt: nil,
            summaryClip: nil,
            lastError: nil,
            acknowledged: false)
        records.insert(record, at: 0)
        prune()
        persist()
    }

    /// 状态迁移（stage/outcome/reason/summary/error 按需覆盖；nil = 不改）。
    func update(id: String, stage: String? = nil, outcome: String? = nil,
                reason: String? = nil, summary: String? = nil, error: String? = nil) {
        ensureRoot()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if let stage { records[index].stage = stage }
        if let outcome {
            records[index].outcome = outcome
            if records[index].endedAt == nil { records[index].endedAt = Date() }
        }
        if let reason { records[index].reason = reason }
        if let summary { records[index].summaryClip = String(summary.prefix(Self.summaryClip)) }
        if let error { records[index].lastError = String(error.prefix(Self.errorClip)) }
        persist()
    }

    /// 「知道了」：确认后不再提醒（per-record 与 all 两种入口）。
    func acknowledge(ids: [String]) {
        ensureRoot()
        for index in records.indices where ids.contains(records[index].id) {
            records[index].acknowledged = true
        }
        prune()
        persist()
    }

    func acknowledgeAll() {
        ensureRoot()
        for index in records.indices { records[index].acknowledged = true }
        prune()
        persist()
    }

    // MARK: - 启动对账

    /// 启动时调用：上一进程遗留的进行中记录（submitted/analyzing/queued/
    /// running/delivered）一律标 interrupted(relaunch)——进程已经不在，
    /// 这些任务不可能再完成，用户必须在横幅上看到它们。
    /// 已 ended 的记录不动（其中未确认的取消/中断仍会提醒）。
    @discardableResult
    func reconcileOnLaunch() -> Int {
        ensureRoot()
        var healed = 0
        for index in records.indices where records[index].isLive {
            records[index].stage = "ended"
            records[index].outcome = "interrupted"
            records[index].reason = "relaunch"
            records[index].endedAt = Date()
            healed += 1
        }
        if healed > 0 { persist() }
        return healed
    }

    // MARK: - 持久化与失效

    /// 根感知：测试切 rootOverride / 目录迁移 → 重载（同 BrainMemoryCache 纪律）。
    private func ensureRoot() {
        let stamp = GrowthPaths.root.path
        guard stamp != rootStamp else { return }
        rootStamp = stamp
        loadFromDisk()
    }

    private func loadFromDisk() {
        guard let text = GrowthPaths.read(Self.file),
              let data = text.data(using: .utf8) else {
            records = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([TaskRecord].self, from: data)) ?? []
    }

    /// 保留策略：未确认的优先保留（最多 cap 条），容量只挤已确认的最旧记录。
    private func prune() {
        guard records.count > Self.cap else { return }
        var keep = Set<String>()
        for record in records where !record.acknowledged {
            guard keep.count < Self.cap else { break }
            keep.insert(record.id)
        }
        for record in records where record.acknowledged {
            guard keep.count < Self.cap else { break }
            keep.insert(record.id)
        }
        records.removeAll { !keep.contains($0.id) }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        GrowthPaths.write(String(decoding: data, as: UTF8.self), to: Self.file)
    }

    // MARK: - 测试接缝

    /// 清空内存与磁盘（smoke 隔离用）。
    func resetForTesting() {
        records = []
        rootStamp = ""
        try? FileManager.default.removeItem(at: Self.file)
    }

    /// 强制从磁盘重载（「跨重启」断言用）。
    func reload() {
        rootStamp = GrowthPaths.root.path
        loadFromDisk()
    }
}
