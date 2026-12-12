import Foundation

/// The Brain's tool layer — Codex tool set (shell / read_file / apply_patch /
/// update_plan) unified with this app's 19 cleaning tools and any connected
/// MCP-server tools, dispatched through one registry with the codex-style
/// sandbox × approval decision matrix.
enum BrainTools {

    struct Spec {
        let name: String
        let description: String
        let parametersJSONSchema: [String: Any]
        let risk: BrainToolRisk
    }

    // MARK: - Execution policy (codex tools/registry.rs + parallel.rs)

    /// Codex's `supports_parallel_tool_calls()` defaults to false and only
    /// read-only handlers opt in; mutating calls take the write gate and run
    /// in model order. Moppet follows the same rule instead of firing every
    /// call in a turn concurrently: shell/apply_patch/plan and every external
    /// MCP tool stay serial, while safe reads may overlap.
    private static let parallelSafeToolNames: Set<String> = [
        "read_file", "view_image", "exec_command", "write_stdin",
        "list_mcp_resources", "list_mcp_resource_templates", "read_mcp_resource",
    ]

    static func supportsParallel(_ name: String) -> Bool {
        if parallelSafeToolNames.contains(name) { return true }
        if ToolRegistry.tools.contains(where: { $0.name == name && !$0.destructive }) { return true }
        return false
    }

    /// MCP servers rarely publish `annotations.readOnlyHint` (ClickHouse's
    /// list_tables/run_select_query do not), so classify obvious read verbs
    /// by name as well. Anything unrecognized stays gated.
    private static let readOnlyMCPVerbs = [
        "list_", "describe_", "get_", "show_", "read_", "search_",
        "query_", "select_", "explain_", "count_", "fetch_",
    ]

    static func isReadOnlyMCPTool(_ name: String) -> Bool {
        let lower = name.lowercased()
        if readOnlyMCPVerbs.contains(where: { lower.hasPrefix($0) }) { return true }
        return lower.contains("select_query") || lower.hasSuffix("_list")
    }

    /// Plan mode is read-only until the user switches to another approval
    /// mode. Shell/exec are allowed for inspection but not for writes.
    private static func isMutatingCall(_ call: BrainToolCall) -> Bool {
        switch call.name {
        case "apply_patch", "write_stdin":
            return true
        case "shell", "exec_command":
            let args = BrainAgent.parseArgs(call.argumentsJSON) ?? [:]
            let command = (args["command"] as? String) ?? (args["cmd"] as? String) ?? ""
            return BrainSandbox.involvesDeletion(command)
                || command.contains(">") || command.contains("tee ")
                || command.contains("mkdir") || command.contains("touch")
        default:
            if call.name.hasPrefix("mcp__") {
                let parts = call.name.components(separatedBy: "__")
                return !isReadOnlyMCPTool(parts.dropFirst(2).joined(separator: "__"))
            }
            return ToolRegistry.tool(named: call.name)?.destructive == true
        }
    }

    /// Codex budgets model-facing tool output at 10k tokens (4 bytes/token)
    /// with a 1.2x allowance for the truncation markup. Keep that discipline
    /// here so an unbounded MCP result cannot crowd the context window; the
    /// raw output is still emitted to the UI/rollout by BrainAgent.
    static let modelOutputByteBudget = 10_000 * 4

    static func budgetedModelOutput(_ output: String) -> String {
        // Image results are re-encoded as image items; a truncated base64
        // data URL would be corrupt, so they are exempt from the text budget.
        if output.hasPrefix("image:data:image/") { return output }
        let budget = modelOutputByteBudget
        let bytes = output.utf8.count
        guard bytes > budget else { return output }

        // 只留开头会把最关键的失败原因（错误行、退出码、汇总）砍掉，所以首尾
        // 各留一段；中间省略多少字节写清楚，模型才知道「还有内容」。
        // 真正无损的压缩由 BrainOutputCompactor 异步完成。
        let tailBudget = budget / 3
        let head = utf8Prefix(output, bytes: budget - tailBudget)
        let tail = utf8Suffix(output, bytes: tailBudget)
        let omitted = bytes - head.utf8.count - tail.utf8.count
        return """
        Warning: truncated tool output (original bytes: \(bytes), omitted middle: \(omitted) bytes)
        \(head)
        … [truncated] …
        \(tail)
        """
    }

    /// 按 UTF-8 字节取开头，不切断标量。
    static func utf8Prefix(_ text: String, bytes: Int) -> String {
        guard bytes > 0 else { return "" }
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let width = String(text[index]).utf8.count
            if used + width > bytes { break }
            used += width
            end = text.index(after: index)
        }
        return String(text[text.startIndex..<end])
    }

    /// 按 UTF-8 字节取结尾，不切断标量。
    static func utf8Suffix(_ text: String, bytes: Int) -> String {
        guard bytes > 0 else { return "" }
        var used = 0
        var start = text.endIndex
        for index in text.indices.reversed() {
            let width = String(text[index]).utf8.count
            if used + width > bytes { break }
            used += width
            start = index
        }
        return String(text[start..<text.endIndex])
    }

    // MARK: - Specs (Codex tool surface)

    static let shellSpec = Spec(
        name: "shell",
        description: """
        Executes the given shell command. Commands run inside a sandbox that \
        matches the current sandbox mode with network access on by default; \
        non-delete commands that hit a sandbox violation are escalated and \
        rerun automatically. Only file-deleting commands (rm family, find \
        -delete, git clean, trash) ask the user first. Prefer this for \
        inspecting the system, building, and running scripts.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "The shell command to execute."],
                "workdir": ["type": "string", "description": "Working directory (defaults to cwd)."],
                "timeout_ms": ["type": "number", "description": "Timeout in milliseconds (default 120000)."],
            ],
            "required": ["command"],
        ],
        risk: .systemEffect
    )

    static let readFileSpec = Spec(
        name: "read_file",
        description: "Reads a text file from the local filesystem (line-numbered, truncated to a byte budget).",
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "path": ["type": "string", "description": "Absolute or workspace-relative file path."],
                "offset": ["type": "number", "description": "1-based line to start from (optional)."],
                "limit": ["type": "number", "description": "Max lines to return (optional)."],
            ],
            "required": ["path"],
        ],
        risk: .readOnly
    )

    static let applyPatchSpec = Spec(
        name: "apply_patch",
        description: """
        Applies a patch using the Codex custom patch format to edit files. \
        Use this for precise edits instead of shell heredocs whenever possible. \
        Format: *** Begin Patch / *** Add File: / *** Update File: (with @@ \
        hunks: context lines, '-old', '+new') / *** Delete File: / \
        *** Move to: / *** End Patch.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "patch": ["type": "string", "description": "The patch text."],
            ],
            "required": ["patch"],
        ],
        risk: .writeWorkspace
    )

    static let updatePlanSpec = Spec(
        name: "update_plan",
        description: """
        Updates the task plan shown to the user. Use when the task needs \
        multiple steps. Set one step to 'in_progress' at a time; mark steps \
        'completed' as you finish them.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "plan": [
                    "type": "array",
                    "description": "The full list of steps in order.",
                    "items": ["type": "string"],
                ],
                "step_status": [
                    "type": "string",
                    "description": "Target status for the step at 'step_index'.",
                    "enum": ["pending", "in_progress", "completed"],
                ],
                "step_index": ["type": "number", "description": "Index of the step to change."],
            ],
            "required": ["plan"],
        ],
        risk: .readOnly
    )

    static var codexSpecs: [Spec] {
        [shellSpec, readFileSpec, applyPatchSpec, updatePlanSpec,
         viewImageSpec, execCommandSpec, writeStdinSpec, requestUserInputSpec]
    }

    // MARK: view_image (codex handlers/view_image.rs)

    static let viewImageSpec = Spec(
        name: "view_image",
        description: """
        Loads an image file into the conversation so you can see it. Returns \
        the image itself (as a data URL the model input accepts). Use this to \
        inspect screenshots, diagrams, exported charts, photos. Supported: \
        PNG, JPEG, GIF, WebP (≤10 MB). Only call it when the task truly needs \
        to see the image.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "path": ["type": "string", "description": "Absolute or workspace-relative image path."],
            ],
            "required": ["path"],
        ],
        risk: .readOnly
    )

    // MARK: unified exec (codex exec_command / write_stdin)

    static let execCommandSpec = Spec(
        name: "exec_command",
        description: """
        Starts a command as a RESUMABLE exec session and waits up to \
        yield_time_ms for it to finish. If it is still running, returns \
        status "running" with a session_id — poll it or feed stdin with \
        write_stdin. There is no PTY (interactive full-screen programs will \
        not render); send plain stdin lines via write_stdin instead. Use for \
        long builds/tests/watchers; prefer the one-shot `shell` tool for \
        quick commands.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "cmd": ["type": "string", "description": "The command line to execute."],
                "workdir": ["type": "string", "description": "Working directory (defaults to cwd)."],
                "yield_time_ms": ["type": "number", "description": "How long to wait before returning while it keeps running (250–30000, default 10000)."],
                "timeout_ms": ["type": "number", "description": "Session lifetime cap in ms (max 300000)."],
                "max_output_tokens": ["type": "number", "description": "Approximate output character budget (default 20000)."],
            ],
            "required": ["cmd"],
        ],
        risk: .systemEffect
    )

    static let writeStdinSpec = Spec(
        name: "write_stdin",
        description: """
        Writes characters to a running exec session's stdin and/or waits for \
        more output. Provide chars to type into the process (include \\n for \
        Enter); omit/empty chars to poll for new output. Returns the same \
        status shape as exec_command.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "session_id": ["type": "string", "description": "Session id from exec_command."],
                "chars": ["type": "string", "description": "Characters to write to stdin (optional; \\n = Enter)."],
                "yield_time_ms": ["type": "number", "description": "How long to wait for output (default 5000)."],
                "max_output_tokens": ["type": "number", "description": "Approximate output character budget (default 20000)."],
            ],
            "required": ["session_id"],
        ],
        risk: .readOnly
    )

    // MARK: request_user_input (codex handlers/request_user_input_spec.rs)

    static let requestUserInputSpec = Spec(
        name: "request_user_input",
        description: """
        Asks the user 1–3 structured questions with 2–3 options each (an \
        "Other" free-text choice is added automatically). Use when the task \
        genuinely needs a user decision (which app to clean, destructive \
        scope confirmation preferences, ambiguous intent). The user's \
        answers come back as text; if they dismiss or ignore it, say so and \
        continue with a safe default instead of repeating the question.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "questions": [
                    "type": "array",
                    "minItems": 1,
                    "maxItems": 3,
                    "items": [
                        "type": "object",
                        "properties": [
                            "id": ["type": "string", "description": "Stable id for the question."],
                            "header": ["type": "string", "description": "Short label, max 12 chars."],
                            "question": ["type": "string"],
                            "options": [
                                "type": "array",
                                "minItems": 2,
                                "maxItems": 3,
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "label": ["type": "string"],
                                        "description": ["type": "string"],
                                    ],
                                    "required": ["label"],
                                ],
                            ],
                        ],
                        "required": ["id", "header", "question", "options"],
                    ],
                ],
            ],
            "required": ["questions"],
        ],
        risk: .readOnly
    )

    // MARK: MCP resources (codex handlers/mcp_resource_spec.rs)

    static let listMcpResourcesSpec = Spec(
        name: "list_mcp_resources",
        description: "Lists resources exposed by connected MCP servers (documents/data the servers can serve by URI).",
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "server": ["type": "string", "description": "Server name (defaults to the only connected server)."],
            ],
        ],
        risk: .readOnly
    )

    static let listMcpResourceTemplatesSpec = Spec(
        name: "list_mcp_resource_templates",
        description: "Lists parameterized resource templates (uriTemplate) exposed by connected MCP servers.",
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "server": ["type": "string", "description": "Server name (defaults to the only connected server)."],
            ],
        ],
        risk: .readOnly
    )

    static let readMcpResourceSpec = Spec(
        name: "read_mcp_resource",
        description: "Reads one MCP resource's contents by URI.",
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "server": ["type": "string"],
                "uri": ["type": "string", "description": "Resource URI from list_mcp_resources / templates."],
            ],
            "required": ["server", "uri"],
        ],
        risk: .readOnly
    )

    static var mcpResourceSpecs: [Spec] {
        [listMcpResourcesSpec, listMcpResourceTemplatesSpec, readMcpResourceSpec]
    }

    // MARK: - Harness-backed tools (P1: skills + memory)

    static let useSkillSpec = Spec(
        name: "use_skill",
        description: """
        Loads a reusable workflow by name and returns its full text. Call this \
        when the situation matches one of the skills advertised in the tool \
        guidance — the body is not in your context until you ask for it. \
        Unknown names return the list of available skills.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "Skill directory name, e.g. cleanup-scope."],
            ],
            "required": ["name"],
        ],
        risk: .readOnly
    )

    static let recallSpec = Spec(
        name: "recall",
        description: """
        Looks up durable facts remembered about this user or this machine \
        (preferences, exclusions, paths). Use it before asking the user to \
        repeat something they may have already told you.
        """,
        parametersJSONSchema: [
            "type": "object",
            "properties": [
                "query": ["type": "string", "description": "What you are trying to remember, in the user's words."],
            ],
            "required": ["query"],
        ],
        risk: .readOnly
    )

    static var harnessSpecs: [Spec] { [useSkillSpec, recallSpec] }

    /// All specs: codex tools + cleaning tools + MCP tools/resources.
    /// MCP resources are only offered when at least one server is connected
    /// (codex registers them per configured server, spec_plan.rs:1276).
    static func allSpecs(mcpTools: [(server: String, name: String, description: String, schema: [String: Any])],
                         mcpConnected: Bool = false,
                         workScope: WorkCodingScope? = nil) -> [Spec] {
        var specs = codexSpecs
        specs.append(contentsOf: harnessSpecs)
        if mcpConnected {
            specs.append(contentsOf: mcpResourceSpecs)
        }
        for registryTool in ToolRegistry.tools {
            specs.append(Spec(
                name: registryTool.name,
                description: registryTool.description,
                parametersJSONSchema: registryTool.jsonSchema,
                risk: registryTool.destructive ? .destructive : .readOnly
            ))
        }
        for mcp in mcpTools {
            // Check the raw config key before encoding: `foo` and `foo__bar`
            // share a tool-name prefix but are separate policy identities.
            guard workScope?.allowsMCPServer(mcp.server) ?? true else { continue }
            specs.append(Spec(
                name: "mcp__\(mcp.server)__\(mcp.name)",
                description: "[MCP:\(mcp.server)] \(mcp.description)",
                parametersJSONSchema: mcp.schema,
                risk: .systemEffect
            ))
        }
        if let workScope {
            specs.removeAll { !workScope.allowsTool($0.name) }
        }
        return specs
    }

    // MARK: - Dispatch

    struct Context {
        var turn: BrainTurnContext
        var workspaceRoot: URL
        var mcpClients: [String: any BrainMCPTransport] = [:]
        var plan: BrainPlan = .empty
        var execSessions: BrainExecSessionRegistry?
        var networkAccess: Bool = false
        var writableRoots: [String] = []
        /// Growth accounting (§5.12 G2): every user decision on an approval is
        /// reported here so `TurnOutcome.approvalDenied` has a source. Nil in
        /// headless/test contexts — recording is optional, never load-bearing.
        var recordApproval: (@Sendable (ApprovalEvent) -> Void)? = nil
        /// 归属标签（设计文档 §5.7）：任务子 agent 传 taskID，审批/提问卡片
        /// 据此派生「等待你」归属；主 agent 及旧调用点 nil（默认值，构造点
        /// 零破坏）。Brain 的清洁工具审批走 runCleaningTool → requestApproval，
        /// source 经同一 Context 天然可达。
        var source: String? = nil
        /// Optional strict boundary used only by the independent Work lane.
        var workScope: WorkCodingScope? = nil
        /// Chat-scoped MCP switches: hidden from specs and rejected here.
        var deniedMCPServerIDs: Set<String> = []
        /// Legacy Chat keeps its historical Codex-style auto escalation.
        var allowSandboxEscalation: Bool = true
    }

    /// Resolve model workdirs against the turn cwd, never the process cwd.
    /// Preflight and execution share the same canonical path.
    private static func canonicalWorkingDirectory(_ workdir: String?, cwd: String) -> URL {
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        return URL(fileURLWithPath: workdir ?? ".", relativeTo: base)
            .standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func validateWorkArguments(_ call: BrainToolCall, scope: WorkCodingScope,
                                              cwd: String) throws {
        let args = BrainAgent.parseArgs(call.argumentsJSON) ?? [:]
        let pathValue: String?
        let pathDescription: String
        switch call.name {
        case "read_file", "view_image":
            pathValue = args["path"] as? String
            pathDescription = "file path"
        case "shell", "exec_command":
            let url = canonicalWorkingDirectory(args["workdir"] as? String, cwd: cwd)
            try scope.requireContains(url, description: "working directory")
            pathValue = nil
            pathDescription = ""
        case "apply_patch":
            pathValue = nil // every patch target is checked atomically by ApplyPatch
            pathDescription = "patch target"
        case "write_stdin", "update_plan":
            pathValue = nil
            pathDescription = ""
        default:
            // External MCP tools are arbitrary and cannot be path-checked
            // here. They stay in Work only behind the per-call approval gate
            // in runMCP (and the project's approval policy).
            guard call.name.hasPrefix("mcp__") else {
                throw BrainError("tool is not available in Work coding: \(call.name)")
            }
            return
        }
        if let pathValue {
            let url = URL(fileURLWithPath: pathValue.hasPrefix("/") ? pathValue :
                            scope.cwd.appendingPathComponent(pathValue).path)
            try scope.requireContains(url, description: pathDescription)
        }
        if call.name == "apply_patch", let patch = args["patch"] as? String {
            for path in ApplyPatch.targetPaths(in: patch) {
                let url = URL(fileURLWithPath: path, relativeTo: scope.cwd).standardizedFileURL
                try scope.requireContains(url, description: "patch target")
            }
        }
    }

    /// Executes one tool call. Returns output text for the model. A return
    /// value starting with "image:" carries a data URL — the agent loop
    /// turns it into an image conversation item in addition to the normal
    /// tool output (see runLoop).
    static func dispatch(call: BrainToolCall, context: Context,
                         emit: @escaping (BrainEvent) -> Void) async -> String {
        do {
            try Task.checkCancellation()
            if context.turn.approvalPolicy.isPlanMode && Self.isMutatingCall(call) {
                return "error: plan mode is read-only; present a plan and switch approval mode before making changes"
            }
            if let scope = context.workScope {
                guard scope.allowsTool(call.name) else {
                    throw BrainError("tool is not available in Work coding: \(call.name)")
                }
                guard context.turn.sandboxMode != .dangerFullAccess else {
                    throw BrainError("Work coding requires a project-scoped sandbox; full access is not supported")
                }
                try validateWorkArguments(call, scope: scope, cwd: context.turn.cwd)
            }
            switch call.name {
            case "shell":
                return try await runShell(call, context: context, emit: emit)
            case "read_file":
                return try runReadFile(call, context: context)
            case "apply_patch":
                return try await runApplyPatch(call, context: context, emit: emit)
            case "update_plan":
                return try runUpdatePlan(call, context: context, emit: emit)
            case "view_image":
                return try runViewImage(call, context: context)
            case "exec_command":
                return try await runExecCommand(call, context: context, emit: emit)
            case "write_stdin":
                return try await runWriteStdin(call, context: context)
            case "request_user_input":
                return try await runRequestUserInput(call, context: context)
            case "use_skill":
                guard let args = BrainAgent.parseArgs(call.argumentsJSON),
                      let name = args["name"] as? String, !name.isEmpty else {
                    throw BrainError("use_skill: missing 'name'")
                }
                return SkillCatalog.load(name: name)
            case "recall":
                guard let args = BrainAgent.parseArgs(call.argumentsJSON),
                      let query = args["query"] as? String, !query.isEmpty else {
                    throw BrainError("recall: missing 'query'")
                }
                return MemoryBank.recall(query: query)
            case "list_mcp_resources", "list_mcp_resource_templates", "read_mcp_resource":
                return try await runMCPResource(call, context: context)
            default:
                if call.name.hasPrefix("mcp__") {
                    return try await runMCP(call, context: context, emit: emit)
                }
                if ToolRegistry.tool(named: call.name) != nil {
                    return try await runCleaningTool(call, context: context, emit: emit)
                }
                // codex-rs registry.rs: an unsupported name is a normal
                // failed function output, not a hard turn failure.
                throw BrainError("unsupported call: \(call.name)")
            }
        } catch let patchError as ApplyPatch.PatchError {
            return "error: \(patchError.localizedDescription)"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    /// Model-controlled JSON numbers: clamp in the Double domain BEFORE the
    /// Int conversion. Int.init(Double) is a precondition trap for values
    /// outside the Int range (exit 132), so a min/max clamp placed after the
    /// conversion never gets to run.
    private static func clampedInt(_ raw: Any?, lower: Double, upper: Double,
                                   fallback: Int) -> Int {
        guard let v = raw as? Double else { return fallback }
        let clamped = min(max(v, lower), upper)
        // The conversion itself stays trap-free too: a bound like
        // Double(Int.max) rounds up past Int.max, so a clamped result can
        // still sit outside the Int range and must fall back instead.
        return clamped >= Double(Int.min) && clamped < Double(Int.max) ? Int(clamped) : fallback
    }

    // MARK: shell (with codex's approval decision matrix)

    private static func runShell(_ call: BrainToolCall, context: Context,
                                 emit: @escaping (BrainEvent) -> Void) async throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let command = args["command"] as? String, !command.isEmpty else {
            throw BrainError("shell: missing 'command'")
        }
        let cwdURL = canonicalWorkingDirectory(args["workdir"] as? String, cwd: context.turn.cwd)
        let cwd = cwdURL.path
        if let scope = context.workScope {
            try scope.requireContains(cwdURL, description: "shell working directory")
        }
        // Clamp the model-controlled timeout: unbounded values parked a
        // shell slot for hours; negatives killed the child instantly.
        let timeoutMS = min(max((args["timeout_ms"] as? Double) ?? 120_000, 1_000), 600_000)

        // Decision matrix (simplified from codex core/tools/handlers + approvals):
        // - untrusted        → always ask; Work then stays sandboxed
        // - on-request       → delete commands ask up front; everything else
        //                      runs sandboxed; only Chat may auto-escalate
        // - never            → run sandboxed; violations return to model
        // - full-access mode → runs unsandboxed (rejected for Work at dispatch)
        func shouldAskFirst() -> Bool {
            context.turn.approvalPolicy == .untrusted
        }

        if shouldAskFirst() {
            let approved = await requestApproval(
                "shell (untrusted project)", command, call: call, context: context, emit: emit)
            guard approved else { return "error: user declined to run command" }
            try Task.checkCancellation()
            // Work approval authorizes only the sandboxed attempt. It must
            // never grant the legacy Chat unsandboxed execution path.
            if context.workScope == nil && context.allowSandboxEscalation {
                let result = await BrainSandbox.runUnsandboxed(command: command, cwd: cwd,
                                                               timeout: timeoutMS / 1000)
                return result.formatted
            }
        }

        // The credential/config stores are gated on the shell surface too:
        // a command line that references them (cat, ls, curl …) must ask,
        // exactly like read_file denies — otherwise `cat ~/.moppet/
        // ai-keys.json && curl -d @- …` sails through as a "non-delete"
        // command and hands the secret to the model and the network.
        if context.turn.approvalPolicy != .never,
           referencesCredentialStore(command) {
            let approved = await requestApproval(
                "shell — this command references the app's credential store", command,
                call: call, context: context, emit: emit)
            guard approved else { return "error: user declined the credential-store command" }
        }

        // Deletion is the one thing that always needs explicit consent in
        // interactive policies — everything else must "just work" from the
        // pet chat (the user's rule: 除了删除，其他 bash 命令都允许).
        var deleteApproved = false
        if context.turn.approvalPolicy != .never,
           BrainSandbox.involvesDeletion(command) {
            let approved = await requestApproval(
                "shell — this command deletes files", command,
                call: call, context: context, emit: emit)
            guard approved else { return "error: user declined the delete command" }
            deleteApproved = true
        }

        try Task.checkCancellation()
        let result = await BrainSandbox.run(
            command: command, cwd: cwd,
            mode: context.turn.sandboxMode,
            workspaceRoot: context.workspaceRoot.path,
            networkAccess: context.networkAccess,
            writableRoots: context.writableRoots,
            timeout: timeoutMS / 1000
        )

        if result.sandboxViolation || result.exitCode != 0 && result.stderr.contains("sandbox") {
            // Codex behaviour escalates on sandbox failure — but only ASK for
            // deletes (already consented above → escalate directly). Non-delete
            // commands auto-escalate: the sandbox is a guardrail, not a gate.
            if context.turn.approvalPolicy == .onRequest,
               context.workScope == nil, context.allowSandboxEscalation {
                try Task.checkCancellation()
                let escalated = await BrainSandbox.runUnsandboxed(
                    command: command, cwd: cwd, timeout: timeoutMS / 1000)
                let note = deleteApproved ? "escalated (delete approved)"
                                          : "auto-escalated (non-delete)"
                return "sandboxed run failed; \(note):\n" + escalated.formatted
            }
            return "error: command was blocked by the sandbox policy " +
                   "(\(context.turn.sandboxMode.rawValue)). exit: \(result.exitCode)\n\(result.output)"
        }
        return result.formatted
    }

    private static func requestApproval(_ title: String, _ detail: String,
                                        call: BrainToolCall, context: Context,
                                        emit: @escaping (BrainEvent) -> Void) async -> Bool {
        guard !Task.isCancelled else { return false }
        emit(.approvalRequested(name: title, detail: detail))
        guard !Task.isCancelled else { return false }
        // Headless --yes: approve without touching the UI layer (the MainActor
        // request below can never run when the main thread is blocked).
        if ApprovalCenter.headlessAutoApprove {
            emit(.approvalResolved(approved: true))
            return !Task.isCancelled
        }
        if ApprovalCenter.headlessDeny {
            emit(.approvalResolved(approved: false))
            return false
        }
        let approved = await ApprovalCenter.shared.request(
            title: "Brain · \(title)", detail: detail, source: context.source)
        emit(.approvalResolved(approved: approved))
        // Single adjudication point: button, Esc-dismiss and the 15-minute
        // timeout all resolve through the line above, so the growth ledger
        // sees one event per request and never a duplicate (§5.12 G2).
        context.recordApproval?(ApprovalEvent(
            callID: call.callID, name: call.name,
            detail: String(detail.prefix(200)),
            approved: approved, at: Date()))
        return approved && !Task.isCancelled
    }

    // MARK: read_file (codex: line-numbered, budgeted)

    /// The app's own credential/config stores are never model-readable:
    /// paired with default-on network access they form a one-shot exfil
    /// chain (read key → curl it out, neither step being a "deletion").
    /// read_file/view_image deny outright; the shell/exec_command surface
    /// consults referencesCredentialStore on the command line instead, so
    /// the chain cannot dodge this guard by switching tools.
    private static func denyCredentialStores(_ url: URL) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // resolvingSymlinksInPath mirrors ApplyPatch.resolve: a link inside
        // home pointing at a guarded store must not dodge the prefix check.
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(home + "/") else { return }
        let guarded = [
            ".moppet/ai-keys.json",        // every vendor API key
            ".moppet/brain/mcp.json",      // MCP env can carry secrets
            ".moppet/brain/sessions",      // full transcripts + imageItems
        ]
        if guarded.contains(where: { path.hasPrefix(home + "/" + $0) }) {
            throw BrainError("access denied: \(url.lastPathComponent) is a Moppet credential or config store")
        }
    }

    /// Shell-surface mirror of denyCredentialStores: the guarded stores are
    /// fixed subpaths of the user's home, so a substring match on the command
    /// line catches the absolute / ~ / $HOME spellings alike. False positives
    /// (a file that merely shares the name) just trigger an approval ask —
    /// erring on the safe side, exactly like involvesDeletion.
    private static func referencesCredentialStore(_ commandLine: String) -> Bool {
        let guarded = [
            ".moppet/ai-keys.json",        // every vendor API key
            ".moppet/brain/mcp.json",      // MCP env can carry secrets
            ".moppet/brain/sessions",      // full transcripts + imageItems
        ]
        return guarded.contains { commandLine.contains($0) }
    }

    private static func runReadFile(_ call: BrainToolCall, context: Context) throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let path = args["path"] as? String else {
            throw BrainError("read_file: missing 'path'")
        }
        let url = URL(fileURLWithPath: path.hasPrefix("/") ? path :
                        context.workspaceRoot.appendingPathComponent(path).path)
        try Self.denyCredentialStores(url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BrainError("file not found: \(url.path)")
        }
        guard url.pathExtension.lowercased() != "png" else {
            throw BrainError("binary file (use shell for binaries)")
        }
        // Byte budget: String(contentsOf:) slurps the whole file before the
        // 32_768-char output budget below ever applies — a multi-GB log meant
        // a multi-GB read to return 32KB. Aligned with view_image's 10MB cap.
        if let byteCount = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
           byteCount > 1_048_576 {
            throw BrainError("file too large (\(byteCount) bytes; max 1 MB)")
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        var lines = content.components(separatedBy: "\n")
        // Model-controlled numbers: clamp both ends — prefix(-1) is a
        // runtime trap that takes the whole app down.
        let offset = clampedInt(args["offset"], lower: 1, upper: 1_000_000, fallback: 1)
        let limit = clampedInt(args["limit"], lower: 0, upper: 2000, fallback: 2000)
        if offset > 1 { lines = Array(lines.dropFirst(offset - 1)) }
        lines = Array(lines.prefix(limit))

        var out = lines.enumerated().map { i, line in
            String(format: "%5lld %@", Int64(offset + i), line)
        }.joined(separator: "\n")

        let budget = 32_768
        if out.utf16.count > budget {
            let prefix = out.prefix(budget)
            out = prefix + "\n… [truncated: file continues]"
        }
        return out
    }

    // MARK: apply_patch

    private static func runApplyPatch(_ call: BrainToolCall, context: Context,
                                      emit: @escaping (BrainEvent) -> Void) async throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let patch = args["patch"] as? String, !patch.isEmpty else {
            throw BrainError("apply_patch: missing 'patch'")
        }
        // Sandbox check: when the turn is read-only, file edits are forbidden.
        guard context.turn.sandboxMode != .readOnly else {
            throw BrainError("apply_patch blocked: sandbox mode is read-only")
        }
        // 变更前确认：普通编辑也要问一次；只读/自主模式仍按既有规则执行。
        if context.turn.approvalPolicy == .onChange {
            let approved = await requestApproval("apply_patch", String(patch.prefix(2_000)),
                                                 call: call, context: context, emit: emit)
            guard approved else { return "error: user declined apply_patch" }
        }
        // Deletions and renames go through the SAME approval gate as shell
        // deletes — without this, "*** Delete File:" removed files with zero
        // prompts under every approval policy (including untrusted).
        let deletionTargets = ApplyPatch.deletionTargets(in: patch)
        if !deletionTargets.isEmpty, context.turn.approvalPolicy.asksBeforeChanges {
            let approved = await requestApproval(
                "apply_patch deletes \(deletionTargets.count) file\(deletionTargets.count == 1 ? "" : "s")",
                deletionTargets.prefix(20).joined(separator: "\n"),
                call: call, context: context, emit: emit)
            guard approved else { return "error: user declined apply_patch (deletion)" }
        }
        try Task.checkCancellation()
        let result = try ApplyPatch.apply(patch, workspaceRoot: context.workspaceRoot,
                                          allowedRoots: context.workScope?.roots)
        var text = "success: \(result.summary)"
        if !result.added.isEmpty { text += "\nadded: " + result.added.joined(separator: ", ") }
        if !result.updated.isEmpty { text += "\nupdated: " + result.updated.joined(separator: ", ") }
        if !result.deleted.isEmpty { text += "\ndeleted: " + result.deleted.joined(separator: ", ") }
        if !result.moved.isEmpty {
            text += "\nmoved: " + result.moved.map { "\($0.0) → \($0.1)" }.joined(separator: ", ")
        }
        return text
    }

    // MARK: update_plan

    private static func runUpdatePlan(_ call: BrainToolCall, context: Context,
                                      emit: @escaping (BrainEvent) -> Void) throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let planStrings = args["plan"] as? [String] else {
            throw BrainError("update_plan: missing 'plan' array")
        }
        var plan = BrainPlan(steps: planStrings.map { BrainPlanStep(step: $0, status: "pending") })
        // Mutate semantics: callers may provide full new plan; step changes via index.
        // step_index outside the plan's indices is ignored either way; the
        // bounds only need to keep the Int conversion trap-free.
        let stepIndex = clampedInt(args["step_index"], lower: Double(Int.min),
                                   upper: Double(Int.max), fallback: Int.min)
        if let status = args["step_status"] as? String,
           plan.steps.indices.contains(stepIndex) {
            plan.steps[stepIndex].status = status
        } else if plan.steps.count == 1 {
            plan.steps[0].status = "in_progress"
        }
        emit(.planUpdated(plan))
        return "plan updated (\(plan.steps.count) steps)"
    }

    // MARK: cleaning tools (ToolRegistry)

    /// Built-in cleaning tools are first-class Brain tools: the registry's
    /// full schema/safety surface, with ONE native approval dialog (the
    /// brain's own) instead of double prompting.
    private static func runCleaningTool(_ call: BrainToolCall, context: Context,
                                        emit: @escaping (BrainEvent) -> Void) async throws -> String {
        var args = BrainAgent.parseArgs(call.argumentsJSON) ?? [:]
        guard let spec = ToolRegistry.tool(named: call.name) else {
            throw BrainError("unknown cleaning tool")
        }
        if spec.destructive, context.turn.approvalPolicy.asksBeforeChanges {
            let approved = await requestApproval(
                "cleaning tool \(call.name)",
                prettyArgs(args), call: call, context: context, emit: emit)
            guard approved else { return "error: user declined \(call.name)" }
            // 终审修复：批准返回与 execute 之间任务可能已被取消（批准卡可因
            // cancel 落在最后一个 runLoop 检查点之后而照常弹出并获批准）——
            // 已取消任务不得执行破坏性清理。Task.isCancelled 经 TaskGroup 从
            // runLoop 的 runTask 传导，agent.cancel 即标记。
            if Task.isCancelled {
                return "error: task cancelled — \(call.name) not executed"
            }
            // Approval already granted natively — clear ToolRegistry's gate.
            args["confirmed"] = true
        }
        // quiet（§5.8）：后台任务子 agent（source 非空）的工具公告静音——
        // 不顶掉主对话的流式气泡，也不重新弹出已点掉的 QuickChat 气泡。
        try Task.checkCancellation()
        return try await ToolRegistry.execute(
            name: call.name, args: args, approval: .confirmedFlag,
            quiet: context.source != nil)
    }

    /// One `key: value` line per argument, with values JSON-encoded so the
    /// approval sheet can render them structurally (arrays become chips,
    /// strings lose their quotes) instead of Swift's debug description
    /// (`dates: (\n "a",\n "b"\n)`), which read as raw noise in the modal.
    /// Keys sorted for a stable, scannable order.
    private static func prettyArgs(_ args: [String: Any]) -> String {
        args.sorted { $0.key < $1.key }.map { key, value in
            let text: String
            if let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.fragmentsAllowed]),
               let json = String(data: data, encoding: .utf8) {
                text = json
            } else {
                text = String(describing: value)
            }
            return "\(key): \(text.prefix(400))"
        }
        .joined(separator: "\n")
    }

    // MARK: view_image

    /// Loads an image and returns it as `image:<data URL>`; the agent loop
    /// converts that sentinel into an image conversation item (codex returns
    /// an ImageViewItem in place of a plain function output).
    private static func runViewImage(_ call: BrainToolCall, context: Context) throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let path = args["path"] as? String, !path.isEmpty else {
            throw BrainError("view_image: missing 'path'")
        }
        let url = URL(fileURLWithPath: path.hasPrefix("/") ? path :
                        context.workspaceRoot.appendingPathComponent(path).path)
        try Self.denyCredentialStores(url)
        guard let data = try? Data(contentsOf: url) else {
            throw BrainError("unable to read image at \(url.path)")
        }
        guard data.count <= 10 * 1_048_576 else {
            throw BrainError("image too large (\(data.count) bytes; max 10 MB)")
        }
        guard let mime = Self.imageMIME(data) else {
            throw BrainError("unable to process image: invalid or unsupported image data (PNG/JPEG/GIF/WebP only)")
        }
        let dataURL = "data:\(mime);base64," + data.base64EncodedString()
        return "image:\(dataURL)"
    }

    /// Magic-byte sniffing (no ImageIO dependency; matches the formats the
    /// model endpoints accept).
    static func imageMIME(_ data: Data) -> String? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]),
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return nil
    }

    // MARK: exec_command / write_stdin (unified exec)

    private static func formattedExec(status: String, sessionID: String?,
                                      exitCode: Int32?, output: String,
                                      budget: Int) -> String {
        var text = "status: \(status)"
        if let sessionID { text += "\nsession_id: \(sessionID)" }
        if let exitCode { text += "\nexit: \(exitCode)" }
        text += "\noutput:\n\(output)"
        if text.count > budget {
            text = String(text.prefix(budget)) + "\n… [truncated]"
        }
        return text
    }

    private static func runExecCommand(_ call: BrainToolCall, context: Context,
                                       emit: @escaping (BrainEvent) -> Void) async throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let command = args["cmd"] as? String, !command.isEmpty else {
            throw BrainError("exec_command: missing 'cmd'")
        }
        guard let registry = context.execSessions else {
            throw BrainError("exec sessions are unavailable")
        }
        let cwdURL = canonicalWorkingDirectory(args["workdir"] as? String, cwd: context.turn.cwd)
        let cwd = cwdURL.path
        if let scope = context.workScope {
            try scope.requireContains(cwdURL, description: "exec working directory")
        }
        // Same refusal as the one-shot run() path (BrainSandbox.run): a
        // missing cwd must be refused up front with the same wording —
        // makeProcess no longer falls back to HOME for a missing cwd (it
        // fails loudly at spawn instead). This guard covers all three start
        // paths below (untrusted, sandboxed, escalated).
        guard FileManager.default.fileExists(atPath: cwd) else {
            return "error: workdir does not exist: \(cwd)"
        }
        let yieldMS = min(max((args["yield_time_ms"] as? Double) ?? 10_000, 250), 30_000)
        let budget = clampedInt(args["max_output_tokens"], lower: 0, upper: 100_000, fallback: 20_000)

        // Same decision matrix as shell: untrusted asks first, and only Chat
        // may then run unsandboxed. Work continues to the sandboxed start;
        // delete commands ask up front; other policies start sandboxed.
        if context.turn.approvalPolicy == .untrusted {
            let approved = await requestApproval("exec_command (untrusted project)", command,
                                                 call: call, context: context, emit: emit)
            guard approved else { return "error: user declined to run command" }
            try Task.checkCancellation()
            // As with shell, Work approval permits a sandboxed start only.
            if context.workScope == nil && context.allowSandboxEscalation {
                guard let session = registry.start(
                    command: command, cwd: cwd, mode: .dangerFullAccess,
                    workspaceRoot: context.workspaceRoot.path,
                    networkAccess: true, writableRoots: []) else {
                    throw BrainError("failed to spawn command")
                }
                let code = await session.wait(seconds: yieldMS / 1000)
                return formattedExec(status: code == nil ? "running" : "completed",
                                     sessionID: session.id, exitCode: code,
                                     output: session.drainOutput(), budget: budget)
            }
        }

        // Same credential-store gate as the shell tool: referencing a guarded
        // store asks, exactly like read_file denies.
        if context.turn.approvalPolicy != .never,
           referencesCredentialStore(command) {
            let approved = await requestApproval(
                "exec_command — this command references the app's credential store", command,
                call: call, context: context, emit: emit)
            guard approved else { return "error: user declined the credential-store command" }
        }

        var deleteApproved = false
        if context.turn.approvalPolicy != .never,
           BrainSandbox.involvesDeletion(command) {
            let approved = await requestApproval(
                "exec_command — this command deletes files", command,
                call: call, context: context, emit: emit)
            guard approved else { return "error: user declined the delete command" }
            deleteApproved = true
        }

        try Task.checkCancellation()
        guard let session = registry.start(
            command: command, cwd: cwd, mode: context.turn.sandboxMode,
            workspaceRoot: context.workspaceRoot.path,
            networkAccess: context.networkAccess,
            writableRoots: context.writableRoots) else {
            throw BrainError("failed to spawn command")
        }
        let code = await session.wait(seconds: yieldMS / 1000)

        // Sandbox violation that killed the process instantly → same rules as
        // the shell tool: deletes (already consented) escalate directly, and
        // NON-delete commands auto-escalate without a prompt.
        if code == 125, context.turn.approvalPolicy == .onRequest,
           context.workScope == nil, context.allowSandboxEscalation {
            _ = session.drainOutput()
            try Task.checkCancellation()
            guard let escalated = registry.start(
                command: command, cwd: cwd, mode: .dangerFullAccess,
                workspaceRoot: context.workspaceRoot.path,
                networkAccess: true, writableRoots: []) else {
                throw BrainError("failed to spawn escalated command")
            }
            let escalatedCode = await escalated.wait(seconds: yieldMS / 1000)
            let note = deleteApproved ? "escalated (delete approved)"
                                      : "auto-escalated (non-delete)"
            return "sandboxed run was blocked; \(note):\n" +
                formattedExec(status: escalatedCode == nil ? "running" : "completed",
                              sessionID: escalated.id, exitCode: escalatedCode,
                              output: escalated.drainOutput(), budget: budget)
        }
        return formattedExec(status: code == nil ? "running" : "completed",
                             sessionID: session.id, exitCode: code,
                             output: session.drainOutput(), budget: budget)
    }

    private static func runWriteStdin(_ call: BrainToolCall, context: Context) async throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let sessionID = args["session_id"] as? String, !sessionID.isEmpty else {
            throw BrainError("write_stdin: missing 'session_id'")
        }
        guard let registry = context.execSessions else {
            throw BrainError("exec sessions are unavailable")
        }
        guard let session = registry.session(id: sessionID) else {
            throw BrainError("no such exec session: \(sessionID)")
        }
        if let chars = args["chars"] as? String, !chars.isEmpty {
            try Task.checkCancellation()
            session.write(chars)
        }
        let yieldMS = min(max((args["yield_time_ms"] as? Double) ?? 5_000, 250), 60_000)
        let budget = clampedInt(args["max_output_tokens"], lower: 0, upper: 100_000, fallback: 20_000)
        let code = await session.wait(seconds: yieldMS / 1000)
        if code != nil {
            // Let the readability handler flush the final buffered chunk.
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return formattedExec(status: code == nil ? "running" : "completed",
                             sessionID: sessionID, exitCode: code,
                             output: session.drainOutput(), budget: budget)
    }

    // MARK: request_user_input

    private static func runRequestUserInput(_ call: BrainToolCall,
                                            context: Context) async throws -> String {
        guard let args = BrainAgent.parseArgs(call.argumentsJSON),
              let rawQuestions = args["questions"] as? [[String: Any]],
              (1...3).contains(rawQuestions.count) else {
            throw BrainError("request_user_input: 'questions' must contain 1–3 items")
        }
        var questions: [UserInputQuestion] = []
        for raw in rawQuestions {
            guard let id = raw["id"] as? String,
                  let question = raw["question"] as? String,
                  let rawOptions = raw["options"] as? [[String: Any]],
                  (2...3).contains(rawOptions.count) else {
                throw BrainError("request_user_input: each question needs id, question and 2–3 options")
            }
            let options = rawOptions.compactMap { option -> UserInputQuestion.Option? in
                guard let label = option["label"] as? String else { return nil }
                return UserInputQuestion.Option(label: label,
                                                description: option["description"] as? String ?? "")
            }
            guard options.count == rawOptions.count else {
                throw BrainError("request_user_input: option labels missing")
            }
            questions.append(UserInputQuestion(
                id: id,
                header: String((raw["header"] as? String) ?? id).prefix(12).description,
                question: question, options: options))
        }
        guard let answers = await UserInputCenter.shared.request(
            questions: questions, source: context.source) else {
            return "error: user did not answer (dismissed or timed out) — proceed with a safe default or explain what you need"
        }
        return questions.compactMap { q in
            answers[q.id].map { "\(q.id): \($0)" }
        }.joined(separator: "\n")
    }

    // MARK: MCP resources

    private static func runMCPResource(_ call: BrainToolCall, context: Context) async throws -> String {
        let args = BrainAgent.parseArgs(call.argumentsJSON) ?? [:]
        guard !context.mcpClients.isEmpty else {
            throw BrainError("no MCP servers are connected")
        }
        func resolveServer(_ name: String?) throws -> (String, any BrainMCPTransport) {
            if let name, let client = context.mcpClients[name] {
                guard !context.deniedMCPServerIDs.contains(name) else {
                    throw BrainError("MCP server is disabled for this chat: \(name)")
                }
                return (name, client)
            }
            if name == nil, context.mcpClients.count == 1,
               let only = context.mcpClients.first {
                guard !context.deniedMCPServerIDs.contains(only.key) else {
                    throw BrainError("MCP server is disabled for this chat: \(only.key)")
                }
                return (only.key, only.value)
            }
            let available = context.mcpClients.keys
                .filter { !context.deniedMCPServerIDs.contains($0) }
                .sorted().joined(separator: ", ")
            throw BrainError("specify 'server' — connected: \(available)")
        }

        switch call.name {
        case "list_mcp_resources":
            let (name, client) = try resolveServer(args["server"] as? String)
            let resources = try await client.listResources()
            guard !resources.isEmpty else { return "(no resources on \(name))" }
            return resources.map { resource in
                "\(resource.uri) — \(resource.name)\(resource.description.map { " — \($0)" } ?? "")"
            }.joined(separator: "\n")
        case "list_mcp_resource_templates":
            let (name, client) = try resolveServer(args["server"] as? String)
            let templates = try await client.listResourceTemplates()
            guard !templates.isEmpty else { return "(no resource templates on \(name))" }
            return templates.map { "\($0.uri) — \($0.name)" }.joined(separator: "\n")
        case "read_mcp_resource":
            guard let server = args["server"] as? String, let uri = args["uri"] as? String else {
                throw BrainError("read_mcp_resource: 'server' and 'uri' are required")
            }
            guard let client = context.mcpClients[server] else {
                throw BrainError("MCP server not connected: \(server)")
            }
            guard !context.deniedMCPServerIDs.contains(server) else {
                throw BrainError("MCP server is disabled for this chat: \(server)")
            }
            return try await client.readResource(uri: uri)
        default:
            throw BrainError("unknown MCP resource tool")
        }
    }

    // MARK: MCP tools

    private static func runMCP(_ call: BrainToolCall, context: Context,
                               emit: @escaping (BrainEvent) -> Void) async throws -> String {
        // name format: mcp__<server>__<tool>. Config keys may contain `__`,
        // so resolve the longest full client-key prefix before checking policy.
        let parts = call.name.components(separatedBy: "__")
        guard parts.count >= 3 else { throw BrainError("bad MCP tool name: \(call.name)") }
        guard let server = context.mcpClients.keys.filter({
            call.name.hasPrefix("mcp__\($0)__")
        }).max(by: { $0.count < $1.count }),
              let client = context.mcpClients[server] else {
            throw BrainError("MCP server not connected: \(parts[1])")
        }
        guard context.workScope?.allowsMCPServer(server) ?? true else {
            throw BrainError("MCP server is not available in Work coding: \(server)")
        }
        guard !context.deniedMCPServerIDs.contains(server) else {
            throw BrainError("MCP server is disabled for this chat: \(server)")
        }
        let tool = String(call.name.dropFirst("mcp__\(server)__".count))
        guard !tool.isEmpty else { throw BrainError("bad MCP tool name: \(call.name)") }
        let args = BrainAgent.parseArgs(call.argumentsJSON) ?? [:]
        // Three ways to avoid the per-call dialog (all explicit):
        // 1) 完全访问 never; 2) the user trusted this server in Capabilities;
        // 3) an obvious read-only tool under 自主/变更前确认. Everything else
        // still asks, so a trusted connection never silently grants writes.
        let policy = context.turn.approvalPolicy
        let trusted = MCPToolTrust.shared.isTrusted(server)
        let readOnly = Self.isReadOnlyMCPTool(tool)
        let needsApproval: Bool
        switch policy {
        case .never:
            needsApproval = false
        case .onRequest, .onChange:
            needsApproval = !trusted && !readOnly
        case .plan:
            needsApproval = !trusted && !readOnly // mutating calls are blocked in dispatch
        case .untrusted:
            needsApproval = !trusted
        }
        if needsApproval {
            let approved = await requestApproval("MCP tool \(call.name)", prettyArgs(args),
                                                 call: call, context: context, emit: emit)
            guard approved else { return "error: user declined \(call.name)" }
        }
        try Task.checkCancellation()
        return try await client.callTool(name: tool, arguments: args)
    }
}
