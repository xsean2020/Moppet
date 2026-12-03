import Foundation
import Observation

/// 审批状态的只读镜像（P0-7）：不自建第二份队列，只派生 ApprovalCenter
/// 的 pending / queued / resolvedLog；UI（审批卡片）只读这里。
/// 具名 approve()/deny() 是审批的程序化回答入口——调当前 pending 的
/// respond(true/false)，幂等由 BrainRequestCompletion.finish 的单赢语义
/// 保证（重复调用返回 false、无操作）。
@MainActor
@Observable
final class ApprovalStore {
    static let shared = ApprovalStore()

    /// 当前呈示的审批（队列头），无待审批时为 nil。
    var current: ApprovalRequest? { ApprovalCenter.shared.pending }
    /// 排队中的审批数（不含当前呈示的这一条）。
    var queuedCount: Int { ApprovalCenter.shared.queuedCount }
    /// 排队中的审批快照（不含当前呈示的这一条）。
    var queuedRequests: [ApprovalRequest] { ApprovalCenter.shared.queuedRequests }
    /// 已决审批审计（最近 50 条：批准/拒绝/过期/取消）。
    var resolvedLog: [ApprovalCenter.ResolvedApproval] { ApprovalCenter.shared.resolvedLog }
    /// 在途审批总数：当前呈示 1 条（若有）+ 排队 N 条。
    var pendingCount: Int { (current == nil ? 0 : 1) + queuedCount }

    /// 审批由哪个会话触发：requestID → 会话 ID。接线 A（ChatSessionStore
    /// .wireAgent 的 .approvalRequested 分支）在审批到达时记一笔；卡片据
    /// 此判断“该审批属于另一个会话”。只存标注，不存请求本身。
    private var sessionByRequestID: [UUID: String] = [:]

    private init() {}

    /// 批准当前呈示的审批；无待审批时 no-op。
    func approve() {
        current?.respond(true)
    }

    /// 拒绝当前呈示的审批；无待审批时 no-op。
    func deny() {
        current?.respond(false)
    }

    /// 批准指定请求：只有它仍是当前呈示项时才响应——同一张卡被连点两次
    /// 时，第二次调用不会误伤已顶上来的下一条审批（respond 本身也是单赢，
    /// 这是第二道门）。
    func approve(requestID: UUID) {
        guard current?.id == requestID else { return }
        current?.respond(true)
    }

    /// 拒绝指定请求（同 approve(requestID:) 的守卫）。
    func deny(requestID: UUID) {
        guard current?.id == requestID else { return }
        current?.respond(false)
    }

    /// 记一笔“该审批由哪个会话触发”。任一参数为 nil（无当前会话、或 pending 已空）时 no-op。
    /// sessionID 取 String?：接线 A 的 ChatSessionStore.currentSessionID 本就是 String?，
    /// 直接传即可，不用在调用点解包。
    func noteRequestedSession(sessionID: String?, requestID: UUID?) {
        guard let sessionID, let requestID else { return }
        sessionByRequestID[requestID] = sessionID
        pruneSessionNotes()
    }

    /// 查某条审批是哪个会话触发的；无记录（接线 A 尚未记、或记录已被裁剪）时为 nil。
    func sessionID(for requestID: UUID) -> String? {
        sessionByRequestID[requestID]
    }

    /// 同上，按请求本身查（审批卡片直接传 request 时用）。
    func sessionID(for request: ApprovalRequest) -> String? {
        sessionByRequestID[request.id]
    }

    /// 标注字典有界：只保留在途（pending/queued）与最近已决的请求 ID，
    /// 其余旧标注丢弃，避免长会话里无限增长。
    private func pruneSessionNotes() {
        guard sessionByRequestID.count > 100 else { return }
        var liveIDs = Set(ApprovalCenter.shared.queuedRequests.map(\.id))
        if let currentID = current?.id { liveIDs.insert(currentID) }
        liveIDs.formUnion(ApprovalCenter.shared.resolvedLog.map(\.id))
        sessionByRequestID = sessionByRequestID.filter { liveIDs.contains($0.key) }
    }
}
