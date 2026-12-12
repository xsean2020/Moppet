import Foundation

/// 工具输出的「无损压缩」通道。
///
/// 超长输出不能只截断：开头是命令与表头，结尾才是报错、汇总和退出码，砍掉
/// 哪一头都会让模型误判。这里的做法是**异步**把整段原文交给一次 one-shot
/// 调用压成摘要，摘要必须保留路径、数字、退出码、报错原文与标识符；摘要回来
/// 之前，请求里先发「首尾保留」的版本，回来之后同一段输出改用摘要——精度不
/// 降，token 降。
///
/// 只有「关键 token 覆盖率」达标的摘要才会被采用：宁可继续发首尾版本，也不
/// 用一份漏了事实的漂亮摘要。
final class BrainOutputCompactor {

    static let shared = BrainOutputCompactor()

    // MARK: - Budgets

    /// 低于这个长度的输出不值得压：压完可能更长。
    static let threshold = 4_000
    /// 一次压缩调用最多带多少字符（首尾拼接，保住尾部错误）。
    static let inputChars = 60_000
    /// 同时在跑的压缩任务上限：这是后台调用，不能和用户回合抢带宽。
    static let maxInFlight = 2
    /// 缓存条数上限（FIFO 淘汰）。
    static let cacheLimit = 64
    /// 摘要必须覆盖的关键 token 比例，低于它判为丢精度。
    static let coverage = 0.95
    /// 一次摘要最多取多少条关键 token 做校验。
    static let criticalTokenLimit = 120

    /// `--brain-smoke` 等脚本化场景关掉：压缩会消耗脚本回合。
    var isEnabled = true

    private var cache: [String: String] = [:]
    private var order: [String] = []
    private var pending = Set<String>()
    private var inFlight = 0
    private let lock = NSLock()

    // MARK: - Lookup

    /// 一段已存进历史的输出，如果有压缩摘要就返回它。
    func summary(forStored text: String) -> String? {
        let key = Self.digest(text)
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    /// 请求里要用的输出：够小就原样，已有摘要就用摘要，否则先给首尾版本并
    /// 在后台开始压缩。
    func modelOutput(for raw: String, model: BrainModel?) -> String {
        let stored = BrainTools.budgetedModelOutput(raw)
        guard isEnabled, raw.count >= Self.threshold else { return stored }

        if let summary = summary(forStored: stored) { return summary }
        schedule(raw: raw, stored: stored, model: model)
        return stored
    }

    // MARK: - Compression

    private func schedule(raw: String, stored: String, model: BrainModel?) {
        guard let model else { return }
        let key = Self.digest(stored)

        lock.lock()
        guard cache[key] == nil, !pending.contains(key), inFlight < Self.maxInFlight else {
            lock.unlock()
            return
        }
        pending.insert(key)
        inFlight += 1
        lock.unlock()

        Task.detached(priority: .utility) { [weak self] in
            let summary = await Self.compress(raw: raw, model: model)
            guard let self else { return }

            self.lock.withLock {
                self.pending.remove(key)
                self.inFlight -= 1
                if let summary, Self.keepsPrecision(raw: raw, summary: summary) {
                    self.store(key: key, summary: summary)
                }
            }
        }
    }

    private func store(key: String, summary: String) {
        cache[key] = summary
        order.append(key)
        while order.count > Self.cacheLimit {
            cache.removeValue(forKey: order.removeFirst())
        }
    }

    static let system = """
    You compress tool output for an AI coding agent's context window. Be \
    lossless about facts and terse about prose: keep every file path, command, \
    number, version, exit code, error or warning message, identifier and URL \
    exactly as written; keep the lines that say whether the command succeeded \
    or failed. Drop only repetition, progress noise, blank lines and boilerplate. \
    Never invent, never drop a fact, never change a value. Reply with the \
    compressed text only, with no preamble.
    """

    /// 一次压缩调用。永不抛错：失败就是没有摘要，调用方继续用首尾版本。
    static func compress(raw: String, model: BrainModel) async -> String? {
        let text = await BrainOneShot.complete(
            system: system,
            user: "Tool output:\n\n\(bounded(raw))",
            model: model)
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 压缩调用本身也有窗口上限：首尾拼接，中间的省略量写清楚。
    static func bounded(_ raw: String) -> String {
        guard raw.count > inputChars else { return raw }
        let head = raw.prefix(inputChars * 2 / 3)
        let tail = raw.suffix(inputChars / 3)
        return "\(head)\n… [middle omitted for compression: \(raw.count - inputChars) chars] …\n\(tail)"
    }

    // MARK: - Precision guard

    /// 精度校验：摘要必须覆盖原文里的关键 token（报错行里的路径、数字、退出
    /// 码、标识符）。覆盖率不足就判为丢精度。
    static func keepsPrecision(raw: String, summary: String) -> Bool {
        let critical = criticalTokens(raw)
        guard !critical.isEmpty else { return !summary.isEmpty }
        guard summary.count < raw.count else { return false }
        let kept = critical.filter { summary.contains($0) }.count
        return Double(kept) / Double(critical.count) >= coverage
    }

    /// 报错/失败/退出码那几行里的「不可丢」token：路径、数字、标识符、URL。
    /// 普通进度行不参与校验——那些本来就该被压掉。没有失败行时（比如一次大
    /// 目录列表）退而校验全篇的路径与数字，避免摘要把文件名整段压掉。
    static func criticalTokens(_ raw: String) -> [String] {
        let failures = tokens(in: raw, onlyFailureLines: true, limit: criticalTokenLimit)
        if !failures.isEmpty { return failures }
        return tokens(in: raw, onlyFailureLines: false, limit: criticalTokenLimit / 2)
    }

    private static func tokens(in raw: String, onlyFailureLines: Bool, limit: Int) -> [String] {
        let important = try! NSRegularExpression(
            pattern: "error|failed|failure|denied|not found|no such|exception|panic|exit|warning|refused|timeout|traceback",
            options: [.caseInsensitive])

        var tokens: [String] = []
        var seen = Set<String>()
        let separators = CharacterSet(charactersIn: " \t,;()[]{}<>\"'`|")

        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = String(line)

            if onlyFailureLines {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                guard important.firstMatch(in: text, options: [], range: range) != nil else { continue }
            }

            for piece in text.components(separatedBy: separators) {
                let value = piece.trimmingCharacters(in: CharacterSet(charactersIn: ".:"))
                guard value.count >= 3 else { continue }
                let looksLikeFact = value.contains("/") || value.contains(".") || value.contains(":")
                    || value.contains(where: { $0.isNumber })
                guard looksLikeFact else { continue }
                guard seen.insert(value).inserted else { continue }
                tokens.append(value)
                if tokens.count >= limit { return tokens }
            }
        }

        return tokens
    }

    /// 稳定摘要键：同一段文本永远得到同一个键，重启后缓存键也一致。
    static func digest(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
