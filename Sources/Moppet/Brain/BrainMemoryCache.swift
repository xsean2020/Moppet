import Foundation

/// 记忆 L2 层（进程内缓存）——三级存储（CPU cache / 内存 / 磁盘）的中间层。
///
/// 写穿透：各 record/append 完成磁盘写入后用最终数组刷新这里；读：先查 RAM
/// （命中 ≈ 0 I/O），miss 才读盘回填。台账很小（runs 200 + questions 100 +
/// outcomes 7 天 + lessons 全量 ≈ <1 MB），换来 startChild 热路径稳态零磁盘读。
///
/// 失效两闸（缺一即串数据）：
/// 1. 根感知：每次入口比对 `GrowthPaths.root.path`，变了 → 全清重载——测试切
///    rootOverride、目录迁移都安全（吸取 GrowthLedger 单例跨根存活的教训，
///    这一次在设计里防死）；跨天（dayStamp 变化）同样全清——outcomes 的日期
///    窗随天滚动，台账顺带重载，成本一次文件读。
/// 2. 写穿透：所有写点同步刷新缓存。绕过 record 直写文件的代码不在缓存契约
///    内——smoke 全部经 record/append 落账。
///
/// 命中计数（L1 晋升依据，防线 4 的输入）也挂这里：lesson / fact 检索命中 →
/// 内存计数 + 节流落盘（hits 文件极小；60s 节流 + persistNow 接缝）。
/// **hits 只改排序永不改内容**——排序影响谁排前面，增删改仍全走各库门禁。
/// 线程约定：NSLock 自持（调用方横跨 MainActor 与 detached 后台任务），锁内无 await。
enum BrainMemoryCache {

    /// 命中计数的节流落盘间隔。
    static let hitsPersistInterval: TimeInterval = 60

    private static let lock = NSLock()
    private static var rootStamp = ""
    private static var loadedDayStamp = ""
    private static var cachedRuns: [BrainTaskRun]?
    private static var cachedQuestions: [BrainQuestion]?
    private static var cachedOutcomes: [Int: [TurnOutcome]] = [:]
    private static var cachedLessons: [IntentClass: [Lesson]] = [:]
    private static var lessonHits: [String: Int] = [:]
    private static var memoryHitTable: [String: Int] = [:]
    private static var hitsDirty = false
    private static var lastHitsPersist = Date.distantPast

    private static var lessonHitsURL: URL { GrowthPaths.root.appendingPathComponent("lesson-hits.json") }
    private static var memoryHitsURL: URL { GrowthPaths.root.appendingPathComponent("memory-hits.json") }

    // MARK: - 读（miss → 读盘回填）

    static func runs() -> [BrainTaskRun] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        if let cachedRuns { return cachedRuns }
        let loaded = BrainTaskMemory.loadFromDisk()
        cachedRuns = loaded
        return loaded
    }

    static func questions() -> [BrainQuestion] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        if let cachedQuestions { return cachedQuestions }
        let loaded = BrainQuestionLog.loadFromDisk()
        cachedQuestions = loaded
        return loaded
    }

    static func outcomes(days: Int) -> [TurnOutcome] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        if let cached = cachedOutcomes[days] { return cached }
        let loaded = TurnOutcomeLog.loadFromDisk(days: days)
        cachedOutcomes[days] = loaded
        return loaded
    }

    static func lessons(intent: IntentClass) -> [Lesson] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        if let cached = cachedLessons[intent] { return cached }
        let loaded = LessonLibrary.loadEntriesFromDisk(intent: intent)
        cachedLessons[intent] = loaded
        return loaded
    }

    // MARK: - 写穿透（调用方完成磁盘写入后，用最终数组刷新缓存）

    static func storeRuns(_ runs: [BrainTaskRun]) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        cachedRuns = runs
    }

    static func storeQuestions(_ questions: [BrainQuestion]) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        cachedQuestions = questions
    }

    /// 追加一条回合记录到所有已缓存的日期窗（append 比 invalidate 便宜：
    /// aggregate 下一次调用不用重读盘）。
    static func appendOutcome(_ outcome: TurnOutcome) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        for key in cachedOutcomes.keys { cachedOutcomes[key]?.append(outcome) }
    }

    static func invalidateLessons(intent: IntentClass) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        cachedLessons[intent] = nil
    }

    /// 测试接缝：强制下一次访问全量重载。
    static func invalidateAll() {
        lock.lock(); defer { lock.unlock() }
        cachedRuns = nil
        cachedQuestions = nil
        cachedOutcomes = [:]
        cachedLessons = [:]
        rootStamp = ""   // 强制 ensureLoadedLocked 重载（含 hits）
    }

    // MARK: - 命中计数（L1 晋升依据）

    static func lessonHitCount(_ id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        return lessonHits[id] ?? 0
    }

    static func allLessonHits() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        return lessonHits
    }

    static func recordLessonHit(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        lessonHits[id, default: 0] += 1
        hitsDirty = true
        maybePersistHitsLocked()
    }

    static func memoryHits() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        return memoryHitTable
    }

    static func recordMemoryHit(_ slug: String) {
        lock.lock(); defer { lock.unlock() }
        ensureLoadedLocked()
        memoryHitTable[slug, default: 0] += 1
        hitsDirty = true
        maybePersistHitsLocked()
    }

    /// 强制刷盘接缝（sweep 前 / 测试断言前）。
    static func persistNow() {
        lock.lock(); defer { lock.unlock() }
        persistHitsLocked(force: true)
    }

    // MARK: - 私有

    /// 根切换 / 跨天 → 全清重载。
    private static func ensureLoadedLocked() {
        let stamp = GrowthPaths.root.path
        let day = Self.dayStamp()
        guard stamp != rootStamp || day != loadedDayStamp else { return }
        rootStamp = stamp
        loadedDayStamp = day
        cachedRuns = nil
        cachedQuestions = nil
        cachedOutcomes = [:]
        cachedLessons = [:]
        lessonHits = decodeDict(at: lessonHitsURL)
        memoryHitTable = decodeDict(at: memoryHitsURL)
        hitsDirty = false
    }

    private static func maybePersistHitsLocked() {
        guard hitsDirty else { return }
        guard Date().timeIntervalSince(lastHitsPersist) >= hitsPersistInterval else { return }
        persistHitsLocked(force: true)
    }

    private static func persistHitsLocked(force: Bool) {
        guard force || hitsDirty else { return }
        func writeDict(_ table: [String: Int], to url: URL) {
            if let data = try? JSONEncoder().encode(table) {
                GrowthPaths.write(String(decoding: data, as: UTF8.self), to: url)
            }
        }
        writeDict(lessonHits, to: lessonHitsURL)
        writeDict(memoryHitTable, to: memoryHitsURL)
        hitsDirty = false
        lastHitsPersist = Date()
    }

    private static func decodeDict(at url: URL) -> [String: Int] {
        guard let text = GrowthPaths.read(url),
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return decoded
    }

    private static func dayStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
