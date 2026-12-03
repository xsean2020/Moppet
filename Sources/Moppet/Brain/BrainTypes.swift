import Foundation

/// The Brain — a faithful Swift port of OpenAI Codex's agent capability set,
/// serving as the desktop pet's brain. Type system mirrors
/// codex-rs/protocol: approval policies, sandbox modes, and event stream.
///
/// Sources studied: codex-rs `core/` (agent loop, tools, SSE client),
/// `protocol/` (AskForApproval, SandboxMode), `apply-patch/` (patch format),
/// `rollout/` (JSONL session records), `rmcp-client/` (MCP), `agents_md.rs`.
/// License: Apache-2.0 (upstream openai/codex).

// MARK: - Approval policy (protocol.rs AskForApproval)

enum BrainApprovalPolicy: String, Codable, CaseIterable, Identifiable {
    /// Legacy codex `untrusted`: every command needs approval. Kept decodable
    /// for old rollouts/configs but hidden from the new four-mode menu.
    case untrusted
    /// 计划模式：只读，先出计划；切换模式后才允许写操作。
    case plan
    /// 变更前确认：读取与 MCP 只读工具直接运行，改文件/删除前询问。
    case onChange = "on-change"
    /// 自主模式（codex on-request）：只在有风险时询问。
    case onRequest = "on-request"
    /// 完全访问（codex never）：减少确认次数，失败直接回模型。
    case never

    var id: String { rawValue }

    /// The four modes shown in the approval menu, in the same order as the
    /// reference UI. `.untrusted` stays valid on disk but is legacy-only.
    static var menuCases: [BrainApprovalPolicy] { [.plan, .onChange, .onRequest, .never] }

    var displayName: String {
        switch self {
        case .untrusted: "Untrusted (legacy: ask for every command)"
        case .plan: "Plan (present a plan before edits)"
        case .onChange: "Confirm changes (ask before file changes)"
        case .onRequest: "Autonomous (ask when risky)"
        case .never: "Full access (fewer confirmations)"
        }
    }

    /// Compact label for space-constrained menus — the full semantics live
    /// in the menu's tooltip (fixed-width pickers truncated displayName).
    var shortName: String {
        switch self {
        case .untrusted: "Ask always"
        case .plan: "Plan mode"
        case .onChange: "Confirm changes"
        case .onRequest: "Autonomous"
        case .never: "Full access"
        }
    }

    /// Plan mode keeps the session read-only until the user switches mode.
    var isPlanMode: Bool { self == .plan }

    /// Whether a potentially risky change still needs a confirmation.
    var asksBeforeChanges: Bool { self != .never }
}

// MARK: - Sandbox mode (config_types.rs SandboxMode)

enum BrainSandboxMode: String, Codable, CaseIterable, Identifiable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"
    case dangerFullAccess = "danger-full-access"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .readOnly: "Read-only"
        case .workspaceWrite: "Workspace write"
        case .dangerFullAccess: "Full access (danger)"
        }
    }
}

/// Per-turn context, equivalent of codex TurnContext. `networkAccess` and
/// `writableRoots` mirror codex `sandbox_workspace_write.{network_access,
/// writable_roots}`; they decode as defaults so pre-v15.26 rollouts resume.
struct BrainTurnContext: Codable {
    var cwd: String
    var sandboxMode: BrainSandboxMode
    var approvalPolicy: BrainApprovalPolicy
    var model: String
    var networkAccess: Bool?
    var writableRoots: [String]?
    /// When this turn began — the anchor `wallSeconds` and the
    /// "re-asked within 120s" signal need (design doc §5.12, G3).
    var startedAt: Date?

    init(cwd: String, sandboxMode: BrainSandboxMode,
         approvalPolicy: BrainApprovalPolicy, model: String,
         networkAccess: Bool? = nil, writableRoots: [String]? = nil,
         startedAt: Date? = nil) {
        self.cwd = cwd
        self.sandboxMode = sandboxMode
        self.approvalPolicy = approvalPolicy
        self.model = model
        self.networkAccess = networkAccess
        self.writableRoots = writableRoots
        self.startedAt = startedAt
    }

    // Keys stay camelCase (the pre-synthesized encoding) so existing rollout
    // files keep decoding; only the new fields are optional additions.
    private enum CodingKeys: String, CodingKey {
        case cwd, sandboxMode, approvalPolicy, model, networkAccess, writableRoots, startedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cwd = try c.decode(String.self, forKey: .cwd)
        sandboxMode = try c.decode(BrainSandboxMode.self, forKey: .sandboxMode)
        approvalPolicy = try c.decode(BrainApprovalPolicy.self, forKey: .approvalPolicy)
        model = try c.decode(String.self, forKey: .model)
        networkAccess = try c.decodeIfPresent(Bool.self, forKey: .networkAccess)
        writableRoots = try c.decodeIfPresent([String].self, forKey: .writableRoots)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
    }
}

// MARK: - Response items (Responses-API shaped conversation items)

enum BrainResponseItem: Codable, Equatable {
    case message(role: String, content: String)
    case reasoning(summary: String)
    case functionCall(callID: String, name: String, arguments: String)
    case functionCallOutput(callID: String, output: String)
    case plan(steps: [BrainPlanStep])
    /// An image entering the conversation — either a `view_image` tool result
    /// (codex `ImageViewItem`, callID = the tool call) or a user-attached
    /// image (callID = "user"). Carries a `data:` URL so it survives the
    /// rollout round-trip; each transport re-encodes it natively
    /// (Responses `input_image` / SDK image part).
    case imageItem(callID: String, dataURL: String)
    /// 任务完成/失败/取消后写进主 transcript 的结果卡（编码 "task_result"，
    /// 设计文档 §5.5）。旧构建读到这一行会在 init(from:) 抛错并由
    /// BrainRollout.readRecords 的 try? 跳过——丢行不炸会话。
    case taskResult(taskID: String, title: String, status: String,
                    summary: String, usageTokens: Int?)

    private enum CodingKeys: String, CodingKey {
        case type, role, content, summary, callID = "call_id", name, arguments, output, steps
        case dataURL = "data_url"
        case taskID = "task_id", title, status, usageTokens = "usage_tokens"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "message":
            self = .message(role: try c.decode(String.self, forKey: .role),
                            content: try c.decode(String.self, forKey: .content))
        case "reasoning":
            self = .reasoning(summary: try c.decodeIfPresent(String.self, forKey: .summary) ?? "")
        case "function_call":
            self = .functionCall(callID: try c.decode(String.self, forKey: .callID),
                                 name: try c.decode(String.self, forKey: .name),
                                 arguments: try c.decode(String.self, forKey: .arguments))
        case "function_call_output":
            self = .functionCallOutput(callID: try c.decode(String.self, forKey: .callID),
                                       output: try c.decode(String.self, forKey: .output))
        case "plan":
            self = .plan(steps: try c.decodeIfPresent([BrainPlanStep].self, forKey: .steps) ?? [])
        case "image":
            self = .imageItem(callID: try c.decodeIfPresent(String.self, forKey: .callID) ?? "user",
                              dataURL: try c.decode(String.self, forKey: .dataURL))
        case "task_result":
            self = .taskResult(taskID: try c.decode(String.self, forKey: .taskID),
                               title: try c.decode(String.self, forKey: .title),
                               status: try c.decode(String.self, forKey: .status),
                               summary: try c.decode(String.self, forKey: .summary),
                               usageTokens: try c.decodeIfPresent(Int.self, forKey: .usageTokens))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown item type")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .message(let role, let content):
            try c.encode("message", forKey: .type)
            try c.encode(role, forKey: .role)
            try c.encode(content, forKey: .content)
        case .reasoning(let summary):
            try c.encode("reasoning", forKey: .type)
            try c.encode(summary, forKey: .summary)
        case .functionCall(let callID, let name, let arguments):
            try c.encode("function_call", forKey: .type)
            try c.encode(callID, forKey: .callID)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case .functionCallOutput(let callID, let output):
            try c.encode("function_call_output", forKey: .type)
            try c.encode(callID, forKey: .callID)
            try c.encode(output, forKey: .output)
        case .plan(let steps):
            try c.encode("plan", forKey: .type)
            try c.encode(steps, forKey: .steps)
        case .imageItem(let callID, let dataURL):
            try c.encode("image", forKey: .type)
            try c.encode(callID, forKey: .callID)
            try c.encode(dataURL, forKey: .dataURL)
        case .taskResult(let taskID, let title, let status, let summary, let usageTokens):
            try c.encode("task_result", forKey: .type)
            try c.encode(taskID, forKey: .taskID)
            try c.encode(title, forKey: .title)
            try c.encode(status, forKey: .status)
            try c.encode(summary, forKey: .summary)
            try c.encodeIfPresent(usageTokens, forKey: .usageTokens)
        }
    }
}

// MARK: - Plan (codex update_plan tool model)

struct BrainPlanStep: Codable, Equatable, Identifiable {
    var id = UUID()
    var step: String
    var status: String   // pending | in_progress | completed

    private enum CodingKeys: String, CodingKey { case id, step, status }
    init(step: String, status: String) {
        self.step = step
        self.status = status
    }
}

struct BrainPlan: Codable, Equatable {
    var steps: [BrainPlanStep] = []

    static let empty = BrainPlan()
}

// MARK: - Live events emitted to UI / pet (EventMsg analogue)

enum BrainEvent {
    case turnStarted
    case assistantMessageDelta(String)
    case reasoningDelta(String)
    case toolStarted(name: String, callID: String)
    case toolFinished(name: String, callID: String, output: String, isError: Bool)
    case approvalRequested(name: String, detail: String)
    case approvalResolved(approved: Bool)
    case planUpdated(BrainPlan)
    case turnCompleted(outputMessage: String?, usage: BrainUsage?)
    case error(String)
    /// 可靠空闲信号：isRunning 归位**之后**同步 emit（runTask 收尾 / cancel /
    /// compactNow defer 三个清 flag 点，设计文档 §5.3）。stale loop（generation
    /// 不匹配）不 emit。人车道续发唯一驱动源——不用 .turnCompleted，它在
    /// runLoop 内部 emit、早于 flag 归位。
    case turnSettled
    /// 任务车道事件（设计文档 §5.4）——scheduler 发，主 agent 的 onEvent
    /// 转发给 scheduler；status: "completed"|"failed"|"cancelled"。
    case taskQueued(taskID: String, title: String)
    case taskStarted(taskID: String, title: String)
    case taskEnded(taskID: String, title: String, status: String)
}

struct BrainUsage: Equatable {
    var inputTokens: Int
    var outputTokens: Int
    var totalTokens: Int { inputTokens + outputTokens }
}

// MARK: - Tool call / dispatch model

struct BrainToolCall: Equatable {
    let callID: String
    let name: String
    let argumentsJSON: String
}

struct BrainToolOutput {
    let callID: String
    let output: String
    let isError: Bool
}

/// How a tool wants to be executed w.r.t. sandbox & approval — mirrors the
/// codex shell-tool decision matrix.
enum BrainToolRisk {
    /// Read-only, no side effects: run without sandbox or approval.
    case readOnly
    /// Writes inside the workspace: runs sandboxed under the turn's mode.
    case writeWorkspace
    /// Arbitrary system effects: requires escalation decision.
    case systemEffect
    /// Destructive cleaning tool: always requires explicit user approval.
    case destructive
}

// MARK: - Errors

struct BrainError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
