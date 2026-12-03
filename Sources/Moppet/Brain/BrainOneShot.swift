import Foundation

/// 一次性非 agentic 补全：无工具、无文件访问——证据内联，压缩由调用方自担
/// （Reflector §5.7 的 documented deviation 同款纪律）。
///
/// 进化闭环里所有「单次小调用」的共用通道：Reflector（会话反思）、
/// BrainTaskResolver（并发任务三态裁决）、EvolutionHeartbeat（定时巡检）。
/// 永不抛错：一次失败的调用是 no-op，不是故障——调用方据此回退。
enum BrainOneShot {
    static func complete(system: String, user: String, model: BrainModel) async -> String? {
        do {
            let stream = try await model.streamTurn(
                system: system, developer: "",
                history: [.message(role: "user", content: user)],
                specs: [])
            var text = ""
            for try await event in stream {
                switch event {
                case .textDelta(let delta): text += delta
                case .completed(let message, _):
                    if let message, !message.isEmpty { text = message }
                case .toolCall: break   // never dispatched
                case .reasoningDelta: break   // 思维链不进一次性回答
                }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
