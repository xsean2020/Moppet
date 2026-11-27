import Foundation
import SwiftUI

/// 助手能力层（对照 html 原型 assistant.html capabilities 段）：
/// Skills = 可复用指令；MCP = 外部工具连接。与原型一致的两条边界在
/// Swift 里以真实机制成立：
/// - Skill 启用只让它出现在选择器里，选中后把指令注入**当回合的
///   developer 消息**（真实生效）；不授予任何文件/命令权限。
/// - MCP 服务器配置落在真实的 `~/.moppet/brain/mcp.json`（stdio）与
///   `~/.moppet/brain/mcp-http.json`（HTTP 展示项）；连接/测试是真实的
///   JSON-RPC 握手 + tools/list（stdio）。普通聊天不通过选择器调用
///   MCP 工具（Brain 的既有 MCP 工具接入不受本页影响）。

// MARK: - Skills

/// 一条可复用任务指令（原型 skills 表的逐字段对应）。
struct AssistantSkill: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var command: String
    var skillDescription: String
    /// "chat"（普通聊天与 Workspace）| "workspace"（仅已授权 Workspace）。
    var scope: String
    var enabled: Bool
    var instructions: String
    var source: String

    enum CodingKeys: String, CodingKey {
        case id, name, command, scope, enabled, instructions, source
        case skillDescription = "description"
    }

    var isWorkspaceOnly: Bool { scope == "workspace" }

    /// 原型 skillAllowed：启用且（非项目技能 或 当前处于 Workspace 模式）。
    func allowed(inWorkspace mode: Bool) -> Bool {
        enabled && (!isWorkspaceOnly || mode)
    }
}

/// 技能库：内置种子 + 用户自定义，持久化到
/// `~/Library/Application Support/Moppet/skills.json`。
@MainActor
final class SkillsStore: ObservableObject {
    static let shared = SkillsStore()

    @Published private(set) var skills: [AssistantSkill] = []

    /// 「在助手中选择使用」的一次性传递：助手页在回到聊天时消费后清空。
    @Published var pendingSkillID = ""

    func queuePendingSkill(_ id: String) {
        pendingSkillID = id
    }

    @discardableResult
    func takePendingSkill() -> String? {
        guard !pendingSkillID.isEmpty else { return nil }
        let pending = pendingSkillID
        pendingSkillID = ""
        return pending
    }

    /// Smoke/probe 可重定向（默认为真实用户文件）。
    nonisolated(unsafe) static var storeFileOverride: URL?

    nonisolated static var storeFile: URL {
        if let storeFileOverride { return storeFileOverride }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Moppet", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("skills.json")
    }

    private init() { reload() }

    func reload() {
        if let data = try? Data(contentsOf: Self.storeFile),
           let decoded = try? JSONDecoder().decode([AssistantSkill].self, from: data),
           !decoded.isEmpty {
            skills = decoded
        } else {
            skills = Self.seedSkills
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(skills) else { return }
        try? data.write(to: Self.storeFile, options: .atomic)
    }

    func skill(_ id: String) -> AssistantSkill? { skills.first { $0.id == id } }

    /// 原型 toggle-skill 文案：启用/停用的反馈如实描述影响范围。
    @discardableResult
    func setEnabled(_ id: String, _ enabled: Bool) -> AssistantSkill? {
        guard let index = skills.firstIndex(where: { $0.id == id }) else { return nil }
        skills[index].enabled = enabled
        save()
        return skills[index]
    }

    /// 自定义技能追加（管理页「添加 Skill」）。
    func add(_ skill: AssistantSkill) {
        skills.append(skill)
        save()
    }

    func update(_ skill: AssistantSkill) {
        guard let index = skills.firstIndex(where: { $0.id == skill.id }) else { return }
        skills[index] = skill
        save()
    }

    /// 内置种子不可删除（原型口径「内置演示技能」）；自定义技能可移除。
    func remove(_ id: String) {
        guard skill(id) != nil, !Self.seedSkills.contains(where: { $0.id == id }) else { return }
        skills.removeAll { $0.id == id }
        save()
    }

    func isBuiltin(_ id: String) -> Bool { Self.seedSkills.contains { $0.id == id } }

    /// 原型内置四条技能（id/文案逐字对应 assistant.html capabilities 段）。
    static let seedSkills: [AssistantSkill] = [
        AssistantSkill(
            id: "clear-writing", name: "清晰表达", command: "clear-writing",
            skillDescription: "把说明组织成结论、依据和下一步，保留事实与边界。",
            scope: "chat", enabled: true,
            instructions: "先给出结论，再解释依据，最后列出可执行的下一步。避免含糊表达，不编造事实。",
            source: "内置 · instructions/clear-writing"),
        AssistantSkill(
            id: "daily-plan", name: "工作规划", command: "daily-plan",
            skillDescription: "按目标、优先级与下一步整理工作，不访问本地文件。",
            scope: "chat", enabled: true,
            instructions: "将目标拆为三项：目标、优先事项、下一步。只基于本条消息进行规划。",
            source: "内置 · instructions/daily-plan"),
        AssistantSkill(
            id: "project-review", name: "项目检查", command: "project-review",
            skillDescription: "按检查、变更、验证组织项目任务；仅用于已授权的 Workspace 项目。",
            scope: "workspace", enabled: true,
            instructions: "按检查、变更、验证三段组织回复；只描述将要做的演示操作，不夸大结果。",
            source: "内置 · instructions/project-review"),
        AssistantSkill(
            id: "release-notes", name: "更新说明", command: "release-notes",
            skillDescription: "将输入整理为新增、改进与验证说明。",
            scope: "chat", enabled: false,
            instructions: "使用新增、改进、验证三个简短栏目。只引用用户提供的内容。",
            source: "内置 · instructions/release-notes"),
    ]
}

// MARK: - Capability selection / snapshot

/// 会话当前的选择（原型 session.capabilitySelection）。
struct CapabilitySelection: Equatable {
    var skillID: String = ""
    /// "server/toolID"；仅 Workspace 模式可选，且工具所在服务器须已连接。
    var toolKey: String = ""
}

/// 任务提交时冻结的能力快照（原型 captureSelection）：随后停用技能或
/// 断开连接不会改写历史任务的来源说明。
struct CapabilitySnapshot: Equatable {
    struct ToolRef: Equatable {
        let id: String
        let name: String
        let serverName: String
    }

    let modeIsWorkspace: Bool
    let skill: AssistantSkill?
    let tools: [ToolRef]

    /// 原型 taskProvenance（Swift 为真实注入，非「指令演示」口径）。
    var provenance: String {
        var parts: [String] = []
        if let skill { parts.append("Skill：\(skill.name)（指令已注入）") }
        for tool in tools { parts.append("MCP：\(tool.serverName)/\(tool.id)（模拟）") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - MCP servers (real config)

/// 管理页里的服务器行：stdio 来自真实 `mcp.json`；HTTP 展示项来自
/// `mcp-http.json`（Brain 的解码器要求每条都有 command，HTTP 条目不能
/// 混入——否则一条坏记录会让整张配置解码失败、全部服务器失联）。
struct MCPServerEntry: Identifiable, Equatable {
    enum Transport: String { case stdio, http }
    enum ConnState: String {
        case disconnected, connecting, connected, failed

        var label: String {
            switch self {
            case .disconnected: "未连接"
            case .connecting: "连接中"
            case .connected: "已连接"
            case .failed: "连接失败"
            }
        }
    }

    struct ToolEntry: Identifiable, Equatable {
        let id: String
        let name: String
        let skillDescription: String
        let schema: String
    }

    let id: String
    var name: String
    var transport: Transport
    var command: String
    var args: [String]
    var endpoint: String
    var state: ConnState = .disconnected
    var testing = false
    var result: String = ""
    var tools: [ToolEntry] = []

    /// 详情页「地址 / 命令」行的展示文本。
    var endpointDisplay: String {
        transport == .stdio
            ? ([command] + args).joined(separator: " ")
            : endpoint
    }
}

/// MCP 服务器管理中心：真实读写配置、真实连接（stdio spawn + initialize
/// + tools/list）、真实断开。连接中的进程由本中心持有。
@MainActor
final class MCPCapabilityCenter: ObservableObject {
    static let shared = MCPCapabilityCenter()

    @Published private(set) var servers: [MCPServerEntry] = []

    /// 本页保持的 stdio 连接（serverKey → client）。持有引用才能让子进程
    /// 活着；断开即置 nil（BrainMCPClient.deinit terminate 子进程）。
    private var connections: [String: BrainMCPClient] = [:]

    /// Smoke 可重定向（默认为真实用户文件）。
    nonisolated(unsafe) static var httpConfigFileOverride: URL?

    nonisolated static var httpConfigFile: URL {
        httpConfigFileOverride
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".moppet/brain/mcp-http.json")
    }

    private init() { reload() }

    /// 重新读取两份配置。连接态保留（配置文件可能被外部编辑）。
    func reload() {
        let liveStates = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, ($0.state, $0.testing, $0.result, $0.tools)) })
        var entries: [MCPServerEntry] = []
        for (name, config) in BrainMCPClient.loadConfig() {
            var entry = MCPServerEntry(
                id: name, name: name, transport: .stdio,
                command: config.command, args: config.args, endpoint: "")
            if let (state, testing, result, tools) = liveStates[name] {
                entry.state = state; entry.testing = testing; entry.result = result; entry.tools = tools
            } else {
                entry.result = "配置已加载。连接后才可为 Workspace 新任务选择工具。"
            }
            entries.append(entry)
        }
        if let data = try? Data(contentsOf: Self.httpConfigFile),
           let http = try? JSONDecoder().decode([String: HTTPEndpoint].self, from: data) {
            for (name, endpoint) in http {
                var entry = MCPServerEntry(
                    id: name, name: name, transport: .http,
                    command: "", args: [], endpoint: endpoint.url)
                if let (state, testing, result, tools) = liveStates[name] {
                    entry.state = state; entry.testing = testing; entry.result = result; entry.tools = tools
                }
                entries.append(entry)
            }
        }
        servers = entries.sorted { $0.id < $1.id }
    }

    struct HTTPEndpoint: Codable {
        var url: String
        enum CodingKeys: String, CodingKey {
            case url
            case endpoint
        }
        init(url: String) { self.url = url }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decodeIfPresent(String.self, forKey: .url)
                ?? c.decode(String.self, forKey: .endpoint)
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(url, forKey: .url)
        }
    }

    private func writeStdioConfig() {
        var config: [String: BrainMCPClient.ServerConfig] = [:]
        for entry in servers where entry.transport == .stdio {
            config[entry.id] = BrainMCPClient.ServerConfig(command: entry.command, args: entry.args)
        }
        if let data = try? JSONEncoder().encode(config) {
            let dir = BrainMCPClient.configFile.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: BrainMCPClient.configFile, options: .atomic)
        }
    }

    private func writeHTTPConfig() {
        var config: [String: HTTPEndpoint] = [:]
        for entry in servers where entry.transport == .http {
            config[entry.id] = HTTPEndpoint(url: entry.endpoint)
        }
        if let data = try? JSONEncoder().encode(config) {
            let dir = Self.httpConfigFile.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: Self.httpConfigFile, options: .atomic)
        }
    }

    /// 新增 / 编辑保存。写入真实配置文件；保存不等于连接（原型口径）。
    func save(id: String?, name: String, transport: MCPServerEntry.Transport,
              command: String, args: [String], endpoint: String) -> String {
        let key = (id ?? name).trimmingCharacters(in: .whitespaces)
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        // 编辑时改名 → 删旧键写新键。
        if let id, id != key {
            if let old = servers.first(where: { $0.id == id }) {
                if old.transport == .stdio, let client = connections.removeValue(forKey: old.id) {
                    client.terminate()
                }
                servers.removeAll { $0.id == id }
            }
        }
        if let index = servers.firstIndex(where: { $0.id == key }) {
            if servers[index].transport == .stdio, let client = connections.removeValue(forKey: key) {
                client.terminate()
            }
            servers[index].name = trimmedName
            servers[index].transport = transport
            servers[index].command = command
            servers[index].args = args
            servers[index].endpoint = endpoint
            servers[index].state = .disconnected
            servers[index].testing = false
            servers[index].tools = []
            servers[index].result = "配置已保存，尚未连接。"
        } else {
            servers.append(MCPServerEntry(
                id: key, name: trimmedName, transport: transport,
                command: command, args: args, endpoint: endpoint,
                state: .disconnected, result: "配置已保存，尚未连接。"))
        }
        transport == .stdio ? writeStdioConfig() : writeHTTPConfig()
        return key
    }

    /// 移除服务器（真实删除配置项；断开其连接）。
    func remove(id: String) {
        if let entry = servers.first(where: { $0.id == id }),
           entry.transport == .stdio, let client = connections.removeValue(forKey: id) {
            client.terminate()
        }
        servers.removeAll { $0.id == id }
        writeStdioConfig()
        writeHTTPConfig()
    }

    var connectedCount: Int { servers.filter { $0.state == .connected }.count }

    /// 已连接服务器的扁平工具表（Workspace 选择器数据源）。
    var connectedToolEntries: [(server: MCPServerEntry, tool: MCPServerEntry.ToolEntry)] {
        servers.filter { $0.state == .connected }
            .flatMap { server in server.tools.map { (server, $0) } }
    }

    /// 真实连接（stdio）：spawn + initialize + tools/list。HTTP 仅保存展示。
    func connect(_ id: String) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        guard servers[index].state != .connecting, !servers[index].testing else { return }
        if servers[index].transport == .http {
            servers[index].result = "HTTP 传输暂未支持自动连接；配置已保存，可用 stdio 命令获得真实连接。"
            return
        }
        servers[index].state = .connecting
        servers[index].result = "正在连接…"
        let config = BrainMCPClient.ServerConfig(command: servers[index].command, args: servers[index].args)
        let key = servers[index].id
        Task { [weak self] in
            guard let self else { return }
            do {
                let client = try BrainMCPClient(serverName: key, config: config)
                try await client.initialize()
                let tools = try await client.listTools()
                self.connections[key] = client
                self.applyResult(key) {
                    $0.state = .connected
                    $0.tools = tools.map {
                        .init(id: $0.name, name: $0.name,
                              skillDescription: $0.description,
                              schema: Self.schemaSummary($0.schema))
                    }
                    $0.result = "已连接，发现 \(tools.count) 个工具。进程由管理页保持，断开即结束。"
                }
            } catch {
                self.applyResult(key) {
                    $0.state = .failed
                    $0.result = "连接失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 断开（terminate 子进程；历史任务使用提交时的能力快照）。
    func disconnect(_ id: String) {
        if let client = connections.removeValue(forKey: id) { client.terminate() }
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].state = .disconnected
        servers[index].tools = []
        servers[index].result = "已断开。"
    }

    /// 真实测试：完整握手后即断开，连接状态保持不变。
    func test(_ id: String) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        guard !servers[index].testing, servers[index].state != .connecting else { return }
        if servers[index].transport == .http {
            servers[index].result = "HTTP 展示项：配置已校验格式，不发送请求。"
            return
        }
        servers[index].testing = true
        servers[index].result = "正在测试固定配置…"
        let config = BrainMCPClient.ServerConfig(command: servers[index].command, args: servers[index].args)
        let key = servers[index].id
        Task { [weak self] in
            guard let self else { return }
            defer { self.applyResult(key) { $0.testing = false } }
            do {
                let client = try BrainMCPClient(serverName: key, config: config)
                defer { client.terminate() }
                try await client.initialize()
                let tools = try await client.listTools()
                self.applyResult(key) {
                    $0.result = "配置测试通过：发现 \(tools.count) 个工具；连接状态保持不变。"
                }
            } catch {
                self.applyResult(key) {
                    $0.result = "测试失败：\(error.localizedDescription)。可编辑配置后重试。"
                }
            }
        }
    }

    private func applyResult(_ id: String, _ mutate: (inout MCPServerEntry) -> Void) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        mutate(&servers[index])
    }

    /// 探针：把某服务器标记为已连接并列出工具（不经真实进程）。
    func seedConnectedState(_ id: String) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].state = .connected
        servers[index].tools = [MCPServerEntry.ToolEntry(
            id: "inspect_project", name: "检查演示项目",
            skillDescription: "返回固定的项目摘要；不读取文件、不运行命令。",
            schema: "{ project: string }")]
        servers[index].result = "已连接（演示状态），发现 1 个工具。"
    }

    /// BrainMCPClient.TooIInfo.schema 是 [String: Any]；管理页只显示形状摘要。
    private static func schemaSummary(_ schema: [String: Any]) -> String {
        guard let props = schema["properties"] as? [String: Any], !props.isEmpty else { return "{}" }
        return "{ " + props.keys.sorted().map { "\($0)" }.joined(separator: ", ") + " }"
    }
}
