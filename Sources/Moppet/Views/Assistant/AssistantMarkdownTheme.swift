import SwiftUI
import MarkdownUI
import AppKit

// MARK: - Airi chat markdown theme (R1)
//
// 此前所有 Markdown 一律 `.basic`：代码块无底色/无语言标识，引用块无左边条，
// 标题层级与 Airi 字号体系脱节，段落无行距——长回答（尤其含代码的技术回答）
// 可读性差。
//
// 这里从 `.basic` 派生一套聊天专用主题：只覆盖 block 级样式，inline 字号仍
// 由调用方的 `markdownTextStyle { FontSize(...) }` 控制（正文 13 / 摘要 12），
// 因此同一主题可用于气泡正文与任务结果卡摘要。

extension Theme {
    /// 聊天正文主题：代码块成卡、引用带左边条、标题映射到 Airi 字号、
    /// 段落加行距。
    static let airiChat: Theme = {
        var theme = Theme.basic

        // 段落：中文 13pt 密排无行距时长段落阅读疲劳，+3pt 行距。
        theme.paragraph = BlockStyle { configuration in
            configuration.label
                .lineSpacing(3)
                .padding(.vertical, 3)
        }

        // 引用块：3px 主色左边条 + muted 文字（取代 .basic 的纯缩进）。
        theme.blockquote = BlockStyle { configuration in
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Airi.primary.opacity(0.45))
                    .frame(width: 3)
                configuration.label
                    .markdownTextStyle {
                        ForegroundColor(PrototypeShell.muted)
                    }
                    .padding(.leading, 10)
            }
            .padding(.vertical, 2)
        }

        // 标题：MarkdownUI 默认按 em 放大（H1 可达 2em ≈ 26pt），在聊天气泡里
        // 喧宾夺主。映射到 Airi 字号体系：H1 17 / H2 15 / H3 13.5，其余正文加粗。
        theme.heading1 = BlockStyle { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(17)
                }
                .padding(.top, 8)
                .padding(.bottom, 2)
        }
        theme.heading2 = BlockStyle { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(15)
                }
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
        theme.heading3 = BlockStyle { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(13.5)
                }
                .padding(.top, 4)
        }

        // 代码块：canvas 底色的圆角卡片 + 语言标签 + 复制按钮 + 横向滚动。
        theme.codeBlock = BlockStyle { configuration in
            AiriCodeBlockView(language: configuration.language, content: configuration.content)
        }

        return theme
    }()
}

/// 代码块卡片：头部（语言 + 复制）+ 等宽正文。
private struct AiriCodeBlockView: View {
    let language: String?
    let content: String

    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language?.isEmpty == false ? language! : PrototypeShell.text("code", "代码"))
                    .font(Airi.monoCaption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 0)
                // 复制按钮 hover 浮现（R2 的降噪策略同步到代码块）：
                // 非悬停时头部只剩语言标签，复制已成功时短暂显示对勾反馈。
                if hovering || copied {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(content, forType: .string)
                        copied = true
                        // 1.2s 后恢复图标，形成「已复制」的瞬态反馈。
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(Airi.caption2Font)
                            .foregroundStyle(copied ? Airi.success : PrototypeShell.muted)
                    }
                    .buttonStyle(.plain)
                    .help(PrototypeShell.text("Copy code", "复制代码"))
                    .accessibilityLabel(PrototypeShell.text("Copy code", "复制代码"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(PrototypeShell.canvas.opacity(0.65))

            ScrollView(.horizontal) {
                Text(content.trimmingCharacters(in: .newlines))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(PrototypeShell.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .background(PrototypeShell.canvas.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
        .padding(.vertical, 4)
        .onHover { hovering = $0 }
    }
}
