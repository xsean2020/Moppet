import SwiftUI
import MarkdownUI
import AppKit

// MARK: - Markdown bubble (A3)
//
// `markdownBubble` 原是 AssistantView 的内联函数：父视图 body 每次重求值
// （流式 token、notices 增减、任何 @State 变化）都会让全部历史气泡的
// Markdown 重新求值——MarkdownUI 每次从头解析，长会话成本肉眼可见。
//
// 抽成独立 struct 后：A2 的稳定行 id 让 SwiftUI 复用既有视图实例，
// Equatable 短路让「content 与 authorName 未变」的气泡跳过重渲染，
// 历史消息只在首次出现时解析一次。复制按钮留在气泡内（局部交互，
// 不构成对父视图状态依赖）。

/// 值语义的 markdown 气泡：内容与作者名相等 ⇒ 视图整体短路。
struct AssistantMarkdownBubble: View, Equatable {
    let content: String
    let authorName: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.authorName == rhs.authorName
    }

    private var text: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L("(empty response)") : content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(authorName)
                    .font(Airi.footnoteFont.weight(.medium))
                    .foregroundStyle(PrototypeShell.muted)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .buttonStyle(.plain)
                .help(PrototypeShell.text("Copy reply", "复制回答"))
                .accessibilityLabel(PrototypeShell.text("Copy reply", "复制回答"))
            }
            Markdown(text)
                .markdownTheme(.airiChat)
                .markdownTextStyle { FontSize(13) }
                // R1 阅读列宽收敛：气泡卡仍撑满 720 阅读列（卡片外沿对齐），
                // 但正文限宽 640pt ≈ 中文 45 字/行，长段落不再横跨整窗。
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(PrototypeShell.surface)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
