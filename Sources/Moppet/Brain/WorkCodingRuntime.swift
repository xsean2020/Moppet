import Foundation

struct BrainWorkRuntimeSnapshot {
    let sessionID: String
    let items: [BrainResponseItem]
    let plan: BrainPlan
    let streamingText: String
    let isRunning: Bool
    let lastError: String?
    let settings: AISettings
    /// 本任务的思维链（provider 的 reasoning summary，按时间顺序）。
    /// 和 `items` 分开：合成 reasoning 项回放给 Responses 会被 400。
    let reasoning: [String]
    let roots: [URL]
}

/// An isolated tool boundary for one Work project. The session cwd is separate
/// from its explicitly authorized roots and must stay within them. Tool listing,
/// dispatch, file access and sandbox writable roots all consume this value.
struct WorkCodingScope {
    static let allowedToolNames: Set<String> = [
        "shell", "read_file", "apply_patch", "update_plan", "view_image",
        "exec_command", "write_stdin",
    ]

    /// Connected MCP tools are in scope too: they are the user's configured
    /// external capabilities. Their arguments cannot be path-checked against
    /// project roots, so every call stays behind the Brain approval gate.
    let allowedMCPServerIDs: Set<String>?

    /// A nil allowlist preserves legacy behavior; an empty one denies every MCP server.
    func allowsMCPServer(_ serverID: String) -> Bool {
        allowedMCPServerIDs?.contains(serverID) ?? true
    }

    func allowsTool(_ name: String) -> Bool {
        if Self.allowedToolNames.contains(name) { return true }
        guard name.hasPrefix("mcp__") else { return false }
        guard let allowedMCPServerIDs else { return true }
        return allowedMCPServerIDs.contains { serverID in
            let serverPrefix = "mcp__\(serverID)__"
            return name.hasPrefix(serverPrefix) && name.count > serverPrefix.count
        }
    }

    let id: String
    let roots: [URL]
    let cwd: URL

    /// Preserves callers that intentionally use the original first-root default.
    init(id: String, roots: [URL], cwd: URL? = nil,
         allowedMCPServerIDs: Set<String>? = nil) {
        self.id = id
        self.roots = roots
        self.cwd = cwd ?? roots[0]
        self.allowedMCPServerIDs = allowedMCPServerIDs
    }

    func contains(_ candidate: URL) -> Bool {
        let path = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        return roots.contains { root in
            let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
            return path == rootPath || path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        }
    }

    func requireContains(_ candidate: URL, description: String) throws {
        guard contains(candidate) else {
            throw BrainError("\(description) is outside the selected Work project roots: \(candidate.path)")
        }
    }
}

/// Engine for the independent Work coding lane. It owns a real BrainAgent and
/// its rollout/exec sessions; it never reuses the Chat agent or its transcript.
@MainActor
final class WorkCodingRuntime {
    struct ToolExecution: Equatable, Identifiable {
        let id: String
        let name: String
        let argumentsJSON: String
        let command: String?
        let output: String
        let isError: Bool
        let exitCode: Int32?
        let execSessionID: String?
    }

    struct Snapshot {
        let sessionID: String
        let text: String
        /// 本回合模型写下的思考（思维链），按顺序。任务卡用它把「分析」放在
        /// 「结果」上方——工具调用是过程记录，不是分析。
        let reasoning: [String]
        let tools: [ToolExecution]
        let plan: BrainPlan
        let isRunning: Bool
        let error: String?
        let cancelled: Bool
        /// This is a persistence-safe settings copy. Its API key is always empty.
        let settings: AISettings
        let roots: [URL]
    }

    /// No provider in the current BrainModel protocol accepts a reasoning-depth
    /// setting. Do not imply that a requested depth was sent to the model.
    static let supportsReasoningDepth = false

    private(set) var snapshot: Snapshot?

    /// Approval/input ownership is valid only during this runtime's live turn.
    var requestSource: String? { completionDelivered ? nil : agent?.workCodingSource }

    private var agent: BrainAgent?
    private var executionTask: Task<Void, Never>?
    private var drainingTasks: [Int: Task<Void, Never>] = [:]
    private struct StoppedRuntime {
        let agent: BrainAgent
        let executorTask: Task<Void, Never>?
        let runtimeGenerationAfterStop: Int
    }
    private var stoppedRuntimes: [ObjectIdentifier: StoppedRuntime] = [:]
    private var pollTask: Task<Void, Never>?
    /// Skip identical snapshots: the 80 ms poller used to rebuild the entire
    /// tool history and invalidate every Work card even while the model was idle.
    private struct PublishSignature: Equatable {
        let text: String
        let itemCount: Int
        let planState: String
        let running: Bool
        let error: String?
    }
    private var lastPublishSignature: PublishSignature?
    private var onUpdate: ((Snapshot) -> Void)?
    private var onComplete: ((Snapshot) -> Void)?
    private var turnItemOffset = 0
    private var finalResponse = FinalResponse()
    private var turnText = ""
    private var generation = 0
    private var completionDelivered = false
    private var didCancel = false

    /// Brain emits from its executor. Latch completion synchronously so the
    /// execution task cannot finish before the MainActor event task receives it.
    private final class FinalResponse: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (text: String, replacesLast: Bool)?

        func record(_ text: String?, replacesLast: Bool) {
            guard let text, !text.isEmpty else { return }
            lock.lock()
            value = (text, replacesLast)
            lock.unlock()
        }

        func read() -> (text: String, replacesLast: Bool)? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// `mcpEnabled: false` is for offline fixtures that must never dial the
    /// user's configured servers. Production Work tasks keep the default.
    init(model: BrainModel? = nil, mcpEnabled: Bool = true) {
        injectedModel = model
        self.mcpEnabled = mcpEnabled
    }

    private let injectedModel: BrainModel?
    private let mcpEnabled: Bool

    /// Starts one isolated Work turn with a cwd inside the authorized roots.
    /// Omitting cwd preserves the first-root default for existing callers.
    /// Full-access mode is rejected because it cannot honor this boundary.
    func start(
        prompt: String,
        images: [String] = [],
        settings: AISettings,
        roots: [URL],
        cwd: URL? = nil,
        resumeSessionID: String? = nil,
        sandboxMode: BrainSandboxMode = .workspaceWrite,
        approvalPolicy: BrainApprovalPolicy = .onRequest,
        networkAccess: Bool = false,
        allowedMCPServerIDs: Set<String>? = nil,
        turnInstructions: String? = nil,
        onUpdate: @escaping (Snapshot) -> Void,
        onComplete: @escaping (Snapshot) -> Void
    ) throws {
        guard executionTask == nil else { throw BrainError("Work coding is already running") }
        guard sandboxMode != .dangerFullAccess else {
            throw BrainError("Work coding requires a project-scoped sandbox; full access is not supported")
        }
        guard !roots.isEmpty else { throw BrainError("select at least one Work project root") }
        let canonicalRoots = try Self.validateRoots(roots)
        let canonicalCwd = (cwd ?? canonicalRoots[0]).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard canonicalCwd.isFileURL,
              FileManager.default.fileExists(atPath: canonicalCwd.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw BrainError("Work cwd is not an existing directory: \(canonicalCwd.path)")
        }
        let scopeID = resumeSessionID ?? "work-\(UUID().uuidString.lowercased())"
        let scope = WorkCodingScope(id: "work-\(scopeID)", roots: canonicalRoots,
                                    cwd: canonicalCwd,
                                    allowedMCPServerIDs: allowedMCPServerIDs)
        try scope.requireContains(canonicalCwd, description: "working directory")

        if let resumeSessionID {
            guard let rollout = BrainRollout.load(sessionID: resumeSessionID),
                  rollout.meta.originator == BrainRollout.workCodingOriginator else {
                throw BrainError("not a Work coding session: \(resumeSessionID)")
            }
            let priorCwd = rollout.lastTurnContext?.cwd ?? rollout.meta.cwd
            try scope.requireContains(URL(fileURLWithPath: priorCwd), description: "saved session cwd")
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else {
            throw BrainError("Work prompt or image is required")
        }
        if injectedModel == nil, !settings.isConfigured {
            throw BrainError("configure a model before starting Work coding")
        }

        generation += 1
        let currentGeneration = generation
        completionDelivered = false
        didCancel = false
        turnText = ""
        finalResponse = FinalResponse()
        lastPublishSignature = nil
        let response = finalResponse
        self.onUpdate = onUpdate
        self.onComplete = onComplete

        let brain = BrainAgent(model: injectedModel ?? BrainAgent.defaultModel(settings), settings: settings)
        brain.cwd = scope.cwd.path
        brain.sandboxMode = sandboxMode
        brain.approvalPolicy = approvalPolicy
        // Work 是「把活干完」的车道：多轮工具分析很常见（20+ 次调用），
        // 不能用聊天默认的 10 轮上限，否则会在中途被截成「部分完成」。
        brain.maxTurnsPerSubmit = BrainAgent.taskChildMaxTurns
        brain.networkAccess = networkAccess
        brain.writableRoots = canonicalRoots.map(\.path)
        // Suppress beginSession's fire-and-forget connect: Work prepares MCP
        // explicitly below so the first model round already sees the tools.
        brain.mcpEnabled = false
        brain.announcesToPet = false
        brain.turnInstructions = turnInstructions
        brain.configureWorkCoding(scope: scope, sessionID: resumeSessionID)
        brain.onEvent = { [weak self, weak brain] event in
            if case .turnCompleted(let text, _) = event {
                let lastIsAssistant: Bool
                if case .message(role: "assistant", content: _)? = brain?.workRuntimeSnapshot().items.last {
                    lastIsAssistant = true
                } else {
                    lastIsAssistant = false
                }
                response.record(text, replacesLast: lastIsAssistant)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration,
                      !self.completionDelivered else { return }
                self.handle(event)
            }
        }
        if let resumeSessionID { brain.resume(sessionID: resumeSessionID) }
        // resume() restores historical context. Re-apply the explicitly chosen
        // Work configuration so rollout data cannot widen the sandbox.
        brain.cwd = scope.cwd.path
        brain.sandboxMode = sandboxMode
        brain.approvalPolicy = approvalPolicy
        brain.networkAccess = networkAccess
        brain.writableRoots = canonicalRoots.map(\.path)

        agent = brain
        turnItemOffset = brain.workRuntimeSnapshot().items.count
        snapshot = Self.makeSnapshot(agent: brain, settings: settings, roots: canonicalRoots,
                                     turnItemOffset: turnItemOffset,
                                     text: "", cancelled: false, isRunning: true)
        executionTask = Task { @MainActor [weak self, weak brain] in
            defer { self?.executionDidFinish(generation: currentGeneration) }
            guard let self, let brain, !Task.isCancelled,
                  self.generation == currentGeneration, !self.didCancel,
                  !self.completionDelivered else { return }
            if self.mcpEnabled {
                await brain.connectMCP()
                guard !Task.isCancelled, self.generation == currentGeneration,
                      !self.didCancel, !self.completionDelivered else { return }
            }
            await brain.trySubmit(prompt, images: images)
            guard !Task.isCancelled, self.generation == currentGeneration,
                  !self.completionDelivered else { return }
            self.publish()
            guard self.generation == currentGeneration, !self.completionDelivered else { return }
            self.finish(cancelled: self.didCancel)
        }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == currentGeneration,
                      self.executionTask != nil, !self.completionDelivered else { return }
                // Brain starts false until trySubmit claims the turn. Only the
                // execution task owns completion; an initial idle flag is not EOF.
                self.publish()
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        // Install task handles before callbacks: an onUpdate may stop/restart
        // synchronously, and must be able to cancel the queued submission.
        publish()
    }

    /// Cancels the model turn and all registered exec children, then dismisses
    /// any approval/input continuation owned by this Work session.
    func stop() {
        guard let agent, !completionDelivered else { return }
        let stoppedAgent = agent
        let executorTask = executionTask
        let stoppedGeneration = generation
        if let executorTask { drainingTasks[stoppedGeneration] = executorTask }
        executorTask?.cancel()
        generation += 1
        stoppedRuntimes[ObjectIdentifier(stoppedAgent)] = StoppedRuntime(
            agent: stoppedAgent, executorTask: executorTask,
            runtimeGenerationAfterStop: generation)
        didCancel = true
        // Capture partial text before Brain.cancel clears its live buffer.
        captureText(agent.workRuntimeSnapshot())
        let source = agent.workCodingSource
        agent.cancel() // also terminates every BrainExecSessionRegistry child
        if let source {
            ApprovalCenter.shared.dismissForSource(source)
            UserInputCenter.shared.dismissForSource(source)
        }
        pollTask?.cancel()
        pollTask = nil
        finish(cancelled: true)
    }

    /// Offline fixtures must drain the cancelled executor before restoring
    /// process-wide rollout/growth overrides. The Work-only Brain drain also
    /// waits for direct-process exit and output EOF, even if the caller task
    /// is already cancelled.
    func stopAndWait() async {
        let stopped: StoppedRuntime
        if let agent, !completionDelivered {
            stop()
            guard let value = stoppedRuntimes[ObjectIdentifier(agent)] else { return }
            stopped = value
        } else if let agent, let value = stoppedRuntimes[ObjectIdentifier(agent)] {
            stopped = value
        } else {
            return
        }
        if let executorTask = stopped.executorTask { await executorTask.value }
        await stopped.agent.awaitWorkExecutionDrain()
        // A completion callback may synchronously start a new generation. Never
        // overwrite its state with evidence from the cancelled runtime.
        guard generation == stopped.runtimeGenerationAfterStop,
              agent === stopped.agent, completionDelivered, didCancel else { return }
        let state = stopped.agent.workRuntimeSnapshot()
        captureText(state)
        snapshot = Self.makeSnapshot(agent: stopped.agent, settings: state.settings,
                                     roots: state.roots, turnItemOffset: turnItemOffset,
                                     text: turnText, cancelled: true, isRunning: false)
        stoppedRuntimes.removeValue(forKey: ObjectIdentifier(stopped.agent))
    }

    private func executionDidFinish(generation completedGeneration: Int) {
        drainingTasks.removeValue(forKey: completedGeneration)
    }

    private func handle(_ event: BrainEvent) {
        switch event {
        case .toolStarted, .toolFinished, .planUpdated, .error, .turnCompleted, .turnSettled,
             .approvalRequested, .approvalResolved:
            publish()
        default:
            break
        }
    }

    private func captureText(_ state: BrainWorkRuntimeSnapshot) {
        let items = Array(state.items.dropFirst(turnItemOffset))
        var messages = items.compactMap { item -> String? in
            guard case .message(role: "assistant", content: let text) = item else { return nil }
            // 兜底过滤：老会话里已经落盘的压缩记录行（`called … id=call_…`）
            // 不该出现在 Work 转录里。
            let cleaned = BrainContextWindow.strippingToolCallEchoes(text)
            return cleaned.isEmpty ? nil : cleaned
        }
        if let final = finalResponse.read() {
            if final.replacesLast, !messages.isEmpty { messages.removeLast() }
            let cleaned = BrainContextWindow.strippingToolCallEchoes(final.text)
            if !cleaned.isEmpty { messages.append(cleaned) }
        } else if !state.streamingText.isEmpty {
            // A round may have persisted its message before clearing the live
            // buffer. Do not duplicate that same text during the handoff.
            if case .message(role: "assistant", content: let text)? = items.last,
               text == state.streamingText {
                // Already represented by the committed message.
            } else {
                let cleaned = BrainContextWindow.strippingToolCallEchoes(state.streamingText)
                if !cleaned.isEmpty { messages.append(cleaned) }
            }
        }
        let text = messages.joined()
        if !text.isEmpty { turnText = text }
    }

    private func publish(cancelled: Bool? = nil, force: Bool = false) {
        guard let agent, !completionDelivered else { return }
        let state = agent.workRuntimeSnapshot()
        captureText(state)
        let signature = PublishSignature(
            text: turnText,
            itemCount: state.items.count,
            planState: state.plan.steps.map { "\($0.step)|\($0.status)" }.joined(separator: "\n"),
            running: executionTask != nil && !didCancel,
            error: state.lastError)
        if !force, signature == lastPublishSignature { return }
        lastPublishSignature = signature
        let value = Self.makeSnapshot(agent: agent, settings: state.settings, roots: state.roots,
                                      turnItemOffset: turnItemOffset,
                                      text: turnText, cancelled: cancelled ?? didCancel,
                                      isRunning: signature.running)
        snapshot = value
        onUpdate?(value)
    }

    private func finish(cancelled: Bool) {
        guard !completionDelivered, let agent else { return }
        completionDelivered = true
        executionTask = nil
        pollTask?.cancel()
        pollTask = nil
        let state = agent.workRuntimeSnapshot()
        // stop() captured the live partial text before Brain cleared it.
        if !cancelled { captureText(state) }
        lastPublishSignature = nil
        let value = Self.makeSnapshot(agent: agent, settings: state.settings, roots: state.roots,
                                      turnItemOffset: turnItemOffset,
                                      text: turnText, cancelled: cancelled, isRunning: false)
        snapshot = value
        let update = onUpdate
        let complete = onComplete
        onUpdate = nil
        onComplete = nil
        update?(value)
        complete?(value)
    }

    private static func makeSnapshot(agent: BrainAgent, settings: AISettings,
                                     roots: [URL], turnItemOffset: Int,
                                     text: String, cancelled: Bool,
                                     isRunning: Bool) -> Snapshot {
        let state = agent.workRuntimeSnapshot()
        var safeSettings = settings
        safeSettings.apiKey = ""
        let turnItems = Array(state.items.dropFirst(min(turnItemOffset, state.items.count)))
        let calls = turnItems.compactMap { item -> (String, String, String)? in
            guard case .functionCall(let id, let name, let arguments) = item else { return nil }
            return (id, name, arguments)
        }
        let outputs = Dictionary(turnItems.compactMap { item -> (String, String)? in
            guard case .functionCallOutput(let id, let output) = item else { return nil }
            return (id, output)
        }, uniquingKeysWith: { _, latest in latest })
        // 本任务的思考按顺序留下：卡片要展示「为什么这么做」，而不是只有
        // 一串工具调用。agent 的 reasoningLog 是跨步累积的（模型每步都可能
        // 写一段），turnItems 里的 `.reasoning` 只作补充（脚本/回放场景）。
        var reasoning = state.reasoning
        for item in turnItems {
            guard case .reasoning(let summary) = item else { continue }
            let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !reasoning.contains(text) else { continue }
            reasoning.append(text)
        }
        let tools = calls.map { id, name, arguments -> ToolExecution in
            let args = BrainAgent.parseArgs(arguments) ?? [:]
            let command = (args["command"] as? String) ?? (args["cmd"] as? String)
            let output = outputs[id] ?? ""
            let sessionID = output.components(separatedBy: .newlines)
                .first(where: { $0.hasPrefix("session_id: ") })
                .map { String($0.dropFirst("session_id: ".count)) }
            let exitLine = output.components(separatedBy: .newlines)
                .first(where: { $0.hasPrefix("exit: ") })
            let exitCode = exitLine.flatMap { Int32($0.dropFirst("exit: ".count)) }
            return ToolExecution(id: id, name: name, argumentsJSON: arguments, command: command,
                                 output: output, isError: output.hasPrefix("error:"),
                                 exitCode: exitCode, execSessionID: sessionID)
        }
        return Snapshot(sessionID: state.sessionID, text: text, reasoning: reasoning, tools: tools,
                        plan: state.plan,
                        isRunning: isRunning, error: state.lastError, cancelled: cancelled,
                        settings: safeSettings, roots: roots)
    }

    private static func validateRoots(_ roots: [URL]) throws -> [URL] {
        var validated: [URL] = []
        for root in roots {
            let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw BrainError("Work project root is not an existing directory: \(root.path)")
            }
            if !validated.contains(where: { $0.path == canonical.path }) { validated.append(canonical) }
        }
        guard !validated.isEmpty else { throw BrainError("select at least one Work project root") }
        return validated
    }
}
