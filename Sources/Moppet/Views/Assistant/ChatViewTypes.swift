import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Shared chat value types & sheets (migrated from ChatView.swift, B)
//
// ChatView.swift（旧聊天窗口，2258 行）已删除：全仓无构造点，AssistantView
// 取代其全部职责。文件里被 Assistant 家族与探针/冒烟测试继续使用的类型
// 迁移至此，逻辑逐字节保留。

/// One user-attached image (chip above the composer until sent).
struct ChatAttachment: Identifiable {
    let id = UUID()
    let dataURL: String
    let image: NSImage

    init?(data: Data) {
        guard let mime = BrainTools.imageMIME(data),
              let image = NSImage(data: data) else { return nil }
        self.image = image
        self.dataURL = "data:\(mime);base64," + data.base64EncodedString()
    }

    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL), data.count <= 10 * 1_048_576 else { return nil }
        self.init(data: data)
    }
}

/// A slash command (codex TUI commands, expressed as chat-UI actions).
struct SlashCommand {
    let name: String          // "/compact"
    let summary: String
    let icon: String

    // Computed (not stored) so a language switch re-resolves L() — a stored
    // static would keep the first language's summaries for the whole run.
    static var all: [SlashCommand] {
        [
            SlashCommand(name: "/help", summary: L("list commands"), icon: "questionmark.circle"),
            SlashCommand(name: "/status", summary: L("session config + token usage"), icon: "info.circle"),
            SlashCommand(name: "/mcp", summary: L("connected MCP servers & tools"), icon: "server.rack"),
            SlashCommand(name: "/new", summary: L("start a new chat"), icon: "plus.circle"),
            SlashCommand(name: "/compact", summary: L("summarize history to free context"), icon: "square.compress.vertical"),
            SlashCommand(name: "/init", summary: L("have the agent write AGENTS.md for this folder"), icon: "doc.badge.plus"),
            SlashCommand(name: "/diff", summary: L("git diff of the workspace"), icon: "arrow.triangle.branch"),
            SlashCommand(name: "/pwd", summary: L("print working directory"), icon: "folder"),
            SlashCommand(name: "/cd", summary: L("/cd <path> — change working directory"), icon: "folder.badge.gear"),
            SlashCommand(name: "/ps", summary: L("running exec sessions"), icon: "terminal"),
            SlashCommand(name: "/stop", summary: L("/stop [id] — stop exec sessions"), icon: "stop.circle"),
            SlashCommand(name: "/tasks", summary: L("parallel task status"), icon: "list.bullet.rectangle"),
            SlashCommand(name: "/export", summary: L("export chat as Markdown"), icon: "square.and.arrow.up"),
            SlashCommand(name: "/copy", summary: L("copy last reply"), icon: "doc.on.doc"),
        ]
    }
}

/// Ephemeral command output (TUI popups → chat cards; never persisted to
/// the rollout, matching how codex slash results are UI-only).
struct ChatNotice: Identifiable {
    let id = UUID()
    let icon: String
    let text: String
}

/// 切换会话的待确认动作（§5.10：有运行中任务/排队消息时先弹确认 sheet）。
enum SessionSwitchIntent: Identifiable {
    case new
    case resume(ChatSessionStore.SessionInfo)

    var id: String {
        switch self {
        case .new: "new"
        case .resume(let info): info.id
        }
    }
}

// MARK: - Approval & structured-question sheets

struct ApprovalSheet: View {
    let request: ApprovalRequest
    /// 来源徽标（§5.7）：「任务：标题」/「对话」。nil = 无来源信息（兼容
    /// 旧构造点）则不显示。
    var sourceLabel: String? = nil
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            if let sourceLabel {
                Label(sourceLabel, systemImage: sourceLabel.contains(L("Task")) ? "list.bullet.rectangle" : "bubble.left")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.primary)
            }
            Label(request.title, systemImage: "shield.lefthalf.filled")
                .font(Airi.emphasisFont)
                .foregroundStyle(Airi.neutral950)
            Text(request.detail)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Airi.neutral700)
                .textSelection(.enabled)
                .lineLimit(8)
            HStack {
                Spacer()
                AiriButton(title: L("Deny"), variant: .secondary) { request.respond(false) }
                AiriButton(title: L("Approve"), variant: .primary) { request.respond(true) }
            }
        }
        .padding(Airi.space4)
        .frame(width: 440)
    }
}

/// Structured questions from the model (codex request_user_input): each
/// question offers 2–3 options plus a free-text "Other" answer.
struct UserInputSheet: View {
    let request: UserInputRequest
    /// 来源徽标（§5.7）：「任务：标题」/「对话」。nil = 不显示（兼容旧构造点）。
    var sourceLabel: String? = nil
    /// answers[question.id] — option label or free text.
    @State private var answers: [String: String] = [:]
    @State private var others: [String: String] = [:]

    private var complete: Bool {
        request.questions.allSatisfy { answers[$0.id]?.isEmpty == false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            if let sourceLabel {
                Label(sourceLabel, systemImage: sourceLabel.contains(L("Task")) ? "list.bullet.rectangle" : "bubble.left")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.primary)
            }
            Label(L("A quick question"), systemImage: "questionmark.bubble.fill")
                .font(Airi.emphasisFont)
                .foregroundStyle(Airi.neutral950)

            ForEach(request.questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(question.header)
                            .font(Airi.caption2Font.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Airi.primary.opacity(0.12)))
                            .foregroundStyle(Airi.primary)
                        Text(question.question)
                            .font(Airi.captionFont.weight(.medium))
                            .foregroundStyle(Airi.neutral900)
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                            Button {
                                answers[question.id] = option.label
                                others[question.id] = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label)
                                        .font(Airi.footnoteFont.weight(.medium))
                                    if !option.description.isEmpty {
                                        Text(option.description)
                                            .font(Airi.caption2Font)
                                            .foregroundStyle(Airi.neutral500)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(answers[question.id] == option.label
                                              ? Airi.primary.opacity(0.15) : Airi.neutral100)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(answers[question.id] == option.label
                                                      ? Airi.primary : Color.clear, lineWidth: 1.5)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(L("Other"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                        TextField(L("type your own answer…"), text: Binding(
                            get: { others[question.id] ?? "" },
                            set: { newValue in
                                others[question.id] = newValue
                                answers[question.id] = newValue
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(Airi.footnoteFont)
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: Airi.radiusCard)
                        .fill(Airi.neutral50.opacity(0.7))
                )
            }

            HStack {
                Spacer()
                AiriButton(title: L("Skip"), variant: .secondary) { request.respond(nil) }
                AiriButton(title: L("Answer"), variant: .primary) {
                    request.respond(answers.filter { !$0.value.isEmpty })
                }
                .disabled(!complete)
            }
            Text(L("Auto-dismisses after 5 minutes"))
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
        }
        .padding(Airi.space4)
        .frame(width: 480)
    }
}

// MARK: - Data-URL image decoding

extension NSImage {
    /// "data:image/png;base64,…" → NSImage (nil on malformed input).
    convenience init?(contentsOfDataURL dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else {
            return nil
        }
        self.init(data: data)
    }
}
