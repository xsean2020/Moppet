import Foundation

/// 任务 → 会话位置的深链（§会话管理：任务只是会话里的一个锚点，不另立
/// 任务为中心的导航）。「任务记录」页面或侧栏任务行只负责登记一个跳转请求，
/// 由已经存在/即将创建的聊天窗口消费：
///   1. 请求先落进这张待办（窗口可能还没创建，通知会丢）；
///   2. `WindowRouter.showChat()` 打开/聚焦聊天窗口；
///   3. 聊天窗口 onAppear / returnToChat / 专用通知任一入口消费，
///      切到目标会话再滚到锚点。
@MainActor
enum ChatDeepLink {
    struct Jump: Equatable {
        /// transcript 行的稳定锚点（任务结果行 = "task-<taskID>"）。
        let anchor: String
        let sessionID: String
    }

    private static var pending: Jump?
    /// 通知已存在的聊天窗口立刻消费（窗口没建时由 onAppear 兜底）。
    nonisolated static let notification = Notification.Name("moppet.chat.jumpToAnchor")

    static func request(_ jump: Jump) {
        pending = jump
        // 先登记再唤醒：窗口若已在屏幕上，收到通知即可消费；否则 onAppear 兜底。
        NotificationCenter.default.post(name: notification, object: nil)
    }

    static func request(anchor: String, sessionID: String) {
        request(Jump(anchor: anchor, sessionID: sessionID))
    }

    static func take() -> Jump? {
        defer { pending = nil }
        return pending
    }

    static var hasPending: Bool { pending != nil }

    /// 任务结果行的锚点约定（见 AssistantTranscriptRow.item 的 id 生成）。
    static func taskAnchor(_ taskID: String) -> String { "task-\(taskID)" }
}