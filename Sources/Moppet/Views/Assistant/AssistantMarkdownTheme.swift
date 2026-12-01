import SwiftUI
import MarkdownUI
import AppKit
import A2UICore
import A2UISwiftUI
import BasicCatalogSwiftUI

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
        // `a2ui` 语言块例外（P1c）：内容是极简 DSL，编译为 A2UI 消息后
        // 交给官方 SwiftUI 渲染器，原生组件直接出现在回答里。
        theme.codeBlock = BlockStyle { configuration in
            if configuration.language?.lowercased() == "a2ui" {
                A2UIBlockView(source: configuration.content)
            } else {
                AiriCodeBlockView(language: configuration.language, content: configuration.content)
            }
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

// MARK: - A2UI block rendering (P1c)
//
// ```a2ui 代码块 → 极简 DSL → A2UIDSL 编译 → 官方 MessageProcessor →
// Surface.makeWithBasicCatalogs 原生渲染。
//
// 流式：MarkdownUI 在代码块未闭合时也会给出中间 content——丢弃不完整的
// 最后一行（无换行结尾即未写完），剩余为空时显示细进度条而非代码块，
// 避免「生成中闪现代码块」的跳变。
//
// 失败回退：编译抛错或 processor 未产出 surface 时，原样显示代码块——
// 用户始终看到模型写的内容，不炸 UI、不丢信息。

struct A2UIBlockView: View {
    let source: String

    @State private var surfaceID = "a2ui-" + UUID().uuidString.lowercased()
    @State private var surfaceVM: SurfaceViewModel?
    @State private var failed = false
    @State private var compiled = false
    /// 动作回传桥（P2）：processor 与 surface 都只弱持有 handler，桥必须由视图保活。
    @State private var actionBridge = A2UIActionBridge()

    var body: some View {
        Group {
            if let surfaceVM {
                // catalogs 必须与 processor 注册的一致：v0.9.1 下组件只在
                // surface 默认 catalog（createSurface 指定的 Moppet catalog）
                // 内解析，Surface 侧也必须能找到同一批实现。
                Surface(
                    viewModel: surfaceVM,
                    catalogs: A2UIMoppetCatalog.all,
                    defaultCatalogID: surfaceVM.defaultCatalogID ?? A2UIDSL.catalogURI)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            } else if failed {
                AiriCodeBlockView(language: "a2ui", content: source)
            } else {
                // 编译成功但 surface 尚未建立（流式早期）的短暂等待态。
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(PrototypeShell.text("Building UI…", "正在构建界面…"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .padding(.vertical, 6)
            }
        }
        .onAppear(perform: recompile)
        .onChange(of: source) { _, _ in recompile() }
    }

    private func recompile() {
        // 去掉流式中间态的不完整尾行。
        var effective = source
        if !source.hasSuffix("\n"), let lastNewline = source.lastIndex(of: "\n") {
            effective = String(source[..<lastNewline]) + "\n"
        } else if !source.hasSuffix("\n") {
            effective = ""   // 第一行都没写完
        }
        let trimmed = effective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { surfaceVM = nil; failed = false; compiled = false; return }

        do {
            let messages = try A2UIDSL.compile(trimmed + "\n", surfaceID: surfaceID)
            let processor = MessageProcessor(catalogs: A2UIMoppetCatalog.all,
                                             actionHandler: actionBridge)
            let parser = MessageParser()
            for raw in messages {
                processor.process(message: try parser.parse(jsonString: raw))
            }
            let vm = processor.surfaceGroupModel.surfacesMap.values.first
            surfaceVM = vm
            failed = vm == nil
            compiled = true
        } catch {
            surfaceVM = nil
            failed = true
            compiled = true
        }
    }
}

// MARK: - A2UI 动作回传桥（P2）
//
// 卡片按钮点击 → ResolvedAction(.event) → 静态钩子 → 宿主把它转成一条用户
// 消息发回聊天，Brain 下一轮就能读到「用户点了什么」。
//
// 为什么是静态钩子：渲染链路是 MarkdownUI codeBlock → 主题 → A2UIBlockView，
// 中间没有贯穿的环境对象通道（AssistantViewChat.markdownBubble →
// AssistantMarkdownBubble → Theme），逐层加参数会污染整条 Markdown 渲染链。
// 钩子由 AssistantView 在 onAppear 安装、onDisappear 清除，只在主线程读写。
final class A2UIActionBridge: ActionHandling, @unchecked Sendable {
    /// 宿主安装的动作回调：(动作名, context 扁平化字符串)。主线程调用。
    nonisolated(unsafe) static var onAction: (@MainActor (String, [String: String]) -> Void)?

    func handle(action: ResolvedAction, from surfaceID: String) {
        // 只有 .event（按钮）需要回传；.function 是客户端本地函数调用。
        guard case .event(let name, let context, _) = action.identity else { return }
        var flat: [String: String] = [:]
        if let context {
            for (key, value) in context {
                switch value {
                case .string(let text): flat[key] = text
                case .integer(let number): flat[key] = String(number)
                case .number(let number): flat[key] = String(number)
                case .boolean(let flag): flat[key] = String(flag)
                case .array, .object, .null: break
                }
            }
        }
        let hook = Self.onAction
        let deliver: @MainActor () -> Void = { hook?(name, flat) }
        if Thread.isMainThread {
            MainActor.assumeIsolated { deliver() }
        } else {
            Task { @MainActor in deliver() }
        }
    }

    /// 渲染错误不冒泡给用户：渲染失败已有代码块回退，这里只吞掉通知。
    func handle(error: RendererError, from surfaceID: String) {}
}
