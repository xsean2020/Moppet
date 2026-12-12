import SwiftUI
import MarkdownUI
import Observation

// MARK: - Streaming text pacing (opencode 节奏揭示)
//
// 流式回答直接把手上的全文交给 Markdown 渲染，会随每个 token 重排整段
// Markdown（MarkdownUI 每次从头解析），长回答时肉眼可见地抖。opencode 的做法
// 分两条：
//   1) 常规小增量（backlog ≤ 512 字符）——直接显示，不做假打字机，避免滞后；
//   2) 一次性大跳（续传/补写，backlog 大）——按 ~30ms 一拍、每次揭示
//      min(256, 剩余/4) 个字符（并对齐到标点/空白）地铺开。
// 两个分支共用同一个 ~30ms 合帧节拍：即便小增量也把 N 次 token 更新合并成
// 1 次重排，把 60+ fps 的无效重渲染降到 ~33fps。
//
// 注意：本类只在主线程使用（update 从 SwiftUI body/回调调用，pump 用
// `Task { @MainActor }`）。刻意不加 @MainActor 注解，避免在 View 的属性
// 初始化器里构造时触发隔离检查；实际执行全部落在主线程。

@Observable
final class StreamingTextPacer {
    /// 当前应渲染的分块（唯一被观察的字段）。已完成块内容不变时，
    /// Equatable 气泡直接短路；含换行的增量才需要整段重切。
    private(set) var blocks: [String] = []

    @ObservationIgnored private var visibleText = ""
    @ObservationIgnored private var target = ""
    @ObservationIgnored private var chars: [Character] = []
    @ObservationIgnored private var visibleCount = 0
    @ObservationIgnored private var pump: Task<Void, Never>?

    /// backlog 小于该阈值就一次性显示（普通流式增量的常态）。
    static let immediateThreshold = 512
    /// 单拍最多揭示的字符数。
    static let maxSlice = 256
    /// 合帧节拍（纳秒）。短回答维持 30ms；长回答 Markdown 解析成本随
    /// 文本长度线性上升，退避到 15/8 fps 才能保持主线程有余量。
    static let frameInterval: UInt64 = 30_000_000
    static func frameInterval(forLength length: Int) -> UInt64 {
        switch length {
        case ..<2_000: return 30_000_000
        case ..<8_000: return 66_000_000
        default: return 120_000_000
        }
    }

    deinit { pump?.cancel() }

    func update(_ newTarget: String) {
        guard newTarget != target else { return }

        // 增量续写走 append（流式文本几乎总是前缀增长），仅整段改写才重建。
        if newTarget.hasPrefix(target) {
            chars.append(contentsOf: newTarget.dropFirst(target.count))
        } else {
            chars = Array(newTarget)
            if newTarget.hasPrefix(visibleText) {
                if visibleCount > chars.count {
                    visibleCount = chars.count
                    visibleText = String(chars.prefix(visibleCount))
                    blocks = StreamingBlockSplitter.blocks(of: visibleText)
                }
            } else {
                visibleText = ""
                blocks = []
                visibleCount = 0
            }
        }
        target = newTarget

        if newTarget.isEmpty {
            visibleText = ""
            blocks = []
            visibleCount = 0
            chars = []
            stopPump()
            return
        }

        // 首帧直接显示，避免开头 30ms 空白闪烁。
        if visibleText.isEmpty {
            visibleCount = chars.count
            visibleText = newTarget
            blocks = StreamingBlockSplitter.blocks(of: newTarget)
            return
        }

        startPumpIfNeeded()
    }

    private func startPumpIfNeeded() {
        guard pump == nil else { return }
        pump = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval = StreamingTextPacer.frameInterval(forLength: self?.chars.count ?? 0)
                try? await Task.sleep(nanoseconds: interval)
                guard let self, !Task.isCancelled else { return }
                if self.tick() {
                    self.pump = nil
                    return
                }
            }
        }
    }

    /// 推进一拍；返回 true 表示已追平（可停表）。
    @discardableResult
    private func tick() -> Bool {
        let remaining = chars.count - visibleCount
        if remaining <= 0 { return true }

        let step: Int
        if remaining <= Self.immediateThreshold {
            step = remaining                    // 小尾巴：一把补齐
        } else {
            step = min(Self.maxSlice, max(1, remaining / 4))
        }
        var newCount = visibleCount + step
        if remaining > Self.immediateThreshold {
            newCount = snapped(newCount)        // 大块：对齐到标点/空白
        }
        extendVisible(to: min(newCount, chars.count))
        return visibleCount >= chars.count
    }

    /// 把揭示终点向后再延最多 8 个字符，落在标点/空白上更像「自然断句」。
    private func snapped(_ count: Int) -> Int {
        var c = max(1, min(count, chars.count))
        var guardCount = 0
        while c < chars.count, guardCount < 8 {
            if Self.snapCharacters.contains(chars[c - 1]) { return c }
            c += 1
            guardCount += 1
        }
        return min(c, chars.count)
    }

    private func extendVisible(to newCount: Int) {
        guard newCount > visibleCount else { return }
        let added = String(chars[visibleCount..<newCount])
        visibleText.append(contentsOf: added)
        // PERF: 绝大多数 token 增量不含换行——直接追加到尾块，避免每拍
        // 把整段回答重新 split/create String（长回答时这是主要开销）。
        // 只有跨段落时才走全量切块；围栏状态也只可能随换行改变。
        if added.contains("\n") {
            blocks = StreamingBlockSplitter.blocks(of: visibleText)
        } else if !blocks.isEmpty {
            blocks[blocks.count - 1].append(contentsOf: added)
        } else {
            blocks = [added]
        }
        visibleCount = newCount
    }

    private func stopPump() {
        pump?.cancel()
        pump = nil
    }

    private static let snapCharacters: Set<Character> = [
        " ", "\n", "\t", ".", ",", "!", "?", ";", ":", ")", "]", "}",
        "。", "，", "！", "？", "；", "：", "、", "）", "】", "」", "》",
    ]
}

/// 流式正文：把目标文本交给 pacer 节奏揭示，再用 Markdown 渲染。
///
/// PERF：MarkdownUI 没有增量渲染——把整段文本交给 `Markdown(...)` 会在
/// 每个节拍从头解析+排版，长回答越写越卡。这里按空行切块：已经写完的
/// 块是 Equatable 子视图，内容不变时 SwiftUI 直接短路，只有最后一块
/// （正在生长的那段）需要重解析。代码块（``` 围栏）内部的空行不会切块。
struct PacedStreamingText: View {
    let text: String
    @State private var pacer = StreamingTextPacer()

    var body: some View {
        let blocks = pacer.blocks.isEmpty ? StreamingBlockSplitter.blocks(of: text) : pacer.blocks
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                StreamingMarkdownBlock(content: block)
                    .equatable()
                    .padding(.bottom, index < blocks.count - 1 ? 8 : 0)
            }
        }
        .onAppear { pacer.update(text) }
        .onChange(of: text) { _, newValue in pacer.update(newValue) }
    }
}

/// 按空行切分；围栏代码块内部的空行保留在块内，避免破坏代码渲染。
enum StreamingBlockSplitter {
    static func blocks(of text: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [String] = []
        var current = ""
        var inFence = false
        for (index, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle() }
            current += line
            if index < lines.count - 1 {
                current += "\n"
                if !inFence && line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(current)
                    current = ""
                }
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// 已完成的段落：内容相等即跳过重建，只有尾块会随 token 变化。
private struct StreamingMarkdownBlock: View, Equatable {
    let content: String

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.content == rhs.content }

    var body: some View {
        Markdown(content)
            .markdownTheme(.airiChat)
            .markdownTextStyle { FontSize(13) }
            .frame(maxWidth: Airi.bubbleMaxWidth, alignment: .leading)
    }
}

// MARK: - Streaming dots (R3)
//
// 原实现三个圆点恒为 opacity 0.5 的静态点——「正在生成」的动感不足。
// 相位错开的呼吸动画（0.6s easeInOut 往返 + 每点 0.18s 延迟），让等待有生命感。

struct AssistantStreamingDots: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Airi.neutral400)
                    .frame(width: 4, height: 4)
                    .opacity(animating ? 0.9 : 0.25)
                    .scaleEffect(animating ? 1.15 : 0.85)
                    .animation(
                        .easeInOut(duration: 0.6)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.18),
                        value: animating)
            }
        }
        .onAppear { animating = true }
    }
}
