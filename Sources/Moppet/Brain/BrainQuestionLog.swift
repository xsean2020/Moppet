import Foundation

/// 超级智能体的用户问题台账——并发任务上下文关联的语料层。
///
/// 每条用户提问（任务车道 submitTask / 人车道 submitPerson）落一条 JSONL
/// 记录；新任务提交时 BrainTaskResolver 用「热窗口」判断与近期问题的指代
/// 关系（「他什么时候上市的」→「a 公司什么时候上市的」）。全部确定性、
/// 零模型调用、纯本地文件，因此不挂 GrowthSettings 开关（同 BrainTaskMemory
/// 的口径：不花钱的学习默认生效）。
///
/// 隐私：原始用户消息本就落盘于 ~/.moppet/brain/sessions/*.jsonl（完整
/// rollout），本台账不引入新的暴露面。线程约定：record / window 只在
/// @MainActor 的调度器路径调用（resolver 的 fullTextProvider 是唯一的
/// 离 actor 读点——只读文件，无共享可变态）。
struct BrainQuestion: Codable, Equatable {
    /// "q-" + 8 hex——resolver 的 needFull 按它取回原文。
    let id: String
    let at: Date
    /// 原文（存盘裁剪 diskClip；needFull 取回的就是这一份）。
    var text: String
    /// "chat"（人车道）| "task"（任务车道）。
    var source: String
    /// 任务车道的任务 id（chat 为 nil）。
    var taskID: String?
}

enum BrainQuestionLog {

    /// 落盘滚动上限：与 BrainTaskMemory.cap 同量级的考虑——重度使用装得下
    /// 几周，读端全文加载仍在毫秒级。
    static let cap = 100
    /// 热窗口时间闸：30 分钟外的「他」指代已无意义。
    static let windowSeconds: TimeInterval = 30 * 60
    /// 存盘单条裁剪——needFull 的语意兜底来源（宁可存宽一点）。
    static let diskClip = 800
    /// L1 全文层单条裁剪（进 prompt 的核心候选，零压缩靠「条数少」保证）。
    static let fullClip = 400
    /// L2 索引行首行裁剪（= BrainTask.title 的既有 48 字口径）。
    static let indexClip = 48

    /// 存储挂在 GrowthPaths 根下（`~/.moppet/brain/growth/tasks/questions.jsonl`）
    /// ——smoke 的 `GrowthPaths.rootOverride` 天然把测试挡在开发者家目录外。
    static var file: URL {
        GrowthPaths.subdir("tasks").appendingPathComponent("questions.jsonl")
    }

    // MARK: - 写

    /// 追加一行，超过 cap 从最老开始淘汰。`at` 参数供测试回拨时钟。
    /// 写穿透：最终数组回填 BrainMemoryCache（L2），window/load 零磁盘读。
    static func record(text: String, source: String, taskID: String? = nil,
                       at date: Date = Date()) {
        let clipped = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(diskClip))
        guard !clipped.isEmpty else { return }
        let question = BrainQuestion(
            id: "q-" + UUID().uuidString.prefix(8).lowercased(),
            at: date, text: clipped, source: source, taskID: taskID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(question),
              let line = String(data: data, encoding: .utf8) else { return }
        var lines = (GrowthPaths.read(file) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        lines.append(line)
        if lines.count > cap { lines.removeFirst(lines.count - cap) }
        GrowthPaths.write(lines.joined(separator: "\n") + "\n", to: file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        BrainMemoryCache.storeQuestions(
            lines.compactMap { try? decoder.decode(BrainQuestion.self, from: Data($0.utf8)) })
    }

    // MARK: - 读

    /// L2 缓存优先（submitTask/submitPerson/解析热路径零磁盘读）。
    static func load() -> [BrainQuestion] {
        BrainMemoryCache.questions()
    }

    /// 磁盘直读：L2 的回填源（未知行 `try?` 跳过——旧构建读新文件丢行不炸）。
    static func loadFromDisk() -> [BrainQuestion] {
        guard let content = GrowthPaths.read(file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return content.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { try? decoder.decode(BrainQuestion.self, from: Data($0.utf8)) }
    }

    /// 热窗口：≤30 分钟，新→旧。分层（L1 全文 / L2 索引）与预算闸在
    /// resolver 的 buildPrompt 里做——台账只提供语料与时间，不裁语义。
    static func window(now: Date = Date()) -> [BrainQuestion] {
        load()
            .filter {
                let age = now.timeIntervalSince($0.at)
                return age >= 0 && age <= windowSeconds
            }
            .sorted { $0.at > $1.at }
    }
}
