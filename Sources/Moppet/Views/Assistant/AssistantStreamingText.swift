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
    /// 当前应渲染的文本（唯一被观察的字段）。
    private(set) var visible = ""

    @ObservationIgnored private var target = ""
    @ObservationIgnored private var chars: [Character] = []
    @ObservationIgnored private var visibleCount = 0
    @ObservationIgnored private var pump: Task<Void, Never>?

    /// backlog 小于该阈值就一次性显示（普通流式增量的常态）。
    static let immediateThreshold = 512
    /// 单拍最多揭示的字符数。
    static let maxSlice = 256
    /// 合帧节拍（纳秒）。
    static let frameInterval: UInt64 = 30_000_000

    deinit { pump?.cancel() }

    func update(_ newTarget: String) {
        guard newTarget != target else { return }

        // 增量续写走 append（流式文本几乎总是前缀增长），仅整段改写才重建。
        if newTarget.hasPrefix(target) {
            chars.append(contentsOf: newTarget.dropFirst(target.count))
        } else {
            chars = Array(newTarget)
            if newTarget.hasPrefix(visible) {
                if visibleCount > chars.count {
                    visibleCount = chars.count
                    visible = String(chars.prefix(visibleCount))
                }
            } else {
                visible = ""
                visibleCount = 0
            }
        }
        target = newTarget

        if newTarget.isEmpty {
            visible = ""
            visibleCount = 0
            chars = []
            stopPump()
            return
        }

        // 首帧直接显示，避免开头 30ms 空白闪烁。
        if visible.isEmpty {
            visibleCount = chars.count
            visible = newTarget
            return
        }

        startPumpIfNeeded()
    }

    private func startPumpIfNeeded() {
        guard pump == nil else { return }
        pump = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: StreamingTextPacer.frameInterval)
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
        visible.append(contentsOf: chars[visibleCount..<newCount])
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
struct PacedStreamingText: View {
    let text: String
    @State private var pacer = StreamingTextPacer()

    var body: some View {
        Markdown(pacer.visible.isEmpty ? text : pacer.visible)
            .markdownTheme(.airiChat)
            .markdownTextStyle { FontSize(13) }
            .onAppear { pacer.update(text) }
            .onChange(of: text) { _, newValue in pacer.update(newValue) }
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
