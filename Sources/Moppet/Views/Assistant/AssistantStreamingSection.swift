import SwiftUI

/// Chat waits for the completed result without observing intermediate text deltas.
struct AssistantStreamingSection: View {
    let brain: BrainAgent
    let preview: AssistantPreviewSnapshot?
    let thinkingStartedAt: Date?

    private var isWorking: Bool { preview?.isWorking ?? brain.isRunning }

    var body: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(PrototypeShell.text("Preparing a reply…", "正在准备回复…"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(PrototypeShell.muted)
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
}
