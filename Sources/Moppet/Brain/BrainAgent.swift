import Foundation
import Observation
import SwiftAISDK
import AISDKProvider
import AISDKProviderUtils

// MARK: - Model stream events

/// 一段思维链 + 它在历史里的位置（`afterIndex` = 产生时的 items.count）。
/// 有了位置，Chat 的投影能把「为什么这么做」放回它对应的那一轮活动里，
/// 而不是把整场会话的思考都堆在最后。
struct BrainReasoningNote: Equatable {
    /// 产生时的 `items.count`。保留用于旧回放/向后兼容；条目被删除后它会
    /// 漂移，所以优先用 `anchorBefore` 重新定位。
    var afterIndex: Int
    var text: String
    /// 产生时上一条历史条目的内容哈希（`AssistantTranscriptProjector`）。
    /// `afterIndex` 无法表达「删除中间条目」后的位置，锚点可以。
    var anchorBefore: String? = nil
}

/// One configured MCP server's live connection state.
///
/// `.connecting` is also the state of a server this process has not tried yet;
/// `.failed` keeps the reason and the cooldown deadline so the UI can say why
/// the tools are missing without retrying the handshake on every frame.
enum McpServerHealth: Equatable, Sendable {
    case ready(toolCount: Int)
    case connecting
    case failed(reason: String, retryAfter: Date?)
}

enum BrainStreamEvent {    case textDelta(String)
    /// 模型的思维链增量（provider 的 reasoning summary）。不进 `items`：
    /// Responses 后端会拒收回放出来的合成 reasoning 项（400）。它走
    /// `BrainAgent.reasoningLog` 这条侧信道，只给 UI 看「为什么这么做」。
    case reasoningDelta(String)
    case toolCall(BrainToolCall)
    case completed(finalMessage: String?, usage: BrainUsage?)
}

/// A model backend the Brain can talk to. Implementations:
/// - `OpenAIResponsesModel`  — codex's native wire protocol (Responses API + SSE)
/// - `SDKChatModel`          — any swift-ai-sdk vendor via chat completions
/// - `ScriptedModel`         — headless tests (no network)
protocol BrainModel {
    func streamTurn(system: String, developer: String,
                    history: [BrainResponseItem],
                    specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error>
}

// MARK: - Model backend: swift-ai-sdk for every vendor

/// THE Brain provider layer. All vendors (OpenAI/GLM/Anthropic/Gemini/
/// DeepSeek/Groq/Mistral/Ollama/custom) are served through swift-ai-sdk via
/// AIModelFactory — one transport, one tool-marshalling path, matching how
/// codex swaps providers behind a single agent core.
struct SDKChatModel: BrainModel {

    let settings: AISettings

    /// 应用层流空闲上限（秒）。URLSession 的 inactivity 计时只数**字节**：
    /// 兼容中转（如自建 grok 端点）常用 SSE 心跳/注释行把连接保活，语义
    /// 事件却停了——`for try await` 于是永远挂着，UI 停在「正在思考」、
    /// 工具永远不执行。按事件计时，超过这个间隔就取消底层流并显式报错；
    /// 60s 是「及时反馈」与「慢首 token」的折中（180s 用户已经当成卡死）。
    static let streamIdleTimeout: TimeInterval = 60

    func streamTurn(system: String, developer: String,
                    history: [BrainResponseItem],
                    specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        let model = try AIModelFactory.makeModel(settings)

        // System prompt goes via `instructions` — the SDK rejects system
        // messages inside `messages` (AI_InvalidPromptError).
        // One-shot callers pass an empty developer note; strict vendors
        // reject an empty user message, so only send one when present.
        // History goes through BrainContextWindow: stale/duplicate/empty tool
        // output is compressed before it reaches the wire, so a turn full of
        // probes stops being paid for on every later turn.
        var messages: [ModelMessage] = []
        for item in BrainContextWindow.items(
            developer: developer, history: history,
            summary: { BrainOutputCompactor.shared.summary(forStored: $0) }) {
            switch item {
            case .assistant(let text):
                messages.append(.assistant(text))
            case .user(let text):
                messages.append(.user(text))
            case .image(_, let dataURL, let note):
                // Images ride as native image parts — vendors that accept
                // image input see the pixels; text-only vendors reject with
                // a clear provider error (same signal codex gives upstream).
                if let mediaType = Self.dataURLMediaType(dataURL) {
                    messages.append(.user(UserModelMessage(content: .parts([
                        .text(TextPart(text: note)),
                        .image(ImagePart(image: .string(dataURL), mediaType: mediaType)),
                    ]))))
                } else {
                    messages.append(.user("\(note) [unsupported image data URL]"))
                }
            }
        }

        var toolSet: ToolSet = [:]
        for spec in specs {
            let schema = JSONBridge.toJSONValue(spec.parametersJSONSchema)
            let description = spec.description
            toolSet[spec.name] = tool(
                description: ToolDescription(stringLiteral: description),
                inputSchema: FlexibleSchema(jsonSchema(schema)),
                execute: nil    // brain dispatches tools itself; SDK only marshals calls
            )
        }

        let stream = try streamText(
            model: model,
            tools: toolSet,
            instructions: .text(system),
            messages: messages,
            stopWhen: [isStepCount(1)],   // one model round per brain turn
            providerOptions: Self.thinkingOptions(for: settings),
            settings: CallSettings(maxOutputTokens: BrainContextBudget(windowTokens: settings.contextWindowTokens).outputTokens)
        )

        return AsyncThrowingStream { (continuation: AsyncThrowingStream<BrainStreamEvent, Error>.Continuation) in
            // 语义事件计时器（见 streamIdleTimeout 注释）：每收到一个 part
            // 刷新；看门狗每 5s 检查一次，超时即取消生产任务并以明确错误
            // 结束流——回合必然落地，不会再无限停在「正在思考」。
            final class LastActivity: @unchecked Sendable {
                private let lock = NSLock()
                private var at = Date()
                var last: Date { lock.lock(); defer { lock.unlock() }; return at }
                func touch() { lock.lock(); at = Date(); lock.unlock() }
            }
            let activity = LastActivity()
            let task = Task {
                do {
                    var finalText = ""
                    var usage = BrainUsage(inputTokens: 0, outputTokens: 0)
                    for try await part in stream.fullStream {
                        activity.touch()
                        switch part {
                        case .textDelta(_, let delta, _):
                            finalText += delta
                            continuation.yield(.textDelta(delta))
                        case .reasoningDelta(_, let delta, _):
                            // 思维链：只上报，不混进正文。
                            continuation.yield(.reasoningDelta(delta))
                        case .toolCall(let call):
                            let args: String
                            if let encoded = try? JSONSerialization.data(withJSONObject: JSONBridge.toAny(call.input)),
                               let text = String(data: encoded, encoding: .utf8) {
                                args = text
                            } else {
                                args = "{}"
                            }
                            continuation.yield(.toolCall(BrainToolCall(
                                callID: call.toolCallId, name: call.toolName, argumentsJSON: args)))
                        case .finishStep(_, let usagePayload, _, _, _, _):
                            if let input = usagePayload.inputTokens {
                                usage.inputTokens += input
                            }
                            if let output = usagePayload.outputTokens {
                                usage.outputTokens += output
                            }
                        default:
                            break
                        }
                    }
                    continuation.yield(.completed(finalMessage: finalText.isEmpty ? nil : finalText,
                                                  usage: usage))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let watchdog = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if Task.isCancelled { return }
                    let idle = Date().timeIntervalSince(activity.last)
                    guard idle > Self.streamIdleTimeout else { continue }
                    task.cancel()
                    continuation.finish(throwing: BrainError(
                        "model stream idle for \(Int(idle))s with no response events — "
                        + "the provider or network stalled. Retry. "
                        + "模型响应中断（\(Int(idle)) 秒无数据），请重试。"))
                    return
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                watchdog.cancel()
            }
        }
    }

    /// 智谱的 OpenAI 兼容端点默认**不**吐思考内容：请求里显式带上
    /// `thinking: {type: enabled}` 才会把 `delta.reasoning_content` 流回来。
    /// 没有它，`reasoningDelta` 永远是空的——「执行过程看不到推理」的根因就在
    /// 这里。别的兼容端点不认这个字段（有的还会 400），所以只在 GLM 系端点上发。
    static func thinkingOptions(for settings: AISettings) -> ProviderOptions? {
        let base = (settings.activeProfile?.baseURL ?? settings.baseURL).lowercased()
        guard settings.vendor == .glm || base.contains("bigmodel.cn") || base.contains("z.ai") else {
            return nil
        }
        // Anthropic / Responses 通道没有这个字段。
        if let profile = settings.activeProfile, profile.effectiveFormat != .chatCompletions {
            return nil
        }
        let providerName = settings.activeProfile?.id ?? settings.vendor.rawValue
        return [providerName: ["thinking": .object(["type": .string("enabled")])]]
    }

    /// "data:image/png;base64,…" → "image/png" (nil when malformed).
    static func dataURLMediaType(_ dataURL: String) -> String? {
        guard dataURL.hasPrefix("data:"), dataURL.contains(";") else { return nil }
        let mime = dataURL.dropFirst("data:".count).prefix(while: { $0 != ";" })
        return mime.isEmpty ? nil : String(mime)
    }
}

// MARK: - Scripted model (headless testing)

/// Deterministic model for `--brain-smoke`: plays back canned turns.
final class ScriptedModel: BrainModel {
    private var scripted: [[BrainStreamEvent]]
    /// 每轮收到的 history 尾部 user 文本（依赖上下文注入等 prompt 断言用）。
    private(set) var receivedUserTexts: [String] = []
    /// 每轮收到的 system prompt（工人模式附加块等 system 层断言用）。
    private(set) var receivedSystems: [String] = []
    /// 每轮收到的 developer 消息（能力选择器 Skill 注入等 developer 层断言用）。
    private(set) var receivedDevelopers: [String] = []
    /// 每轮收到的工具名（MCP 工具是否真的进了 spec 表、技能工具是否在表里）。
    private(set) var receivedSpecNames: [[String]] = []
    /// Exact request projection, distinct from the agent's persisted transcript.
    private(set) var receivedHistories: [[BrainResponseItem]] = []
    private(set) var receivedInputEstimates: [Int] = []
    init(scripted: [[BrainStreamEvent]]) { self.scripted = scripted }

    func streamTurn(system: String, developer: String,
                    history: [BrainResponseItem],
                    specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        receivedSystems.append(system)
        receivedDevelopers.append(developer)
        receivedSpecNames.append(specs.map(\.name))
        receivedHistories.append(history)
        receivedInputEstimates.append(BrainContextBudget.estimate(system: system, developer: developer,
                                                                 history: history, specs: specs))
        if let lastUser = history.reversed().first(where: {
            if case .message("user", _) = $0 { return true }
            return false
        }), case .message("user", let userText) = lastUser {
            receivedUserTexts.append(userText)
        }
        guard !scripted.isEmpty else {
            return AsyncThrowingStream { continuation in
                Task {
                    continuation.yield(.completed(finalMessage: "done",
                                                  usage: BrainUsage(inputTokens: 1, outputTokens: 1)))
                    continuation.finish()
                }
            }
        }
        let events = scripted.removeFirst()
        return AsyncThrowingStream { continuation in
            Task {
                for event in events {
                    continuation.yield(event)
                }
                continuation.finish()
            }
        }
    }
}

// MARK: - The Brain agent (observable session)

/// Codex-style turn loop as an observable session powering the chat UI and
/// the pet: submit → stream model → dispatch tool calls (parallel) → feed
/// outputs back → repeat until a turn ends with no tool calls (or the turn
/// cap). Every response item is persisted to the rollout JSONL.
@Observable
final class BrainAgent {

    /// 取消信号哨值（D1 收口）：BrainAgent → BrainTaskScheduler → UI 的
    /// 多点字符串协议，原为裸字面量散落 5 处（BrainSmokeTest 也断言该值）。
    /// 单一常量不改值不改语义——「cancelled」依旧是磁盘 rollout 以外的
    /// 进程内协议，值本身保持稳定。
    static let cancelledError = "cancelled"

    // Settings (codex-like knobs surfaced in UI)
    var sandboxMode: BrainSandboxMode = .workspaceWrite
    var approvalPolicy: BrainApprovalPolicy = .onRequest
    var cwd: String = FileManager.default.homeDirectoryForCurrentUser.path
    var maxTurnsPerSubmit = 10
    /// 任务车道 / Work 车道的轮次上限：分析与多步工具链几十轮是常态，
    /// 聊天默认的 10 轮会把「还没干完」的任务截成部分完成。
    static let taskChildMaxTurns = 40
    var mcpEnabled = true
    /// codex `sandbox_workspace_write.network_access` — ON by default so the
    /// pet chat can look things up (curl/web checks) without flipping a toggle
    /// per session; the chat window's 🌐 button still turns it off.
    var networkAccess = true
    /// codex `sandbox_workspace_write.writable_roots` — extra writable paths
    /// beyond the workspace root (editable via /cd-style workflows; kept in
    /// sync by the chat UI toggles).
    var writableRoots: [String] = []
    /// codex hosted web_search — only the Responses (ChatGPT subscription)
    /// transport can execute it; the toggle no-ops on other vendors.
    var webSearchEnabled = false
    /// 宠物公告门控（设计文档 §5.8）：任务子 agent 置 false——后台任务的
    /// thinking/talking/scanning/settle 不再写全局单气泡，也不把
    /// streamingDismissed 重置回 false（PetBus.say 的副作用）顶掉正在流式的
    /// 主对话气泡。主 agent / QuickChat / BrainExec 默认 true，零变化。
    var announcesToPet = true
    /// 助手能力选择器（Skills）注入的当回合指令：追加到 developer 消息，
    /// system prompt 逐字节不变。提交时由 UI 设置，runLoop 消费（不清零——
    /// 每次提交都由调用方显式覆盖，nil = 不注入）。
    var turnInstructions: String?

    // Live state
    private(set) var items: [BrainResponseItem] = []
    /// 本会话累积的思维链（时间顺序、相邻去重）。刻意不进 `items`：合成的
    /// reasoning 项回放给 Responses 后端会被 400 拒收，所以它只活在内存里，
    /// 供 Work 卡片的「分析」和 Chat 的思考行读取。
    private(set) var reasoningNotes: [BrainReasoningNote] = []
    /// 按时间顺序的思维链文本（Work 卡片用）。
    var reasoningLog: [String] { reasoningNotes.map(\.text) }
    private(set) var streamingText = ""
    private(set) var plan = BrainPlan.empty
    private(set) var isRunning = false
    private(set) var lastUsage: BrainUsage?
    private(set) var lastError: String?
    private(set) var lastToolLine: String?
    private(set) var sessionID = UUID().uuidString.lowercased()

    var onEvent: ((BrainEvent) -> Void)?

    private var model: BrainModel
    /// Snapshot of the settings this agent's transport was built from —
    /// the chat UI binds its provider/model pickers to it.
    private(set) var settings: AISettings
    private var writer: BrainRollout.Writer?
    private var mcpClients: [String: any BrainMCPTransport] = [:]
    private var mcpConnecting: Set<String> = []
    private var mcpToolInfos: [(server: String, name: String, description: String, schema: [String: Any])] = []
    /// Chat-scoped MCP switches: denied servers stay connected, but their tools
    /// are hidden from the model and rejected at dispatch. Guarded by `mcpLock`.
    private var deniedMCPServerIDs: Set<String> = []
    /// Single-flight connection pass (guarded by `mcpLock`). Chat kicks it from
    /// beginSession/resume and every turn awaits it before freezing the spec
    /// list; sharing one task is what keeps two passes from rebuilding
    /// `mcpToolInfos` over each other's results.
    private var mcpConnectTask: Task<Void, Never>?
    /// When the last pass ran. A dead server must not cost its handshake
    /// timeout before every single turn.
    private var mcpLastAttempt: Date?
    static let mcpRetryCooldown: TimeInterval = 30
    /// Per-server health, guarded by `mcpLock`. Read-only snapshots go to the UI
    /// and `/mcp`; the connection pass is the only writer.
    private var mcpHealth: [String: McpServerHealth] = [:]
    /// Last failure across all servers (guarded by `mcpLock`), for status
    /// surfaces that want one line instead of the whole map.
    private var mcpLastFailure: String?
    /// Serializes MCP state: the connection pass writes `mcpClients` /
    /// `mcpToolInfos` from its own Task while runLoop/statusText/toolContext/
    /// task-child copies read in parallel — unguarded Array/Dictionary access
    /// is UB (itemsLock §5.5 同款，锁内不含 await).
    private let mcpLock = NSLock()
    private var runTask: Task<Void, Never>?
    /// Resumable exec sessions (codex unified_exec session map).
    private let execSessions = BrainExecSessionRegistry()
    /// 本会话 rollout 的 originator（§5.9）：主 agent "moppet-brain"，任务子
    /// agent "moppet-brain-task"——侧栏按后者过滤。
    private var originator = "moppet-brain"
    /// 本 agent 作为任务子 agent 的归属标签（§5.7）：ApprovalCenter /
    /// UserInputCenter 的「等待你」派生据此归属到任务；主 agent 为 nil。
    private(set) var taskSource: String?
    /// Optional Work-only scope. Nil preserves the existing Chat/CLI behavior.
    private var workCodingScope: WorkCodingScope?

    var workCodingSource: String? { workCodingScope?.id }

    /// Configures this otherwise ordinary BrainAgent for the isolated Work lane.
    /// Called by WorkCodingRuntime only; no existing caller enables it implicitly.
    func configureWorkCoding(scope: WorkCodingScope, sessionID: String?) {
        workCodingScope = scope
        originator = BrainRollout.workCodingOriginator
        taskSource = scope.id
        if let sessionID { self.sessionID = sessionID }
    }

    /// A lock-consistent snapshot for WorkCodingRuntime; no model/session state
    /// is shared with another BrainAgent.
    func workRuntimeSnapshot() -> BrainWorkRuntimeSnapshot {
        itemsLock.lock()
        let history = items
        let currentPlan = plan
        let thoughts = reasoningNotes.map(\.text)
        let live = stateLock.withLock { (streamingText, isRunning, lastError) }
        itemsLock.unlock()
        return BrainWorkRuntimeSnapshot(
            sessionID: sessionID, items: history, plan: currentPlan,
            streamingText: live.0, isRunning: live.1,
            lastError: live.2, settings: settings, reasoning: thoughts,
            roots: workCodingScope?.roots ?? [URL(fileURLWithPath: cwd)])
    }

    /// UI 投影输入：历史 + 思维链。思维链**不写进 `items`**（合成 reasoning
    /// 项回放给 Responses 会被 400 拒收），但界面必须能看到「为什么这么做」。
    ///
    /// **主线程路径绝不能取 `itemsLock`**：后台写者在持锁时给 `items` 赋值会
    /// 同步触发 Observation → SwiftUI 图锁（`UpdateGroup.begin`），而主线程
    /// 正在 body/layout 中持图锁——两边互等就是锁序反转。实测发送「清理电脑」
    /// 后主线程整秒卡在 `itemsLock` 上，鼠标转圈。这里只读**无锁快照**并观察
    /// 一个 Int 版本号；快照由写者在锁外 `publishDisplay()` 发布。
    func displayItems() -> [BrainResponseItem] {
        _ = displayRevision   // 观察依赖（只读 Int，不取任何锁）
        displayCacheLock.lock()
        defer { displayCacheLock.unlock() }
        return displayCacheValue
    }

    /// 写侧快照发布：必须在 **itemsLock 之外**调用。
    /// 先短暂取 itemsLock 拷贝数组（读取不会触发通知），再写快照区
    /// （`displayCacheLock` 内没有任何 Observation/SwiftUI 调用），最后在
    /// 无锁状态下 bump `displayRevision` —— 后台与主线程的加锁方向永远单向。
    private func publishDisplay() {
        let (history, notes) = itemsLock.withLock { (items, reasoningNotes) }
        var projected = history
        // 从后往前插，前面的下标才不会因为插入而漂移。
        for note in notes.reversed() {
            let index = Self.resolvedInsertIndex(for: note, in: history)
            projected.insert(.reasoning(summary: note.text), at: min(index, projected.count))
        }
        displayCacheLock.lock()
        displayCacheValue = projected
        displayCacheLock.unlock()
        displayRevision &+= 1
    }

    /// 思维链在历史里的插入位置。
    ///
    /// 旧实现直接 clamp `afterIndex`，一旦压缩/删除中间条目，它指向的内容
    /// 已经变了，思考行会漂到错误的一轮后面。锚点是产生时上一条条目的内容
    /// 哈希：先找离 `afterIndex` 最近的同名条目；找不到（内容被删）再退回
    /// 原来的 clamp 行为，所以旧 note（`anchorBefore == nil`）不受影响。
    static func resolvedInsertIndex(for note: BrainReasoningNote,
                                    in items: [BrainResponseItem]) -> Int {
        let fallback = min(max(note.afterIndex, 0), items.count)
        guard let anchor = note.anchorBefore else { return fallback }
        let upper = min(fallback, items.count)
        if upper > 0 {
            for index in stride(from: upper - 1, through: 0, by: -1)
            where AssistantTranscriptProjector.anchorHash(for: items[index]) == anchor {
                return index + 1
            }
        }
        if let index = items.firstIndex(where: {
            AssistantTranscriptProjector.anchorHash(for: $0) == anchor
        }) {
            return index + 1
        }
        return fallback
    }

    /// 保护 isRunning / loopGeneration 的读写（§5.3）：submit 是非隔离 async
    /// （SE-0338 切到全局并发执行器），guard→占位之间含文件 I/O，两个并发
    /// 调用方可同时通过裸 guard——原子占位的前提是状态位自身受锁。
    private let stateLock = NSLock()
    /// Work cancellation permanently closes admission under the claim lock.
    /// Ordinary Chat agents remain reusable after Stop.
    private var workRetired = false

    // MARK: Growth instrumentation (P2, design doc §5.6)

    /// Turn-level signals for `TurnOutcome`. These are plain observations of
    /// what the loop already does — no extra model calls, no extra I/O on the
    /// hot path. Recording is gated by `GrowthSettings.enabled` at write time.
    private var turnStartedAt = Date()
    private var turnPrompt = ""
    private var turnIndex = 0
    private var lastUserPrompt = ""
    private var lastUserAt: Date?
    private var previousIntent: IntentClass?
    /// The user repeated themselves inside two minutes — the previous turn
    /// did not land. Set at submit time, consumed by the current turn.
    private var reAskedThisTurn = false
    /// The user is correcting the last answer ("不对，我说的是…") — §5.7
    /// trigger ③, the only trigger that needs no inference at all.
    private var correctedThisTurn = false

    /// Offline runners supply isolated settings without consulting user credentials.
    static var debugSettingsOverride: AISettings?

    init(model: BrainModel? = nil, settings explicitSettings: AISettings? = nil) {
        let settings: AISettings
        #if DEBUG
        settings = explicitSettings ?? Self.debugSettingsOverride ?? AISettings.load()
        #else
        settings = explicitSettings ?? AISettings.load()
        #endif
        self.settings = settings
        if let model {
            self.model = model
        } else {
            self.model = Self.defaultModel(settings, webSearch: false)
        }
    }

    /// Provider layer: swift-ai-sdk for every vendor, except the ChatGPT
    /// subscription backend which speaks the Responses API only and gets a
    /// dedicated transport (CodexSubscription.ResponsesModel).
    static func defaultModel(_ settings: AISettings, webSearch: Bool = false) -> BrainModel {
        if settings.vendor.usesCodexResponsesTransport {
            // Stored access tokens die after ~1h; the refresh token (kept
            // since this round) renews them transparently. Fall back to the
            // in-memory value when there is nothing persisted.
            let stored = APIKeyStore.read(for: .codex) ?? ""
            let token = settings.apiKey.isEmpty ? stored : settings.apiKey
            return CodexSubscription.ResponsesModel(
                accessToken: token,
                model: settings.model.isEmpty ? CodexSubscription.defaultModel : settings.model,
                webSearch: webSearch)
        }
        return SDKChatModel(settings: settings)
    }

    func swapModel(_ model: BrainModel) {
        stateLock.withLock { self.model = model }
    }

    /// Chat capability panel: hide and reject these MCP servers for subsequent
    /// turns without tearing down live clients. Empty means everything is on.
    func setDeniedMCPServerIDs(_ ids: Set<String>) {
        mcpLock.withLock { deniedMCPServerIDs = ids }
    }

    /// Rebuild the transport from `newSettings` (or persisted settings) —
    /// provider/model switching cascades here; the next turn uses it.
    func refreshModel(settings newSettings: AISettings? = nil) {
        let s = newSettings ?? AISettings.load()
        let rebuilt = Self.defaultModel(s, webSearch: webSearchEnabled)
        stateLock.withLock {
            self.settings = s
            self.model = rebuilt
        }
        if s.vendor == .codex {
            // Keep the model menu on the account's real catalog (throttled
            // inside; silent when offline / token missing) and renew an
            // expired access token in the background so the next turn starts
            // with a usable one.
            Task {
                _ = await CodexSubscription.validAccessToken()
                await CodexSubscription.refreshModels()
            }
        }
    }

    /// Toggling hosted web search rebuilds the transport (the flag rides on
    /// the Responses request, so mid-session flips apply next turn).
    func setWebSearch(_ enabled: Bool) {
        webSearchEnabled = enabled
        refreshModel()
    }

    var writerExists: Bool { writer != nil }

    // MARK: - Lifecycle

    func beginSession() {
        let meta = BrainRollout.SessionMeta(
            id: sessionID,
            timestamp: Date(),
            cwd: cwd,
            originator: originator,
            cliVersion: "1.0.0",
            instructions: nil,
            // §5.12: stamp WHICH harness produced this session at open time.
            // Without it, "this version performs worse" can only be guessed —
            // the per-turn outcome also carries the fingerprint, but the meta
            // is the authoritative anchor for a session's whole lifetime.
            harnessFingerprint: workCodingScope == nil
                ? GrowthLedger.shared.fingerprint(HarnessStore.load()) : nil
        )
        writer = BrainRollout.Writer(meta: meta)
        writer?.append(context: turnContext)
        if mcpEnabled { kickMCPConnect() }
    }

    var turnContext: BrainTurnContext {
        BrainTurnContext(cwd: cwd, sandboxMode: sandboxMode,
                         approvalPolicy: approvalPolicy, model: modelDescription,
                         networkAccess: networkAccess, writableRoots: writableRoots,
                         startedAt: Date())
    }

    private var modelDescription: String {
        switch model {
        case let sdk as SDKChatModel: return sdk.settings.model
        case let responses as CodexSubscription.ResponsesModel: return responses.model
        default: return "scripted"
        }
    }

    func resume(sessionID: String) {
        guard let session = BrainRollout.load(sessionID: sessionID) else {
            lastError = "session not found: \(sessionID)"
            return
        }
        resume(sessionID: sessionID, session: session)
    }

    /// Resume from an already-decoded snapshot. A session switch used to load
    /// and JSON-decode the whole rollout three times on the main thread (once
    /// in ChatSessionStore.resume, once in makeAgent, once here) — large
    /// sessions with base64 tool output could freeze the entire UI for seconds.
    func resume(sessionID: String, session: BrainRollout.Session) {
        self.sessionID = sessionID
        items = session.items
        publishDisplay()
        if let context = session.lastTurnContext {
            cwd = context.cwd
            sandboxMode = context.sandboxMode
            approvalPolicy = context.approvalPolicy
            if let network = context.networkAccess { networkAccess = network }
            if let roots = context.writableRoots { writableRoots = roots }
        }
        // Restore the last persisted plan (plan items are appended on every
        // update_plan call; the newest one wins).
        if case .plan(let steps)? = items.last(where: {
            if case .plan = $0 { return true }
            return false
        }) {
            plan = BrainPlan(steps: steps)
        }
        writer = BrainRollout.Writer(meta: session.meta)
        writer?.append(context: turnContext)
        // Resuming never "begins" a session, so the beginSession kick above did
        // not run: a reopened conversation used to offer the model no `mcp__*`
        // tools for its whole lifetime.
        if mcpEnabled { kickMCPConnect() }
    }

    // MARK: - Durable A2UI decisions

    /// Persist before changing memory or allowing the UI to submit the action.
    /// Lock order is itemsLock -> Writer.appendLock; display publication and
    /// observable error feedback happen after releasing the transcript lock.
    @discardableResult
    func recordA2UISelection(sessionID: String, at index: Int, expectedContent: String,
                            blockIndex: Int, source: String, selection: A2UICardSelection) -> Bool {
        var persistenceError: String?
        let saved = itemsLock.withLock { () -> Bool in
            guard self.sessionID == sessionID else { return false }
            // Chat passes the display projection's index, which includes
            // reasoning notes absent from persisted items. Map by position,
            // never by matching text (two cards may have identical content).
            var projectedIndices: [Int?] = items.indices.map { $0 }
            for note in reasoningNotes.reversed() {
                let insertion = Self.resolvedInsertIndex(for: note, in: items)
                projectedIndices.insert(nil, at: min(insertion, projectedIndices.count))
            }
            guard projectedIndices.indices.contains(index), let itemIndex = projectedIndices[index],
                  items[itemIndex] == .message(role: "assistant", content: expectedContent),
                  let replacement = A2UICardState.selecting(
                    in: expectedContent, blockIndex: blockIndex,
                    expectedSource: source, selection: selection) else { return false }
            guard let writer, writer.sessionID == sessionID else {
                persistenceError = "会话记录不可用，请重新打开会话后重试。"
                return false
            }
            guard writer.appendChecked(.messageReplacement(
                index: itemIndex, expectedContent: expectedContent, replacement: replacement), history: items) else {
                persistenceError = writer.lastAppendError ?? "无法写入会话记录。"
                return false
            }
            items[itemIndex] = .message(role: "assistant", content: replacement)
            return true
        }
        if let persistenceError {
            lastError = "选择尚未保存，未发送操作：\(persistenceError)"
        }
        if saved {
            if lastError?.hasPrefix("选择尚未保存，未发送操作：") == true { lastError = nil }
            publishDisplay()
        }
        return saved
    }

    // MARK: - MCP

    /// Read-only health snapshot. Takes `mcpLock` only long enough to copy the
    /// dictionary and never starts a connection, so SwiftUI may call it on the
    /// main thread.
    func mcpHealthSnapshot() -> [String: McpServerHealth] {
        mcpLock.withLock { mcpHealth }
    }

    /// One-line explanation of the most recent MCP failure, if any.
    var lastMCPFailureReason: String? {
        mcpLock.withLock { mcpLastFailure }
    }

    private func recordMCPFailure(_ name: String, _ error: Error) {
        recordMCPFailure(name, reason: error.localizedDescription)
    }

    private func recordMCPFailure(_ name: String, reason: String) {
        let retryAfter = Date().addingTimeInterval(Self.mcpRetryCooldown)
        mcpLock.withLock {
            mcpHealth[name] = .failed(reason: reason, retryAfter: retryAfter)
            mcpLastFailure = "\(name): \(reason)"
        }
    }

    func connectMCP() async {
        // Rebuild from the live client set instead of append/clear: Chat's
        // beginSession connect and Work's explicit pre-submit prepare can
        // overlap, and a stale clear would leave the model with no tools.
        var infos: [(server: String, name: String, description: String, schema: [String: Any])] = []

        // Apply the frozen Work allowlist before even constructing a transport;
        // Chat has no Work scope and retains its historical unrestricted behavior.
        let workScope = workCodingScope
        let stdioConfigs = BrainMCPClient.loadConfig().filter {
            workScope?.allowsMCPServer($0.key) ?? true
        }
        let httpConfigs = MCPHTTPClient.loadConfig().filter {
            workScope?.allowsMCPServer($0.key) ?? true
        }
        // A configured server that is not connected yet is "connecting" for the
        // duration of this pass (including the cooldown wait before a retry).
        let configuredNames = Set(stdioConfigs.map { $0.key })
            .union(httpConfigs.map { $0.key })
        mcpLock.withLock {
            for name in configuredNames where mcpClients[name] == nil {
                mcpHealth[name] = .connecting
            }
        }

        func claim(_ name: String) -> Bool {
            mcpLock.withLock {
                guard mcpClients[name] == nil, !mcpConnecting.contains(name) else { return false }
                mcpConnecting.insert(name)
                return true
            }
        }
        func release(_ name: String) {
            _ = mcpLock.withLock { mcpConnecting.remove(name) }
        }

        for (name, config) in stdioConfigs {
            let client: any BrainMCPTransport
            var freshTools: [BrainMCPClient.ToolInfo]?
            if let existing = mcpLock.withLock({ mcpClients[name] as? BrainMCPClient }) {
                client = existing
            } else {
                guard claim(name) else { continue }
                defer { release(name) }
                let created: BrainMCPClient
                do {
                    created = try BrainMCPClient(serverName: name, config: config)
                } catch {
                    recordMCPFailure(name, error)
                    continue
                }
                do {
                    try await created.initialize()
                    let tools = try await created.listToolInfos()
                    mcpLock.withLock {
                        mcpClients[name] = created
                        mcpHealth[name] = .ready(toolCount: tools.count)
                    }
                    emit(.toolStarted(name: "mcp:\(name)", callID: "-"))
                    emit(.toolFinished(name: "mcp:\(name) connected (\(tools.count) tools)",
                                       callID: "-", output: "", isError: false))
                    freshTools = tools
                } catch {
                    recordMCPFailure(name, error)
                    continue // A failed server never blocks the brain.
                }
                client = created
            }
            let tools: [BrainMCPClient.ToolInfo]
            if let freshTools {
                tools = freshTools
            } else {
                tools = (try? await client.listToolInfos()) ?? []
            }
            for tool in tools {
                infos.append((name, tool.name, tool.description, tool.schema))
            }
        }

        // HTTP servers configured in the Capabilities page were previously
        // only usable by that page and --mcp-client. The tool loop needs them
        // too, otherwise a configured MCP server never produces a tool call.
        for (name, endpoint) in httpConfigs {
            let client: any BrainMCPTransport
            var freshTools: [BrainMCPClient.ToolInfo]?
            if let existing = mcpLock.withLock({ mcpClients[name] as? BrainMCPHTTPTransport }) {
                client = existing
            } else {
                guard claim(name) else { continue }
                defer { release(name) }
                do {
                    let created = try await MCPHTTPClient.connectTransport(url: endpoint)
                    let tools = try await created.listToolInfos()
                    mcpLock.withLock {
                        mcpClients[name] = created
                        mcpHealth[name] = .ready(toolCount: tools.count)
                    }
                    emit(.toolStarted(name: "mcp:\(name)", callID: "-"))
                    emit(.toolFinished(name: "mcp:\(name) connected (\(tools.count) tools)",
                                       callID: "-", output: "", isError: false))
                    freshTools = tools
                    client = created
                } catch {
                    recordMCPFailure(name, error)
                    continue // A failed server never blocks the brain.
                }
            }
            let tools: [BrainMCPClient.ToolInfo]
            if let freshTools {
                tools = freshTools
            } else {
                tools = (try? await client.listToolInfos()) ?? []
            }
            for tool in tools {
                infos.append((name, tool.name, tool.description, tool.schema))
            }
        }

        mcpLock.withLock {
            mcpToolInfos = infos
            // The tool list is the authoritative count; a connected server whose
            // cached client was reused above never re-emitted "connected".
            var counts: [String: Int] = [:]
            for info in infos { counts[info.server, default: 0] += 1 }
            for name in mcpClients.keys {
                mcpHealth[name] = .ready(toolCount: counts[name] ?? 0)
            }
        }
    }

    /// Starts (or joins) this agent's one MCP connection pass, without waiting.
    ///
    /// Re-runs when the configured server set grew (the Capabilities page can
    /// add one mid-session) but never on every turn: a pass that just failed
    /// waits out `mcpRetryCooldown` first.
    @discardableResult
    private func kickMCPConnect() -> Task<Void, Never>? {
        let (inFlight, connected) = mcpLock.withLock {
            (mcpConnectTask, Set(mcpClients.keys))
        }
        if let inFlight { return inFlight }
        let configured = Set(BrainMCPClient.loadConfig().keys)
            .union(MCPHTTPClient.loadConfig().keys)
        guard !configured.subtracting(connected).isEmpty else { return nil }
        if let last = mcpLock.withLock({ mcpLastAttempt }),
           Date().timeIntervalSince(last) < Self.mcpRetryCooldown { return nil }
        // Re-check under the lock: two turns may pass the guard above together.
        return mcpLock.withLock { () -> Task<Void, Never>? in
            if let inFlight = mcpConnectTask { return inFlight }
            let started = Task { [weak self] in
                guard let self else { return }
                await self.connectMCP()
                self.mcpLock.withLock {
                    self.mcpLastAttempt = Date()
                    self.mcpConnectTask = nil
                }
            }
            mcpConnectTask = started
            return started
        }
    }

    /// Chat-side guarantee: the MCP tools exist BEFORE the turn freezes its
    /// spec list (the list is fixed for the whole turn, so a connection that
    /// lands after the first model round only helps the NEXT message).
    ///
    /// Work already awaits `connectMCP()` before submit; Chat relied on
    /// beginSession's fire-and-forget pass instead, which a resumed session
    /// never ran and a fresh one raced — the model then answered "use
    /// clickhouse" by shelling out (`which clickhouse`, `find /`) while
    /// `mcp__clickhouse__*` sat unused.
    ///
    /// The wait is bounded: a wedged server may delay one answer, it may not
    /// own it. The pass keeps running in the background either way, so its
    /// tools are there for the next turn.
    @discardableResult
    func prepareMCP(timeout: TimeInterval = BrainAgent.mcpPrepareTimeout) async -> Bool {
        guard mcpEnabled, let task = kickMCPConnect() else {
            return mcpLock.withLock { !mcpToolInfos.isEmpty }
        }
        await Self.awaitFirst(timeout: timeout) { await task.value }
        return mcpLock.withLock { !mcpToolInfos.isEmpty }
    }

    /// How long a turn waits for MCP before answering without those tools.
    static let mcpPrepareTimeout: TimeInterval = 8

    /// Resumes exactly once — the work and the timeout race on it.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        func resume() {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume()
        }
    }

    /// `work` or `timeout`, whichever lands first. The loser's resume is a
    /// no-op, and nothing here cancels `work` — it is still needed.
    private static func awaitFirst(timeout: TimeInterval,
                                   _ work: @escaping @Sendable () async -> Void) async {
        let seconds = max(0.1, timeout)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task {
                await work()
                once.resume()
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                once.resume()
            }
        }
    }

    /// Chat only: name the connected servers and their tools in the developer
    /// channel. The system prompt only says "use connected MCP servers" — with
    /// no naming hint the model reached for the shell instead of the tool that
    /// was already in its spec list.
    static func mcpUsageNote(
        _ tools: [(server: String, name: String, description: String, schema: [String: Any])]
    ) -> String {
        let grouped = Dictionary(grouping: tools) { $0.server }
        let lines = grouped.keys.sorted().map { server -> String in
            let names = grouped[server, default: []].map(\.name).sorted()
            return "- \(server): " + names.joined(separator: ", ")
        }
        return L("Connected MCP tools (call names are mcp__<server>__<tool>; call them directly):")
            + "\n" + lines.joined(separator: "\n") + "\n"
            + L("When the user names an MCP service, data source or database, call these tools — do not guess with the shell or hunt for local processes.")
    }

    // MARK: - Submit a turn (the core loop)

    /// Submit a user turn. `images` are data URLs of user-attached images
    /// (codex UserInput::Image / TUI paste); they enter the transcript as
    /// image items so every transport can re-encode them natively.
    func submit(_ text: String, images: [String] = []) async {
        await trySubmit(text, images: images)
    }

    /// 原子占位版 submit（设计文档 §5.3）：占位失败返回 false（不产生任何
    /// 副作用），成功语义与原 submit 完全一致。submit 是非隔离 async
    /// （SE-0338 切到全局并发执行器），原 guard→`isRunning = true` 之间含
    /// beginSession/写 rollout 的文件 I/O——两个并发调用方可同时通过 guard，
    /// 形成下方注释所述的历史事故形态；占位提前到任何 await / 文件 I/O 之前。
    /// 唯一的占位后返回路径是「启动前校验」：占位→启动窗口内被 cancel()/
    /// compactNow 抢占（generation 被外部 bump）时放弃启动并返回 false——
    /// 此时 rollout 已写入 user 行（与 mid-turn 取消同形），isRunning 由
    /// cancel 清位、不在此重复回滚。
    @discardableResult
    func trySubmit(_ text: String, images: [String] = []) async -> Bool {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty || !images.isEmpty else { return false }
        // withLock：async-safe 的 scoped locking（临界区内无挂起点，语义与
        // lock/unlock 对完全一致）。check-and-set 必须同一临界区——占位
        // 与抢占之间不能留窗口。
        // Claim 纪元：generation 递增与占位同一临界区——cancel()/compactNow
        // 的 defer 在「占位→启动」窗口内 bump generation 即令本 claim 失效，
        // 启动前校验据此放弃本次 turn。否则被取消的 turn 照常执行且 runTask
        // 句柄被下一次提交覆盖，形成双 runLoop 并发（streamingText 无锁交叉
        // 写、rollout 行交错，Stop 再也停不掉第一个 loop）。
        let claim = stateLock.withLock { () -> (generation: Int, model: BrainModel, settings: AISettings,
                                               sessionID: String, mode: BrainChatContext.Mode)? in
            guard !isRunning, !workRetired,
                  workCodingScope == nil || !Task.isCancelled else { return nil }
            isRunning = true   // ← 在任何 await / 文件 I/O 之前完成占位
            loopGeneration += 1
            return (loopGeneration, model, settings, sessionID, workCodingScope == nil ? .chat : .work)
        }
        guard let claim else { return false }
        let generation = claim.generation
        // Freeze the resolved window as well as the transport: provider metadata
        // and model pickers may change while MCP/preparation/streaming suspends.
        var submittedSettings = claim.settings
        let submittedModel: BrainModel
        if let sdk = claim.model as? SDKChatModel {
            var transportSettings = sdk.settings
            transportSettings.contextWindowOverride = sdk.settings.contextWindowTokens
            submittedSettings = transportSettings
            submittedModel = SDKChatModel(settings: transportSettings)
        } else {
            submittedSettings.contextWindowOverride = claim.settings.contextWindowTokens
            submittedModel = claim.model
        }
        let settingsSnapshot = submittedSettings
        // The user is here: any background self-improvement yields instantly.
        BrainActivity.touch()
        Evolver.shared.cancel()
        // Commit the claim's context/input as one batch, serialized with
        // cancel. Lock order remains itemsLock -> short stateLock; beginSession
        // and rollout writes run after the stateLock epoch check has released.
        let currentStart = itemsLock.withLock { () -> Int? in
            guard ownsLoop(generation) else { return nil }
            if writer == nil { beginSession() }
            writer?.append(context: turnContext)
            beginTurn(prompt: text)
            let start = items.count
            let inputItems: [BrainResponseItem] = [.message(role: "user", content: text)]
                + images.map { .imageItem(callID: "user", dataURL: $0) }
            items.append(contentsOf: inputItems)
            for item in inputItems { writer?.append(item: item) }
            return start
        }
        guard let currentStart else { return false }
        publishDisplay()
        // Never echo the user's question into the pet bubble — it's their
        // own words; show agent-side state instead (hideAfter 0 keeps the
        // bubble until the first delta/tool event replaces it).
        guard ownsLoop(generation) else { return false }
        if announcesToPet {
            PetBus.shared.say(L("Thinking…"), state: .thinking, hideAfter: 0)
        }

        guard updateLoopState(generation, { lastError = nil }),
              ownsLoop(generation) else { return false }
        emit(.turnStarted)

        // 启动前校验与句柄安装同一临界区。失去 claim 的旧 submit 直接
        // 放弃，不回写 lastError，不清除新 claim 的 flag/句柄。
        let handle = stateLock.withLock { () -> Task<Void, Never>? in
            guard loopGeneration == generation, !workRetired else { return nil }
            let task = Task {
                await runLoop(generation: generation, currentStart: currentStart, query: text,
                              model: submittedModel, settings: settingsSnapshot,
                              sessionID: claim.sessionID, mode: claim.mode)
                // Only the CURRENT loop owns the flag/handle — a cancelled-but-
                // still-unwinding stale loop must not clobber a newer submit's
                // state (that's how double runLoops used to interleave).
                // 锁内复查 generation：杜绝「compare 通过 → cancel/新 claim
                // 落入 → 清掉他人句柄/flag」的窄窗（句柄覆盖是缺陷⑤形态）。
                let settled = self.stateLock.withLock { () -> Bool in
                    guard generation == self.loopGeneration else { return false }
                    self.isRunning = false
                    self.runTask = nil
                    return true
                }
                // 可靠空闲信号（§5.3/§5.4）：flag 归位之后同步 emit——人车道
                // 续发唯一驱动源。stale loop（generation 不匹配）不 emit。
                if settled { self.emit(.turnSettled) }
            }
            runTask = task
            // Retain this exact installed task under the same lock. cancel()
            // may clear runTask immediately after unlock, but cannot erase
            // the caller's obligation to await the executor it just started.
            return task
        }
        guard let handle else {
            // 补一发空闲信号：cancel()/compactNow 自身的 .turnSettled 发出时，
            // 在途 flush 还挂在占位 await 上——没有这一发，被放弃 turn 涉及
            // 的队列要等下一次无关事件才续发。
            emit(.turnSettled)
            return false
        }
        await handle.value
        return true
    }

    /// Claim/run epoch — bumped at trySubmit claim（与 isRunning 占位同一临
    /// 界区）以及 cancel()/compactNow 的 defer：让 stale（被取消）的占位或
    /// loop 检测到自己已不再拥有会话状态。
    private var loopGeneration = 0

    func cancel() {
        // Work retires this agent on cancellation. Seal only its exec registry
        // before taking transcript locks so a concurrent launch is either
        // refused or registered for termination and the later async drain.
        // Chat keeps its reusable registry and ordinary synchronous stopAll().
        if workCodingScope != nil {
            // Close admission before waiting for transcript I/O. A submit
            // either claimed earlier (and loses its epoch below) or is refused.
            stateLock.withLock { workRetired = true }
            execSessions.beginShutdown()
        }
        // Serialize cancellation with transcript commits. Lock order is
        // itemsLock -> short stateLock; no I/O or callbacks under stateLock.
        let handle = itemsLock.withLock { () -> Task<Void, Never>? in
            let task = stateLock.withLock { () -> Task<Void, Never>? in
                loopGeneration += 1
                isRunning = false
                let task = runTask
                runTask = nil
                streamingText = ""
                lastToolLine = nil
                lastError = BrainAgent.cancelledError
                return task
            }
            // Close only unpaired calls, once, before a new loop can snapshot
            // history. Already committed real results remain intact. The old
            // group will fail the epoch check and cannot append a duplicate.
            var openCalls: [String] = []
            for item in items {
                switch item {
                case .functionCall(let id, _, _): openCalls.append(id)
                case .functionCallOutput(let id, _): openCalls.removeAll { $0 == id }
                default: break
                }
            }
            for id in Set(openCalls).sorted() {
                let item = BrainResponseItem.functionCallOutput(
                    callID: id,
                    output: "error: task cancelled; tool execution may have started; verify effects before retrying")
                items.append(item)
                writer?.append(item: item)
            }
            return task
        }
        publishDisplay()
        handle?.cancel()
        execSessions.stopAll()
        if announcesToPet {
            PetBus.shared.settle()
        }
        // 清 flag 后同步 emit（§5.3 三个清 flag 点之二）：Stop 后人车道若还有
        // 排队消息由此续发（stopEverything 会先清队列，续发为 no-op）。
        emit(.turnSettled)
    }

    /// Work-only direct-process fence, called after stopping/awaiting the model
    /// executor. Cancellation of the calling Swift task does not bypass it.
    /// This does not promise descendant-process termination or complete late
    /// tool output: cancelled loops intentionally discard transcript commits.
    func awaitWorkExecutionDrain() async {
        guard workCodingScope != nil else { return }
        await execSessions.stopExecSessionsAndWait()
    }

    deinit {
        execSessions.stopAll()
    }

    /// codex /compact parity — when the transcript outgrows the window, keep
    /// the opening user goal + recent tail, replacing the middle with a
    /// compact marker so long sessions stay within budget.
    var compactThreshold: Int = 80
    var compactKeepTail: Int = 40

    /// Truncation must never split a function_call from its
    /// function_call_output: an orphan output makes the Responses API 400
    /// on EVERY later turn of the session. Sweep the final list so calls
    /// without outputs (and outputs without calls) are dropped.
    static func pairingSafe(_ input: [BrainResponseItem]) -> [BrainResponseItem] {
        var result: [BrainResponseItem] = []
        var openCalls = Set<String>()
        for item in input {
            switch item {
            case .functionCall(let callID, _, _):
                openCalls.insert(callID)
                result.append(item)
            case .functionCallOutput(let callID, _):
                if openCalls.contains(callID) {
                    openCalls.remove(callID)
                    result.append(item)
                }   // orphan output: silently dropped by the truncation
            default:
                result.append(item)
            }
        }
        if !openCalls.isEmpty {
            result.removeAll { item in
                if case .functionCall(let callID, _, _) = item { return openCalls.contains(callID) }
                return false
            }
        }
        return result
    }

    func compactHistoryIfNeeded() {
        // 整体换血纳入 itemsLock（§5.5）：ingest 写点并行后，无锁换血与
        // append 并发是 UB。锁内只做内存操作；UI 快照发布在锁外（见
        // publishDisplay 的锁序说明）。
        let changed = itemsLock.withLock { () -> Bool in
            guard items.count > compactThreshold else { return false }
            let head = items.prefix(2)   // first user goal + first reply
            let tail = items.suffix(compactKeepTail)
            let dropped = items.count - head.count - tail.count
            var compacted = Array(head)
            compacted.append(.message(
                role: "user",
                content: "[context compacted: \(dropped) earlier exchange(s) summarized away — rely on the plan and recent history]"
            ))
            compacted.append(contentsOf: tail)
            items = Self.pairingSafe(compacted)
            writer?.append(item: .message(
                role: "user",
                content: "[history compacted: \(dropped) items]"))
            return true
        }
        if changed { publishDisplay() }
    }

    /// Manual compaction prepares durable request metadata; the transcript is retained.
    /// Native Responses compaction is preferred when the adapter supports it.
    @discardableResult
    func compactNow() async -> String {
        guard !itemsLock.withLock({ items.isEmpty })
        else { return "nothing to compact (empty session)" }
        // check-and-set 收进 stateLock（§5.3/§7）：compact 的 isRunning 置位与
        // trySubmit 原子占位互斥，同一窗口不再有两个写者能各自过 guard。
        // compact 也是一次 claim：generation bump 与占位同一临界区，并记下
        // 自己的 epoch——占位纪律与 trySubmit 对齐。
        let claim = stateLock.withLock { () -> Int? in
            guard !isRunning else { return nil }
            isRunning = true
            loopGeneration += 1
            return loopGeneration
        }
        guard let compactGeneration = claim
        else { return "wait for the current turn to finish first" }
        defer {
            // 清位前锁内复查所有权（对齐 trySubmit 收尾的纪律）：模型 await
            // 期间 Stop/切会话/关窗触发 cancel() 清位后，用户的下一条消息会
            // 正常占位并启动新 loop（启动校验早已通过）——此时无条件 bump+
            // 清位是从背后拆台：新 loop 的收尾因 generation 不匹配拒绝清位，
            // isRunning 却已被这里清掉，下一次 submit 再过 guard → 同一
            // agent 两个并发 runLoop（streamingText 交叉写、rollout 交错）。
            // generation 未变 = 占位→收尾窗口无人 cancel、无新 claim，清位
            // 才安全。
            let owned = stateLock.withLock { () -> Bool in
                guard loopGeneration == compactGeneration else { return false }
                isRunning = false
                return true
            }
            // 清 flag 后同步 emit（§5.3 三个清 flag 点之三，rev.3 #2）：
            // /compact 持 isRunning 数秒，期间入队的人消息由此续发。
            // 丢了所有权的 defer 不得 emit——活 turn 中途的 turnSettled 是
            // 假空闲信号。
            if owned { emit(.turnSettled) }
        }
        let history = itemsLock.withLock { items }
        let snapshot = stateLock.withLock { (model, settings, sessionID) }
        do {
            return try await BrainContextPreparation.compactForStorage(
                model: snapshot.0, history: history,
                budget: BrainContextBudget(windowTokens: snapshot.1.contextWindowTokens),
                sessionID: snapshot.2,
                system: BrainInstructions.systemPrompt(cwd: cwd, sandboxMode: sandboxMode,
                    approvalPolicy: approvalPolicy, networkAccess: networkAccess),
                developer: BrainInstructions.assembleDeveloperMessage(cwd: cwd),
                isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.itemsLock.withLock {
                        self.ownsLoop(compactGeneration) && self.sessionID == snapshot.2 && self.items == history
                    }
                })
        } catch {
            return "compaction failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Chat slash-command helpers (TUI commands, chat-UI equivalents)

    /// `/status` — session configuration + token usage (codex slash_dispatch).
    var statusText: String {
        // 锁内快照（§5.5）：connectMCP 并行写 mcpClients 时不能裸读。
        let connectedServers = mcpLock.withLock { mcpClients.keys.sorted() }
        var lines = [
            "session: \(sessionID)",
            "provider: \(settings.vendor.rawValue)",
            "model: \(modelDescription)",
            "cwd: \(cwd)",
            "sandbox: \(sandboxMode.rawValue)" +
                (sandboxMode == .workspaceWrite ? " (network \(networkAccess ? "on" : "off"))" : ""),
            "approval: \(approvalPolicy.rawValue)",
            "web_search: \(webSearchEnabled && settings.vendor.usesCodexResponsesTransport ? "on" : "off")",
            "mcp: \(connectedServers.isEmpty ? "none" : connectedServers.joined(separator: ", "))",
        ]
        if let usage = lastUsage {
            lines.append("tokens (last turn): \(usage.inputTokens) in + \(usage.outputTokens) out = \(usage.totalTokens)")
        }
        let running = execSessions.list()
        if !running.isEmpty {
            lines.append("exec sessions: \(running.count) (\(running.filter(\.running).count) running)")
        }
        // 锁内快照（§5.5）：ingest 并行后 items.count 不能裸读。
        itemsLock.lock()
        let itemCount = items.count
        itemsLock.unlock()
        let budget = BrainContextBudget(windowTokens: settings.contextWindowTokens)
        lines.append("context window: \(budget.windowTokens) tokens\(settings.hasExplicitContextWindow ? "" : " (fallback estimate)"); input budget: \(budget.inputLimit); output reserve: \(budget.outputTokens)")
        lines.append("transcript: \(itemCount) items (full history retained; request context selected per turn)")
        return lines.joined(separator: "\n")
    }

    /// `/mcp` — connected servers, their tools and resource availability.
    var mcpStatusText: String {
        let (clients, allTools, health) = mcpLock.withLock {
            (mcpClients, mcpToolInfos, mcpHealth)
        }
        guard !clients.isEmpty else {
            var lines = ["no MCP servers connected — configure ~/.moppet/brain/mcp.json (stdio) "
                         + "or mcp-http.json (HTTP)"]
            for name in health.keys.sorted() {
                guard let status = health[name] else { continue }
                lines.append(mcpHealthLine(name, status))
            }
            return lines.joined(separator: "\n")
        }
        var lines: [String] = []
        for name in clients.keys.sorted() {
            let tools = allTools.filter { $0.server == name }
            lines.append("\(name): \(tools.count) tools" +
                (tools.isEmpty ? "" : " (" + tools.map(\.name).sorted().joined(separator: ", ") + ")"))
        }
        // A server that failed while another connected would otherwise vanish
        // from the status surface exactly when its missing tools matter.
        for name in health.keys.sorted() where clients[name] == nil {
            guard let status = health[name] else { continue }
            lines.append(mcpHealthLine(name, status))
        }
        lines.append("resources: list_mcp_resources / read_mcp_resource available")
        return lines.joined(separator: "\n")
    }

    private func mcpHealthLine(_ name: String, _ status: McpServerHealth) -> String {
        switch status {
        case .failed(let reason, let retryAfter):
            let retry = retryAfter.map {
                " (retry after \(ISO8601DateFormatter().string(from: $0)))"
            } ?? ""
            return "\(name): failed — \(reason)\(retry)"
        case .connecting:
            return "\(name): connecting"
        case .ready(let count):
            return "\(name): ready (\(count) tools)"
        }
    }

    /// `/ps` — live exec sessions (codex background terminals).
    var execSessionsText: String {        let list = execSessions.list()
        guard !list.isEmpty else { return "no exec sessions" }
        return list.map { snapshot in
            "\(snapshot.id)  \(snapshot.running ? "running" : "exited(\(snapshot.exitCode.map(String.init) ?? "?"))")  \(snapshot.command.prefix(60))"
        }.joined(separator: "\n")
    }

    /// `/stop` — terminate sessions (all, or one by id). Returns what ran.
    @discardableResult
    func stopExecSessions(id: String? = nil) -> String {
        let stopped = execSessions.stop(id: id)
        guard !stopped.isEmpty else { return id.map { "no such session: \($0)" } ?? "no exec sessions" }
        return "stopped: \(stopped.joined(separator: ", "))"
    }

    /// `/export` — write the transcript as Markdown (codex /export parity).
    /// File lands in ~/.moppet/brain/exports/<sessionID>.md.
    func exportMarkdown() -> URL? {
        var lines = ["# \(PetIdentity.name) — session \(sessionID)", ""]
        // 锁内快照后遍历（§5.5）。
        itemsLock.lock()
        let snapshot = items
        itemsLock.unlock()
        for item in snapshot {
            switch item {
            case .message(let role, let content):
                lines.append(role == "user" ? "## 🧑 User" : "## 🐹 \(PetIdentity.name)")
                lines.append(content)
                lines.append("")
            case .reasoning(let summary):
                if !summary.isEmpty { lines.append("> _\(summary)_"); lines.append("") }
            case .functionCall(_, let name, let arguments):
                lines.append("**tool call:** `\(name)` `\(arguments.prefix(120))`")
            case .functionCallOutput(_, let output):
                lines.append("```\n\(output.prefix(2000))\n```"); lines.append("")
            case .plan(let steps):
                lines.append("**plan:** " + steps.map { step in
                    "[\(planMark(step.status))] \(step.step)"
                }.joined(separator: " · "))
                lines.append("")
            case .imageItem(let callID, _):
                lines.append("**image** (\(callID == "user" ? "attached by user" : "view_image \(callID)"))")
                lines.append("")
            case .taskResult(_, let title, let status, let summary, _):
                lines.append("**task \(status):** \(title)")
                lines.append(summary)
                lines.append("")
            }
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".moppet/brain/exports")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(sessionID).md")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private func planMark(_ status: String) -> String {
        switch status {
        case "completed": return "x"
        case "in_progress": return ">"
        default: return " "
        }
    }

    // MARK: - Growth (P2)

    /// Opens the turn: timestamps it, detects "the user said it again", and
    /// guesses the domain from words (tools refine it at the end).
    private func beginTurn(prompt: String) {
        turnStartedAt = Date()
        turnPrompt = prompt
        turnIndex += 1
        reAskedThisTurn = false
        correctedThisTurn = Self.correctionDetected(prompt)
        if let last = lastUserAt, Date().timeIntervalSince(last) < 120 {
            let overlap = CueMatcher.jaccard(CueMatcher.bigrams(lastUserPrompt),
                                             CueMatcher.bigrams(prompt))
            reAskedThisTurn = overlap >= 0.6
        }
        lastUserAt = Date()
        lastUserPrompt = prompt
    }

    /// "不对" / "我说的是…" / "that's wrong". Deliberately narrow: a false
    /// positive buys a reflection call the evidence cannot support, which is
    /// how the library fills with invented lessons.
    static func correctionDetected(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let markers = ["不对", "不是这个", "不是我要", "我说的是", "搞错", "错了",
                       "不是让你", "你弄错",
                       "that's wrong", "that is wrong", "no, i meant", "not what i asked"]
        return markers.contains { lowered.contains($0) }
    }

    /// Lessons that matched this intent and this wording. Empty when growth is
    /// off — an opted-out user's prompt must stay byte-identical to before.
    private func growthDeveloperBlock(intent: IntentClass) -> String {
        guard workCodingScope == nil, GrowthSettings.enabled else { return "" }
        let block = LessonLibrary.injectedBlock(intent: intent, query: turnPrompt)
        return block.isEmpty ? "" : "\n\n" + block
    }

    /// Closes the turn: logs the outcome and, for a bad one, schedules a
    /// reflection. Never blocks the UI — the reflection runs detached.
    private func finishTurn(_ outcome: TurnOutcome) {
        previousIntent = outcome.intent
        // §5.12: the outcome belongs in the SESSION RECORD, not only in the
        // growth log — `Reflector.focus` reads it back by line number, and the
        // "which exit wrote what" question is answerable only if the record is
        // in the transcript's own timeline. Written unconditionally: it is one
        // small line in a file that already holds the whole transcript, and
        // gating it on the growth switch would leave resumed sessions with a
        // silently incomplete record.
        writer?.append(.turnOutcome(outcome))
        // Work retains its own rollout record, without shared growth accounting.
        guard workCodingScope == nil, GrowthSettings.enabled else { return }
        TurnOutcomeLog.append(outcome)
        guard outcome.deservesReflection else { return }
        scheduleReflection(for: outcome)
    }

    private func scheduleReflection(for outcome: TurnOutcome) {
        // One reflection per session: `reflect/reply.md` is the durable marker,
        // so a relaunch does not re-buy the same conclusion.
        let marker = GrowthPaths.session(outcome.sessionID)
            .appendingPathComponent("reflect/reply.md")
        guard GrowthPaths.read(marker) == nil else { return }
        let tree = HarnessStore.load()
        let model = self.model
        let sessionID = outcome.sessionID
        let intent = outcome.intent
        let corrected = outcome.userCorrected
        Task.detached(priority: .utility) {
            let outcomes = TurnOutcomeLog.load(days: 1).filter { $0.sessionID == sessionID }
            let evidence = outcomes.isEmpty ? [outcome] : outcomes
            // §5.7's trigger list lives in one place; calling it here keeps
            // "user corrected" and "≥2 bad turns" from drifting apart from
            // the single `deservesReflection` shortcut.
            guard Reflector.shouldReflect(evidence, userCorrected: corrected) else { return }
            let result = await Reflector.reflect(
                sessionID: sessionID, outcomes: evidence,
                intent: intent, tree: tree, model: model)
            // The reason string is the audit trail: "budget exhausted",
            // "NO_ENTRY" and "empty reply" must stay distinguishable.
            _ = result.reason
        }
    }

    /// "I'll clean that up" with no state-changing call behind it. The pattern
    /// list is deliberately short: a false positive costs a bad verdict, and a
    /// bad verdict costs a reflection call.
    static func promisesAction(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let markers = ["我来", "我会", "我马上", "这就", "正在为你", "开始清理", "已经帮你",
                       "i'll ", "i will ", "let me ", "starting now", "on it"]
        return markers.contains { lowered.contains($0) }
    }

    /// Only short live-state assignments belong here; never call emit or take
    /// itemsLock while holding stateLock.
    @discardableResult
    private func updateLoopState(_ generation: Int, _ update: () -> Void) -> Bool {
        stateLock.withLock {
            guard loopGeneration == generation else { return false }
            update()
            return true
        }
    }

    private func ownsLoop(_ generation: Int) -> Bool {
        stateLock.withLock { loopGeneration == generation }
    }

    /// Transcript commits and cancel share itemsLock. Checking the epoch
    /// inside this lock closes the check/append race without holding stateLock
    /// across file writes, or introducing the inverse stateLock -> itemsLock.
    @discardableResult
    private func persistLoopItems(_ newItems: [BrainResponseItem], generation: Int) -> Bool {
        // 过滤模型复述的压缩记录行（`called name(args) id=call_…`）：它们只是
        // 历史投影格式，不是答案正文，入库/落盘/回放都不该带（Work 转录里
        // 成段的 `called mcp__…` 噪音即来源于此）。
        let cleaned = newItems.map { item -> BrainResponseItem in
            guard case .message(let role, let content) = item, role == "assistant"
            else { return item }
            let text = BrainContextWindow.strippingToolCallEchoes(content)
            return text.isEmpty ? item : .message(role: role, content: text)
        }
        let persisted = itemsLock.withLock { () -> Bool in
            guard ownsLoop(generation), !Task.isCancelled else { return false }
            items.append(contentsOf: cleaned)
            for item in cleaned { writer?.append(item: item) }
            return true
        }
        // 锁外发布：UI 快照 + 版本号（锁内发布会造成图锁/itemsLock 反转）。
        if persisted { publishDisplay() }
        return persisted
    }

    private func runLoop(generation: Int, currentStart: Int, query: String,
                         model: BrainModel, settings: AISettings, sessionID: String,
                         mode: BrainChatContext.Mode) async {
        guard ownsLoop(generation), !Task.isCancelled else { return }
        let budget = BrainContextBudget(windowTokens: settings.contextWindowTokens)
        // Approval decisions land in the growth log through this latch — the
        // closure fires from parallel tool children, hence the lock.
        let denied = FlagBox()
        /// 上一次失败的工具调用签名（name|args）：连续两次完全相同的失败是
        /// 「模型没有纠正自己」的信号，下一轮显式提醒换参数/换路子。
        var lastFailedSignature: String?
        let promptIntent = IntentClass.classify(text: turnPrompt, previous: previousIntent)
        var system: String
        var developer = ""
        if let scope = workCodingScope {
            // Work uses only its own history and current execution configuration.
            // The Chat harness includes shared memory/skills and can evolve.
            system = """
            You are a coding agent for this Work session. Complete the user's task using the available tools.
            Connected MCP tools appear as mcp__<server>__<tool>; use them when the task needs those external capabilities and honor the approval decision for each call.
            Stay within the selected project roots. Inspect before editing, use apply_patch for edits, respect sandbox and approval decisions, and verify results before reporting them.
            Use exec_command and write_stdin for long-running commands. Keep the final response concise and state any unverified results.
            Tool failures are signals, not dead ends: read the error, fix the arguments or switch tool/query, and NEVER repeat the identical failing call. If it failed twice, change approach and say why.
            This session is continuous: when the user says continue, reuse the tables/counts/samples already obtained above instead of re-running the same queries; only re-query when the data is stale or missing.

            \(PetHarness.environmentBlock(cwd: cwd, sandboxMode: sandboxMode,
                                           approvalPolicy: approvalPolicy, networkAccess: networkAccess))
            - project roots: \(scope.roots.map(\.path).joined(separator: ", "))
            - sandbox escalation: disabled
            """
        } else {
            system = BrainInstructions.systemPrompt(
                cwd: cwd, sandboxMode: sandboxMode, approvalPolicy: approvalPolicy,
                networkAccess: networkAccess)
            // 任务车道子 agent 追加工人模式契约；主对话保持原有提示词。
            if taskSource != nil {
                system += "\n\n" + BrainInstructions.taskWorkerAddon
            }
            developer = BrainInstructions.assembleDeveloperMessage(cwd: cwd)
                + growthDeveloperBlock(intent: promptIntent)
        }
        // Both Chat and Work consume only the current submission's selected skill.
        if let instructions = turnInstructions, !instructions.isEmpty {
            developer += "\n\n" + instructions
        }
        // The spec list is frozen for the whole turn, so MCP has to be ready
        // before it is built — otherwise the first message of a session answers
        // without the configured tools. Work prepared explicitly before submit
        // (mcpEnabled is false there), so this is a no-op for that lane.
        await prepareMCP()
        // The tool context snapshots the live clients, so it is built AFTER
        // prepare: a first turn that just connected would otherwise list
        // `mcp__*` tools and then fail every call with "not connected".
        var context = toolContext
        context.recordApproval = { [weak self] event in
            if !event.approved { denied.set() }
            self?.appendApproval(event)
        }
        // The tool closures run concurrently; capture the finished value, not
        // the `var` they would otherwise reference (Swift 6 rejects that).
        let turnContext = context
        let (allMCPTools, deniedMCP, hadMCPClients) = mcpLock.withLock {
            (mcpToolInfos, deniedMCPServerIDs, !mcpClients.isEmpty)
        }
        let mcpTools = allMCPTools.filter { !deniedMCP.contains($0.server) }
        let mcpConnected = hadMCPClients && !mcpTools.isEmpty
        let specs = BrainTools.allSpecs(mcpTools: mcpTools, mcpConnected: mcpConnected,
                                        workScope: turnContext.workScope)
        if workCodingScope == nil, !mcpTools.isEmpty {
            developer += "\n\n" + Self.mcpUsageNote(mcpTools)
        }

        var outcome = TurnOutcome(sessionID: sessionID, turnIndex: turnIndex,
                                  intent: promptIntent, startedAt: turnStartedAt)
        if workCodingScope == nil {
            outcome.harnessFingerprint = GrowthLedger.shared.fingerprint(HarnessStore.load())
        }
        outcome.reAskedWithin120s = reAskedThisTurn
        // Headless runs earn no verdict — they have no user to be right for.
        outcome.headless = ApprovalCenter.headlessAutoApprove || ApprovalCenter.headlessDeny

        /// The one exit path. Every `return` below goes through it, so a new
        /// exit added later cannot silently skip accounting.
        func finish(_ text: String?, usage: BrainUsage?) {
            guard ownsLoop(generation) else { return }
            outcome.wallSeconds = Date().timeIntervalSince(turnStartedAt)
            if let usage {
                outcome.inputTokens = usage.inputTokens
                outcome.outputTokens = usage.outputTokens
            }
            outcome.approvalDenied = denied.get
            outcome.userCorrected = correctedThisTurn
            if let text, !text.isEmpty, outcome.intent != .chat,
               Set(outcome.toolNames).isDisjoint(with: TurnOutcome.mutatingTools),
               Self.promisesAction(text) {
                outcome.promisedButNoAction = true
            }
            finishTurn(outcome)
        }

        // Context preparation projects each request without rewriting live history.
        for _ in 0..<maxTurnsPerSubmit {
            if Task.isCancelled || !ownsLoop(generation) {
                outcome.userCancelled = true
                finish(nil, usage: nil)
                return
            }

            var pendingCalls: [BrainToolCall] = []
            var turnFinal: String? = nil
            var usage: BrainUsage? = nil
            var streamedText = ""
            // 本步的思维链。streamingText 只装正文（那是气泡内容），
            // 思维链单独累积，回合结束才落进 reasoningLog。
            var streamedReasoning = ""
            guard updateLoopState(generation, { streamingText = "" }) else { return }

            do {
                // 历史锁内快照（§5.5）：model 拿到的是稳定副本，ingest/换血
                // 与流式请求互不干扰。
                let history = itemsLock.withLock { items }
                let stream = try await BrainContextPreparation.streamTurn(
                    model: model, history: history, currentStart: currentStart, query: query,
                    budget: budget, system: system, developer: developer, specs: specs,
                    mode: mode, sessionID: sessionID,
                    isCurrent: { [weak self] in
                        guard let self, !Task.isCancelled else { return false }
                        return self.itemsLock.withLock {
                            self.ownsLoop(generation) && self.sessionID == sessionID
                                && self.items.count >= history.count
                                && self.items.prefix(history.count).elementsEqual(history)
                        }
                    }
                )
                for try await event in stream {
                    if Task.isCancelled || !ownsLoop(generation) {
                        outcome.userCancelled = true
                        finish(nil, usage: nil)
                        return
                    }
                    switch event {
                    case .textDelta(let delta):
                        streamedText += delta
                        guard updateLoopState(generation, { streamingText = streamedText }) else { return }
                        if announcesToPet {
                            PetBus.shared.setState(.talking)
                        }
                    case .reasoningDelta(let delta):
                        streamedReasoning += delta
                    case .toolCall(let call):
                        pendingCalls.append(call)
                    case .completed(let message, let eventUsage):
                        turnFinal = message
                        usage = eventUsage
                    }
                }
            } catch {
                guard !Task.isCancelled,
                      updateLoopState(generation, {
                          lastError = error.localizedDescription
                          streamingText = ""
                      }) else { return }
                // Error announcement is single-path from the UI layers
                // (QuickChat / ChatView onEvent) — this internal say used to
                // double-broadcast over their localized bubbles.
                emit(.error(error.localizedDescription))
                finish(nil, usage: usage)
                return
            }

            // 思维链落进侧信道（不进 items / rollout）：Work 卡片要用它当
            // 「分析」，Chat 的思考行也读这里。去重相邻重复，避免多步里同一
            // 段摘要被 provider 重发。
            let reasoningNote = streamedReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reasoningNote.isEmpty {
                itemsLock.withLock {
                    if reasoningNotes.last?.text != reasoningNote {
                        reasoningNotes.append(BrainReasoningNote(
                            afterIndex: items.count,
                            text: reasoningNote,
                            anchorBefore: items.last.flatMap {
                                AssistantTranscriptProjector.anchorHash(for: $0)
                            }))
                    }
                }
            }
            publishDisplay()

            if let usage {
                guard updateLoopState(generation, { lastUsage = usage }) else { return }
                // Usage lives in lastUsage only — a fake reasoning item in
                // the rollout got replayed on resume and the Responses API
                // rejects non-model reasoning items with a 400.
            }

            // 终审修复（rev.2 上移）：取消检查点必须在 items/rollout 追加之
            // 前——轮顶（:936）与流事件（:956）两个既有检查点都在追加前触发，
            // 追加总是成对；检查点若放在追加之后，取消触发的 return 会留下无
            // 配对输出的孤儿 function_call（items+rollout 双写），按配对不变
            // 量（pairingSafe 文档）codex Responses 传输会在后续每轮 400，且
            // 仅在 ≥80 项压缩时自愈。与流事件检查点同形：已取消即丢弃未持久
            // 化输出，且不再派发任何工具（dismissForSource 只扫已安装请求，
            // 派发前复查拦住未安装的审批/提问）。
            if Task.isCancelled || !ownsLoop(generation) {
                outcome.userCancelled = true
                finish(nil, usage: nil)
                return
            }

            var modelItems: [BrainResponseItem] = []
            if !streamedText.isEmpty {
                modelItems.append(.message(role: "assistant", content: streamedText))
            }
            modelItems.append(contentsOf: pendingCalls.map {
                .functionCall(callID: $0.callID, name: $0.name, arguments: $0.argumentsJSON)
            })
            guard persistLoopItems(modelItems, generation: generation) else { return }

            // No tool calls → the turn is complete.
            guard !pendingCalls.isEmpty else {
                let streamed = streamedText
                guard updateLoopState(generation, { streamingText = "" }) else { return }
                let message: String? = turnFinal ?? (streamed.isEmpty ? nil : streamed)
                if let finalText = message, !finalText.isEmpty, announcesToPet {
                    // Full answer, and it stays until the next turn replaces
                    // it (hideAfter 0). The old prefix(90) cut answers short
                    // in the pet bubble; the bubble itself scrolls now.
                    PetBus.shared.say(finalText, state: .talking, hideAfter: 0)
                }
                // Domain from what it DID, now that we know the tools.
                outcome.intent = IntentClass.classify(
                    text: turnPrompt, tools: outcome.toolNames, previous: previousIntent)
                finish(message, usage: usage)
                emit(.turnCompleted(outputMessage: message, usage: usage))
                return
            }

            outcome.toolCalls += pendingCalls.count
            outcome.toolNames.append(contentsOf: pendingCalls.map(\.name))

            // Codex gates calls with supports_parallel_tool_calls(): safe
            // reads may overlap, mutating calls take the write gate and wait
            // for the current read batch. Codex then records outputs in MODEL
            // emission order (FuturesOrdered) — never by callID or completion
            // order — so do both here instead of firing every call at once.
            let notify: @Sendable (BrainEvent) -> Void = { [weak self] event in
                guard let self, self.ownsLoop(generation), !Task.isCancelled else { return }
                self.emit(event)
            }
            let execute: @Sendable (BrainToolCall) async -> BrainToolOutput = { [weak self] call in
                guard let self else {
                    return BrainToolOutput(callID: call.callID, output: "error: agent released", isError: true)
                }
                notify(.toolStarted(name: call.name, callID: call.callID))
                // Pose only — the old "→ tool" TEXT fought the bubble
                // contract ("bubble shows results, not progress") in
                // the QuickChat path; tool names live in the transcript.
                if self.announcesToPet, self.ownsLoop(generation), !Task.isCancelled {
                    PetBus.shared.setState(.scanning)
                }
                let output = await BrainTools.dispatch(call: call, context: turnContext) { event in
                    notify(event)
                }
                let isError = output.hasPrefix("error:")
                notify(.toolFinished(name: call.name, callID: call.callID,
                                     output: output, isError: isError))
                return BrainToolOutput(callID: call.callID, output: output, isError: isError)
            }

            var resultsByID: [String: BrainToolOutput] = [:]
            var cursor = 0
            while cursor < pendingCalls.count, !Task.isCancelled, ownsLoop(generation) {
                if BrainTools.supportsParallel(pendingCalls[cursor].name) {
                    let start = cursor
                    while cursor < pendingCalls.count,
                          BrainTools.supportsParallel(pendingCalls[cursor].name) {
                        cursor += 1
                    }
                    let batch = Array(pendingCalls[start..<cursor])
                    let outputs = await withTaskGroup(of: BrainToolOutput.self) { group in
                        for call in batch { group.addTask { await execute(call) } }
                        var collected: [BrainToolOutput] = []
                        for await output in group { collected.append(output) }
                        return collected
                    }
                    for output in outputs { resultsByID[output.callID] = output }
                } else {
                    let call = pendingCalls[cursor]
                    cursor += 1
                    resultsByID[call.callID] = await execute(call)
                }
            }

            // The group may finish after cancel and a new submit. Cancel has
            // already paired every outstanding call; stale results must not
            // cross that boundary (including image attachments).
            guard ownsLoop(generation), !Task.isCancelled else { return }
            let outputs = pendingCalls.compactMap { resultsByID[$0.callID] }
            outcome.toolErrors += outputs.filter(\.isError).count
            let callsByID = Dictionary(uniqueKeysWithValues: pendingCalls.map { ($0.callID, $0) })

            var outputItems: [BrainResponseItem] = []
            for output in outputs {
                // Raw output stays in the UI event/rollout; only the
                // model-facing item gets Codex's 10k-token output budget.
                // 超长输出先发首尾版本，同时异步让模型压成无损摘要：下一轮
                // 起同一段输出改用摘要，精度不降、token 降。
                var modelOutput = BrainOutputCompactor.shared.modelOutput(
                    for: output.output, model: model)
                if output.isError, let call = callsByID[output.callID] {
                    // 失败自动纠正：把「错误 + 本次调用的参数」放进同一条工具
                    // 输出。历史压缩/摘要都不会拆开这条，模型下一轮既能看见
                    // SQL/参数原文，也知道要改的是哪一处——不用猜。
                    let args = String(call.argumentsJSON.prefix(1_500))
                    modelOutput += "\n\n[retry context] tool: \(call.name)\n"
                        + "arguments: \(args)\n"
                        + "This call FAILED. Fix these arguments (SQL syntax, identifiers, scope, parameters) and retry; do not send them unchanged."
                }
                if modelOutput.hasPrefix("image:data:image/") {
                    let dataURL = String(modelOutput.dropFirst("image:".count))
                    outputItems.append(.functionCallOutput(callID: output.callID,
                                                           output: Self.imageSummary(dataURL)))
                    outputItems.append(.imageItem(callID: output.callID, dataURL: dataURL))
                } else {
                    outputItems.append(.functionCallOutput(callID: output.callID, output: modelOutput))
                }
            }
            // 自动纠正：同一工具 + 同一参数连续失败时，下一轮明确告诉模型
            // 「换参数或换方法，别再原样重试」。工具输出的 error 本身是信号，
            // 但小模型常常忽略它，这条提示把信号变成可执行的指令。
            if let failed = outputs.last(where: { $0.isError }),
               let call = pendingCalls.first(where: { $0.callID == failed.callID }) {
                let signature = "\(call.name)|\(call.argumentsJSON)"
                if signature == lastFailedSignature {
                    outputItems.append(.message(role: "user", content:
                        "note: \(call.name) just failed again with the SAME arguments. "
                        + "Read the error above, change the arguments or switch tool/approach — "
                        + "do NOT repeat this exact call."))
                }
                lastFailedSignature = signature
            } else if outputs.contains(where: { !$0.isError }) {
                lastFailedSignature = nil
            }
            guard persistLoopItems(outputItems, generation: generation) else { return }
            if let output = outputs.last {
                updateLoopState(generation) { lastToolLine = "← \(output.output.prefix(120))" }
            }
        }
        guard !Task.isCancelled,
              updateLoopState(generation, {
                  lastError = "reached max turns (\(maxTurnsPerSubmit))"
              }) else { return }
        outcome.maxTurnsHit = true
        outcome.intent = IntentClass.classify(
            text: turnPrompt, tools: outcome.toolNames, previous: previousIntent)
        finish(nil, usage: nil)
        emit(.turnCompleted(outputMessage: nil, usage: nil))
    }

    /// Thread-safe one-bit latch: parallel tool children set it, the loop
    /// reads it once when the turn closes.
    private final class FlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var get: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// One line per approval decision. §5.12 (G2) puts it in the session
    /// record — that is the copy `Reflector.focus` renders as `(approval) …`
    /// when a reflection asks "what did the user refuse?". The per-session
    /// growth file is a convenience duplicate, written only when the user has
    /// opted in.
    private func appendApproval(_ event: ApprovalEvent) {
        writer?.append(.approvalEvent(event))
        guard workCodingScope == nil, GrowthSettings.enabled else { return }
        let url = GrowthPaths.session(sessionID).appendingPathComponent("approvals.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(event),
              let line = String(data: data, encoding: .utf8) else { return }
        GrowthPaths.write((GrowthPaths.read(url) ?? "") + line + "\n", to: url)
    }

    /// One-line human/model-readable summary of an image data URL.
    static func imageSummary(_ dataURL: String) -> String {
        let mime = dataURL.dropFirst("data:".count).prefix(while: { $0 != ";" })
        let base64 = dataURL.drop { $0 != "," }.dropFirst()
        let approxBytes = base64.utf8.count * 3 / 4
        return "success: image loaded (\(mime), ~\(approxBytes) bytes) — attached to the conversation"
    }

    private var toolContext: BrainTools.Context {
        let deniedMCPServers = mcpLock.withLock { deniedMCPServerIDs }
        return BrainTools.Context(
            turn: BrainTurnContext(cwd: cwd, sandboxMode: sandboxMode,
                                   approvalPolicy: approvalPolicy, model: modelDescription,
                                   networkAccess: networkAccess, writableRoots: writableRoots),
            workspaceRoot: URL(fileURLWithPath: cwd),
            mcpClients: mcpLock.withLock { mcpClients },
            plan: plan,
            execSessions: execSessions,
            networkAccess: networkAccess,
            writableRoots: writableRoots,
            source: workCodingScope?.id ?? taskSource,
            workScope: workCodingScope,
            deniedMCPServerIDs: deniedMCPServers,
            allowSandboxEscalation: workCodingScope == nil
        )
    }

    // MARK: - Parallel task support (设计文档 §5.5 / §5.9 / §5.12)

    /// 主 transcript 的唯一外部写入口之一（任务 prompt，提交时落盘）：纯任务
    /// 会话重启后 prompt 行也在。惰性 beginSession 复用 submit 语义；items
    /// 追加在 itemsLock 内，与 runLoop/compact 写点互斥。
    func ingestUserMessage(text: String, images: [String]) {
        let writer = itemsLock.withLock { () -> BrainRollout.Writer? in
            if self.writer == nil { beginSession() }
            items.append(.message(role: "user", content: text))
            for dataURL in images {
                items.append(.imageItem(callID: "user", dataURL: dataURL))
            }
            return self.writer
        }
        writer?.append(item: .message(role: "user", content: text))
        for dataURL in images {
            writer?.append(item: .imageItem(callID: "user", dataURL: dataURL))
        }
        publishDisplay()
    }

    /// 主 transcript 的唯一外部写入口之二（任务结果卡，结束时落盘）。
    func ingestTaskResult(taskID: String, title: String, status: String,
                          summary: String, usage: BrainUsage?) {
        let item = BrainResponseItem.taskResult(
            taskID: taskID, title: title, status: status,
            summary: summary, usageTokens: usage.map { $0.totalTokens })
        let writer = itemsLock.withLock { () -> BrainRollout.Writer? in
            if self.writer == nil { beginSession() }
            items.append(item)
            return self.writer
        }
        writer?.append(item: item)
        publishDisplay()
    }

    /// 任务车道子 agent（§5.12/§5.9）：独立实例、独立 rollout 文件；
    /// 模型/沙盒设置在 spawn 时快照——主 agent 运行中的改动只影响下一个任务。
    func makeTaskChild(taskID: String) -> BrainAgent {
        let child = BrainAgent(model: model, settings: settings)
        child.sandboxMode = sandboxMode
        child.approvalPolicy = approvalPolicy
        child.cwd = cwd
        // 后台任务要跑完，不是聊 10 轮就算：一次分析可能几十次工具调用
        // （实测 clickhouse 分析 20 次调用就撞上默认 10 轮上限、任务被标
        // 「部分完成」）。给任务车道一个独立的、宽得多的上限。
        child.maxTurnsPerSubmit = max(maxTurnsPerSubmit, BrainAgent.taskChildMaxTurns)
        child.networkAccess = networkAccess
        child.writableRoots = writableRoots
        child.webSearchEnabled = webSearchEnabled
        // 子会话不自行拨 MCP：clients 从父实例拷贝共享（BrainMCPClient 是串行
        // queue 保护的 @unchecked Sendable，并行 dispatch 安全），工具清单拷贝
        // 后只读——specs 与 dispatch 都齐了，也无重复连接。
        child.mcpEnabled = false
        let (clients, toolInfos, denied) = mcpLock.withLock {
            (mcpClients, mcpToolInfos, deniedMCPServerIDs)
        }
        child.mcpClients = clients
        child.mcpToolInfos = toolInfos
        child.deniedMCPServerIDs = denied
        child.sessionID = "\(sessionID)-t\(taskID.dropFirst("task-".count))"
        child.originator = BrainRollout.taskOriginator
        child.taskSource = taskID
        return child
    }

    /// 无主 agent 可挂时的兜底子 agent（§5.2 startChild）。
    static func makeDefaultChild(taskID: String) -> BrainAgent {
        let child = BrainAgent()
        child.sessionID = "\(child.sessionID)-t\(taskID.dropFirst("task-".count))"
        child.originator = BrainRollout.taskOriginator
        child.taskSource = taskID
        return child
    }

    /// 三态裁决器（BrainTaskResolver）的一次性小调用模型。共享本实例——
    /// makeTaskChild 的先例（任务子 agent 与主流式共享同一 BrainModel），
    /// streamTurn 是无状态请求，解析调用不干扰在途回合。测试注入的假模型
    /// 同样经此到达，罐头应答断言可达。
    func resolverModel() -> BrainModel {
        model
    }

    /// Serializes transcript mutations: emit(.planUpdated) fires from PARALLEL
    /// tool children while runLoop appends — unguarded Array writes race.
    private let itemsLock = NSLock()

    /// PERF/正确性：UI 读取的无锁快照 + 观察版本号。
    ///
    /// 旧实现让 UI 在 `itemsLock` 内读 `items` 做缓存比较：写者在持锁时给
    /// `items` 赋值会同步走 Observation→SwiftUI 图锁，主线程又在 body 里持
    /// 图锁等 `itemsLock` —— 锁序反转，发送消息后整棵聊天页 beachball。
    /// 现在写者锁外发布快照（`publishDisplay`），UI 只读快照 + `displayRevision`。
    @ObservationIgnored private var displayCacheValue: [BrainResponseItem] = []
    @ObservationIgnored private let displayCacheLock = NSLock()
    /// 唯一的观察字段：Int，主线程读取不取锁；写者在锁外 bump。
    private(set) var displayRevision: Int = 0

    /// 会话文件已被 deleteAll 删除（ChatSessionStore 经调度器账本或 store 直达
    /// 本实例调用）：Writer 失效，后续 append（取消后展开中的工具输出、异步
    /// 结账的 task_result 行）直接丢弃——否则 Writer 兜底分支会用单条记录
    /// 重建无 sessionMeta 头的孤儿 JSONL（load() 读到即 nil、侧栏不可见、
    /// 无删除入口）。锁序 itemsLock→appendLock 与 beginSession/ingest 一致。
    func invalidateRollout() {
        itemsLock.withLock { writer?.invalidate() }
    }

    private func emit(_ event: BrainEvent) {
        onEvent?(event)
        switch event {
        case .planUpdated(let newPlan):
            itemsLock.lock()
            plan = newPlan
            // Plans are transcript items: the chat window renders them and
            // resume() replays the last one — without this the plan card was
            // dead UI and every resumed session forgot its plan.
            items.append(.plan(steps: newPlan.steps))
            let writer = self.writer
            itemsLock.unlock()
            writer?.append(item: .plan(steps: newPlan.steps))
            publishDisplay()
        default:
            break
        }
    }

    // MARK: - Helpers

    static func parseArgs(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }
}
