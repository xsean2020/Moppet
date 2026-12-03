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
    @State private var showRaw = false

    /// `BrainTools.prettyArgs` 每个参数一行 `key: value`（value 是 JSON）。
    /// shell 命令 / apply_patch 补丁不是这个形状——此时按代码块呈现。
    private var structuredRows: [(key: String, value: String)] {
        let lines = request.detail
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        var rows: [(String, String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return [] }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.count <= 24,
                  key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
            else { return [] }
            rows.append((key, value))
        }
        return rows
    }

    /// JSON 值 → 可读文本：数组展开成「甲、乙」、字符串去引号、其余原样。
    private func readable(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                with: data, options: [.fragmentsAllowed]) else { return raw }
        if let array = object as? [Any] {
            return array.map { "\($0)" }.joined(separator: "、")
        }
        if let string = object as? String { return string }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            // 标题区：破坏性审批一眼能认出来——红色盾牌 + 徽标，而不是一行小灰字。
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.danger)
                    Text(request.title)
                        .font(Airi.emphasisFont)
                        .foregroundStyle(Airi.neutral950)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Text(L("Needs your approval"))
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(Airi.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Airi.danger.opacity(0.08), in: Capsule())
                }
                if let sourceLabel {
                    Label(sourceLabel, systemImage: sourceLabel.contains(L("Task")) ? "list.bullet.rectangle" : "bubble.left")
                        .font(Airi.caption2Font.weight(.medium))
                        .foregroundStyle(Airi.neutral500)
                }
                Text(L("Approving runs this action right away — please check the arguments first."))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
            .padding(12)
            .background(Airi.danger.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Airi.danger.opacity(0.2), lineWidth: 1)
            )

            let rows = structuredRows
            if rows.isEmpty {
                // Shell 命令 / 补丁等自由文本：单块代码，限高 + 可选中。
                Text(request.detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Airi.neutral700)
                    .textSelection(.enabled)
                    .lineLimit(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Airi.neutral100,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                // 结构化参数：左键名右值，行间分隔线，长值走等宽 + 限行，避免整屏 JSON。
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("Arguments"))
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(Airi.neutral500)
                        .padding(.bottom, 4)
                    ForEach(Array(rows.enumerated()), id: \.element.key) { index, row in
                        HStack(alignment: .top, spacing: 10) {
                            Text(row.key)
                                .font(Airi.caption2Font.weight(.medium))
                                .foregroundStyle(Airi.neutral500)
                                .frame(width: 92, alignment: .leading)
                            Text(readable(row.value))
                                .font(row.value.count > 120
                                      ? .system(size: 11, design: .monospaced)
                                      : Airi.captionFont)
                                .foregroundStyle(Airi.neutral900)
                                .lineLimit(row.value.count > 120 ? 5 : 3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)
                        if index < rows.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(12)
                .background(Airi.neutral100,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // 原始文本永远可查（审计/复制），但默认收起——ZCode 的做法：
            // 主视图给结论，细节按需展开。
            if !rows.isEmpty {
                DisclosureGroup(isExpanded: $showRaw) {
                    Text(request.detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Airi.neutral500)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                } label: {
                    Text(L("Raw arguments"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
            }

            HStack(spacing: 8) {
                Label(L("Auto-denies after 15 minutes"), systemImage: "clock")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                Spacer()
                AiriButton(title: L("Deny"), variant: .secondary) { request.respond(false) }
                AiriButton(title: L("Approve"), variant: .primary) { request.respond(true) }
            }
        }
        .padding(Airi.space4)
        .frame(width: 480)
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
