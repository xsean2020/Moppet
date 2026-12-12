import SwiftUI
import MarkdownUI
import AppKit

// MARK: - Markdown bubble (A3 + R2)
//
// A3：独立 struct + Equatable，A2 稳定行 id 让 SwiftUI 复用实例，相等即短路。
//
// R2 降噪：
// - showHeader=false（上一条也是助手正文时）省略「Moppet + 复制」头部——
//   连续多段回答不再重复作者名；复制入口改为悬停时右上角浮现。
// - 复制按钮 hover 才出现（showHeader=true 时同规则），点击后 1.2s 对勾
//   反馈，与代码块的复制交互一致。

/// 值语义的 markdown 气泡：内容/作者/头部可见性相等 ⇒ 视图整体短路。
struct AssistantMarkdownBubble: View, Equatable {
    let content: String
    let authorName: String
    /// 是否显示作者头部（连续助手消息省略）。
    var showHeader: Bool = true
    var cardContextID: String? = nil
    var onCardSelection: ((Int, String, A2UICardSelection) -> Bool)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.authorName == rhs.authorName
            && lhs.showHeader == rhs.showHeader && lhs.cardContextID == rhs.cardContextID
    }

    @State private var hovering = false
    @State private var copied = false

    private var text: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L("(empty response)") : content
    }

    private var copyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(content, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(Airi.caption2Font)
                .foregroundStyle(copied ? Airi.success : PrototypeShell.muted)
        }
        .buttonStyle(.plain)
        .help(PrototypeShell.text("Copy reply", "复制回答"))
        .accessibilityLabel(PrototypeShell.text("Copy reply", "复制回答"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showHeader {
                HStack {
                    Text(authorName)
                        .font(Airi.footnoteFont.weight(.medium))
                        .foregroundStyle(PrototypeShell.muted)
                    Spacer()
                    if hovering || copied { copyButton }
                }
            }
            Markdown(A2UICardState.renderingMarkdown(text))
                .markdownTheme(.airiChat)
                .environment(\.a2uiCardSelectionHandler, onCardSelection)
                .markdownTextStyle { FontSize(13) }
                // R1 阅读列宽收敛：气泡卡仍撑满 720 阅读列（卡片外沿对齐），
                // 但正文限宽 640pt ≈ 中文 45 字/行，长段落不再横跨整窗。
                .frame(maxWidth: Airi.bubbleMaxWidth, alignment: .leading)
                .padding(Airi.bubblePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Airi.radiusBubble, style: .continuous)
                        .fill(PrototypeShell.surface)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: Airi.radiusBubble, style: .continuous)
                        .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                }
                // 无头部的连续消息：hover 时复制按钮浮在卡片右上角。
                .overlay(alignment: .topTrailing) {
                    if !showHeader && (hovering || copied) {
                        copyButton
                            .padding(8)
                            .background(PrototypeShell.surface.opacity(0.9),
                                        in: Circle())
                            .padding(6)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
    }
}
