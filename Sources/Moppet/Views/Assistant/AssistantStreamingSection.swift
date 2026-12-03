import SwiftUI
import MarkdownUI

/// 助手聊天页的「正在生成 / 思考中」区块。
///
/// PERF：这里原本是 AssistantView 的一段内联视图，`brain.streamingText` 被
/// 父视图 body 读取——每个 token 都会让整个 AssistantView（侧栏、composer、
/// 所有 onChange 修饰器）重算。现在只有本子视图读取流式文本，token 变化
/// 不再使父视图失效；父视图只收到「有/无文本」的低频状态通知。
struct AssistantStreamingSection: View {
    let brain: BrainAgent
    let preview: AssistantPreviewSnapshot?
    let thinkingStartedAt: Date?
    /// 只在空↔非空切换时回调，父视图用它决定欢迎页是否让位。
    let onTextPresenceChange: (Bool) -> Void
    /// 文本推进时通知父视图做（已节流的）自动跟随滚动。
    let onStreamingUpdate: () -> Void

    private var streamingText: String { preview?.streamingText ?? brain.streamingText }
    private var isWorking: Bool { preview?.isWorking ?? brain.isRunning }

    var body: some View {
        Group {
            if !streamingText.isEmpty {
                if isWorking {
                    streamingBubble(streamingText)
                        .id("brain-streaming")
                } else {
                    // D2：流式→完成切换的过渡。
                    AssistantMarkdownBubble(
                        content: streamingText,
                        authorName: preview == nil ? PetIdentity.name : "Moppet",
                        showHeader: true
                    )
                    .equatable()
                    .transition(.opacity)
                }
            } else if isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(PrototypeShell.text("Thinking…", "正在思考…"))
                        .font(Airi.footnoteFont)
                        .foregroundStyle(PrototypeShell.muted)
                    // R3：等待超过 5s 显示耗时——长思考不再像卡死。
                    // 超过 20s 再补一句「响应较慢，可停止」：模型/中转异常时
                    // 用户能立刻知道该按停止（错误本身在 60s 无事件时由
                    // SDKChatModel 的看门狗显式抛到错误行）。
                    if let started = thinkingStartedAt {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let elapsed = Int(context.date.timeIntervalSince(started))
                            if elapsed >= 5 {
                                Text("· \(elapsed)s")
                                    .font(Airi.caption2Font.monospacedDigit())
                                    .foregroundStyle(PrototypeShell.muted.opacity(0.8))
                            }
                            if elapsed >= 20 {
                                Text(PrototypeShell.text("· slow response — you can stop",
                                                         "· 响应较慢，可点停止"))
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.warning.opacity(0.9))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .id("brain-streaming")
            }
        }
        .onAppear {
            hadText = !streamingText.isEmpty
            onTextPresenceChange(hadText)
        }
        .onChange(of: streamingText) { _, newValue in
            // 只在空↔非空**翻转**时通知父视图：每个 token 都写一次父级
            // @State 会强制整棵 transcript 重新求值（实测把主线程拖进
            // 94% CPU 的反复布局）。滚动跟随仍按 token 触发。
            let present = !newValue.isEmpty
            if present != hadText {
                hadText = present
                onTextPresenceChange(present)
            }
            if present { onStreamingUpdate() }
        }
    }

    @State private var hadText = false

    private func streamingBubble(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PacedStreamingText(text: text)
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(Airi.neutral400)
                        .frame(width: 4, height: 4)
                        .opacity(0.5)
                }
                Text(L("writing"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PrototypeShell.surface.opacity(0.8))
                .strokeBorder(Airi.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
