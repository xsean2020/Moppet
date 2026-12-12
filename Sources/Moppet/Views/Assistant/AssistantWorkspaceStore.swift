import Foundation
import SwiftUI

/// Independent persistent store for Chat's companion Work lane. Live Work
/// starts empty, accepts only real user-selected directories, and executes
/// tasks through WorkCodingRuntime; demo behavior is available only by opt-in.
@MainActor
final class AssistantWorkspaceStore: ObservableObject {
    enum Mode: Equatable { case live, demo }

    nonisolated(unsafe) static var rootOverride: URL?
    static let shared = AssistantWorkspaceStore(mode: .live)

    private let mode: Mode
    private let runtimeFactory: @MainActor () -> WorkCodingRuntime
    private let settingsResolver: @MainActor (AssistantWorkConfiguration) -> AISettings
    private let isolatedSkillsStore: SkillsStore?
    private var skillsStore: SkillsStore { isolatedSkillsStore ?? .shared }
    private let persistenceURL: URL
    private var runtimes: [String: WorkCodingRuntime] = [:]
    private var projectQueues: [String: [String]] = [:]
    private var drainingProjects: [String: Int] = [:]
    private var scopedURLsByPath: [String: URL] = [:]
    private var persistTask: Task<Void, Never>?
    /// Encoding and atomic writes run serially off the main actor. Streaming
    /// updates supersede one another instead of freezing the UI to rewrite all
    /// history (which can be tens of megabytes).
    private var persistWriteTask: Task<Void, Never>?
    private var persistRevision = 0
    /// P0-4：持久化文件损坏后置真——此后 persist()/schedulePersist() /
    /// flushPersistence() 一律禁写，直到用户手动恢复或删除损坏文件。
    /// 没有这道门，空库启动后的第一次写盘就会用空库覆盖损坏文件。
    /// UI 层可据此向用户提示“工作区文件损坏，已保留副本，请手动恢复”。
    @Published private(set) var persistenceLoadFailed = false
    /// Keeps scope leases alive until all earlier project cleanups have finished.
    private var runtimeDrainTask: Task<Void, Never>?
    private var runtimeDrainSerial = 0
    private var projectRuntimeDrainTasks: [String: Task<Void, Never>] = [:]
    private var projectRuntimeDrainSerials: [String: Int] = [:]
    private var drainingScopedURLs: [URL] = []
    private var pendingScopeReleases = Set<String>()
    private var workGeneration = 0
    private var isClosed = false

    // MARK: - Model

    struct Workspace: Identifiable, Codable {
        let id: String
        var name: String
        var projects: [Project]
        var activeProjectID: String
    }

    struct SkillPolicy: Codable, Equatable {
        enum Mode: String, Codable {
            case inherit, allowlist, blocklist
        }
        var mode: Mode = .inherit
        var ids: Set<String> = []

        func permits(_ id: String) -> Bool {
            switch mode {
            case .inherit: return true
            case .allowlist: return ids.contains(id)
            case .blocklist: return !ids.contains(id)
            }
        }

        static func mcpID(_ serverID: String) -> String { "mcp:\(serverID)" }

        func allowedMCPServerIDs(from configured: Set<String>) -> Set<String> {
            Set(configured.filter { permits(Self.mcpID($0)) })
        }
    }

    struct Project: Identifiable, Codable {
        let id: String
        var name: String
        var authorizedRoots: [String]
        var grants: Set<String>
        var conversations: [Conversation]
        var activeSessionID: String
        var demoGrant: Bool
        var rootBookmarks: [String: Data] = [:]
        var modelConfiguration: AssistantWorkConfiguration? = nil
        var skillPolicy: SkillPolicy = .init()

        init(id: String, name: String, authorizedRoots: [String], grants: Set<String>,
             conversations: [Conversation], activeSessionID: String, demoGrant: Bool,
             rootBookmarks: [String: Data] = [:],
             modelConfiguration: AssistantWorkConfiguration? = nil,
             skillPolicy: SkillPolicy = .init()) {
            self.id = id
            self.name = name
            self.authorizedRoots = authorizedRoots
            self.grants = grants
            self.conversations = conversations
            self.activeSessionID = activeSessionID
            self.demoGrant = demoGrant
            self.rootBookmarks = rootBookmarks
            self.modelConfiguration = modelConfiguration
            self.skillPolicy = skillPolicy
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, authorizedRoots, grants, conversations, activeSessionID, demoGrant
            case rootBookmarks, modelConfiguration, skillPolicy
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            authorizedRoots = try c.decode([String].self, forKey: .authorizedRoots)
            grants = try c.decode(Set<String>.self, forKey: .grants)
            conversations = try c.decode([Conversation].self, forKey: .conversations)
            activeSessionID = try c.decode(String.self, forKey: .activeSessionID)
            demoGrant = try c.decode(Bool.self, forKey: .demoGrant)
            rootBookmarks = try c.decodeIfPresent([String: Data].self, forKey: .rootBookmarks) ?? [:]
            modelConfiguration = try c.decodeIfPresent(AssistantWorkConfiguration.self,
                                                        forKey: .modelConfiguration)
            skillPolicy = try c.decodeIfPresent(SkillPolicy.self, forKey: .skillPolicy) ?? .init()
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(authorizedRoots, forKey: .authorizedRoots)
            try c.encode(grants, forKey: .grants)
            try c.encode(conversations, forKey: .conversations)
            try c.encode(activeSessionID, forKey: .activeSessionID)
            try c.encode(demoGrant, forKey: .demoGrant)
            try c.encode(rootBookmarks, forKey: .rootBookmarks)
            try c.encodeIfPresent(modelConfiguration, forKey: .modelConfiguration)
            try c.encode(skillPolicy, forKey: .skillPolicy)
        }
    }

    struct Conversation: Identifiable, Codable {
        let id: String
        var title: String
        var draft: String = ""
        /// new = 新任务（可并行）；followup = 补充所选任务。
        var sendKind: String = "new"
        var messages: [Message] = []
        var selectedTaskID: String = ""
        var planExpanded = false
        var inspectorOpen = true
        var capabilitySelection = CapabilitySelection()
        var attachments: [AssistantWorkAttachment] = []
        /// Nil preserves the original behavior: use the first authorized project root.
        var workingDirectory: String? = nil

        init(id: String, title: String, draft: String = "", sendKind: String = "new",
             messages: [Message] = [], selectedTaskID: String = "", planExpanded: Bool = false,
             inspectorOpen: Bool = true, capabilitySelection: CapabilitySelection = CapabilitySelection(),
             attachments: [AssistantWorkAttachment] = [], workingDirectory: String? = nil) {
            self.id = id
            self.title = title
            self.draft = draft
            self.sendKind = sendKind
            self.messages = messages
            self.selectedTaskID = selectedTaskID
            self.planExpanded = planExpanded
            self.inspectorOpen = inspectorOpen
            self.capabilitySelection = capabilitySelection
            self.attachments = attachments
            self.workingDirectory = workingDirectory
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, draft, sendKind, messages, selectedTaskID, planExpanded, inspectorOpen
            case capabilitySelection, attachments, workingDirectory
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? ""
            sendKind = try c.decodeIfPresent(String.self, forKey: .sendKind) ?? "new"
            messages = try c.decodeIfPresent([Message].self, forKey: .messages) ?? []
            selectedTaskID = try c.decodeIfPresent(String.self, forKey: .selectedTaskID) ?? ""
            planExpanded = try c.decodeIfPresent(Bool.self, forKey: .planExpanded) ?? false
            inspectorOpen = try c.decodeIfPresent(Bool.self, forKey: .inspectorOpen) ?? true
            capabilitySelection = try c.decodeIfPresent(CapabilitySelection.self,
                                                         forKey: .capabilitySelection) ?? CapabilitySelection()
            attachments = try c.decodeIfPresent([AssistantWorkAttachment].self, forKey: .attachments) ?? []
            workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(draft, forKey: .draft)
            try c.encode(sendKind, forKey: .sendKind)
            try c.encode(messages, forKey: .messages)
            try c.encode(selectedTaskID, forKey: .selectedTaskID)
            try c.encode(planExpanded, forKey: .planExpanded)
            try c.encode(inspectorOpen, forKey: .inspectorOpen)
            try c.encode(capabilitySelection, forKey: .capabilitySelection)
            try c.encode(attachments, forKey: .attachments)
            try c.encodeIfPresent(workingDirectory, forKey: .workingDirectory)
        }
    }

    struct Message: Identifiable, Codable {
        let id: UUID
        let role: String
        var text: String = ""
        var taskID: String? = nil
        var provenance: String = ""

        init(id: UUID = UUID(), role: String, text: String = "", taskID: String? = nil, provenance: String = "") {
            self.id = id
            self.role = role
            self.text = text
            self.taskID = taskID
            self.provenance = provenance
        }

        private enum CodingKeys: String, CodingKey { case id, role, text, taskID, provenance }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            role = try c.decode(String.self, forKey: .role)
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
            provenance = try c.decodeIfPresent(String.self, forKey: .provenance) ?? ""
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(role, forKey: .role)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(taskID, forKey: .taskID)
            try c.encode(provenance, forKey: .provenance)
        }
    }

    enum StepStatus: String, Codable {
        case pending, running, success, failed, cancelled, paused
        var label: String {
            switch self {
            case .pending: "等待执行"
            case .running: "进行中"
            case .success: "已完成"
            case .failed: "失败"
            case .cancelled: "已取消"
            case .paused: "已暂停"
            }
        }
    }

    /// 「执行任务」这一步的占位说明：任务落定后由思考或空白取代。
    static let workStepPlaceholder = "正在提交给 Work coding agent。"

    struct Step: Identifiable, Codable {
        let id: String
        let label: String
        var detail: String
        var status: StepStatus = .pending

        init(id: String, label: String, detail: String, status: StepStatus = .pending) {
            self.id = id
            self.label = label
            self.detail = detail
            self.status = status
        }

        private enum CodingKeys: String, CodingKey { case id, label, detail, status }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = try c.decode(String.self, forKey: .label)
            detail = try c.decode(String.self, forKey: .detail)
            status = try c.decodeIfPresent(StepStatus.self, forKey: .status) ?? .pending
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(label, forKey: .label)
            try c.encode(detail, forKey: .detail)
            try c.encode(status, forKey: .status)
        }
    }

    enum TaskStatus: String, Codable {
        case pending, running, paused, success, partial, cancelled, interrupted
        var label: String {
            switch self {
            case .pending: "排队中"
            case .running: "进行中"
            case .paused: "已暂停"
            case .interrupted: "已中断"
            case .success: "已完成"
            case .partial: "部分完成"
            case .cancelled: "已取消"
            }
        }
        /// 原型 badge 配色档：success / danger / warning / 中性。
        var badgeKind: String {
            switch self {
            case .success: "success"
            case .pending, .running, .paused, .partial: "warning"
            case .cancelled, .interrupted: ""
            }
        }
    }

    struct WorkDiff: Codable { let path: String; let before: String; let after: String }
    struct WorkTerminal: Codable { let command: String; let cwd: String; let output: String }

    struct WorkTask: Identifiable, Codable {
        let id: String
        var title: String
        let prompt: String
        var status: TaskStatus = .running
        var steps: [Step]
        var stepIndex = 0
        var response: String
        var diff: WorkDiff?
        var terminal: WorkTerminal?
        var followups: [String] = []
        var scopeRevoked = false
        var config: Config
        var snapshotRoots: [String]
        let capabilitySnapshot: CapabilitySnapshot?
        var attachmentRefs: [AssistantWorkAttachment] = []
        var toolRecords: [AssistantWorkToolRecord] = []
        var plan: BrainPlan = .empty
        /// 本任务的思考（思维链），按顺序。卡片把它作为「分析」放在结果上方。
        var reasoning: [String] = []
        var changeBaseline: [String: String] = [:]
        var changeBaselinePaths: Set<String> = []
        var changeBaselineComplete = false
        var changeSnapshotComplete = false
        var changeSnapshotNote: String?
        var changedFiles: [WorkDiff] = []
        var runtimeSessionID: String?
        var error: String?
        /// Local control generation; never serialized.
        var version = 0
        var engineTask: Task<Void, Never>?

        init(id: String, title: String, prompt: String, status: TaskStatus = .running,
             steps: [Step], stepIndex: Int = 0, response: String, diff: WorkDiff? = nil,
             terminal: WorkTerminal? = nil, followups: [String] = [], scopeRevoked: Bool = false,
             config: Config, snapshotRoots: [String], capabilitySnapshot: CapabilitySnapshot?,
             attachmentRefs: [AssistantWorkAttachment] = [], toolRecords: [AssistantWorkToolRecord] = [],
             plan: BrainPlan = .empty, changeBaseline: [String: String] = [:],
             changeBaselinePaths: Set<String> = [], changeBaselineComplete: Bool = false,
             changeSnapshotComplete: Bool = false,
             changeSnapshotNote: String? = nil,
             changedFiles: [WorkDiff] = [], runtimeSessionID: String? = nil, error: String? = nil,
             reasoning: [String] = [],
             version: Int = 0, engineTask: Task<Void, Never>? = nil) {
            self.id = id
            self.title = title
            self.prompt = prompt
            self.status = status
            self.steps = steps
            self.stepIndex = stepIndex
            self.response = response
            self.diff = diff
            self.terminal = terminal
            self.followups = followups
            self.scopeRevoked = scopeRevoked
            self.config = config
            self.snapshotRoots = snapshotRoots
            self.capabilitySnapshot = capabilitySnapshot
            self.attachmentRefs = attachmentRefs
            self.toolRecords = toolRecords
            self.plan = plan
            self.changeBaseline = changeBaseline
            self.changeBaselinePaths = changeBaselinePaths
            self.changeBaselineComplete = changeBaselineComplete
            self.changeSnapshotComplete = changeSnapshotComplete
            self.changeSnapshotNote = changeSnapshotNote
            self.changedFiles = changedFiles
            self.runtimeSessionID = runtimeSessionID
            self.error = error
            self.reasoning = reasoning
            self.version = version
            self.engineTask = engineTask
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, prompt, status, steps, stepIndex, response, diff, terminal, followups
            case scopeRevoked, config, snapshotRoots, capabilitySnapshot, attachmentRefs, toolRecords
            case plan, changeBaseline, changeBaselinePaths, changeBaselineComplete, changeSnapshotComplete
            case changeSnapshotNote, changedFiles, runtimeSessionID, error, reasoning
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            prompt = try c.decode(String.self, forKey: .prompt)
            status = try c.decode(TaskStatus.self, forKey: .status)
            steps = try c.decode([Step].self, forKey: .steps)
            stepIndex = try c.decodeIfPresent(Int.self, forKey: .stepIndex) ?? 0
            response = try c.decodeIfPresent(String.self, forKey: .response) ?? ""
            diff = try c.decodeIfPresent(WorkDiff.self, forKey: .diff)
            terminal = try c.decodeIfPresent(WorkTerminal.self, forKey: .terminal)
            followups = try c.decodeIfPresent([String].self, forKey: .followups) ?? []
            scopeRevoked = try c.decodeIfPresent(Bool.self, forKey: .scopeRevoked) ?? false
            config = try c.decode(Config.self, forKey: .config)
            snapshotRoots = try c.decodeIfPresent([String].self, forKey: .snapshotRoots) ?? []
            capabilitySnapshot = try c.decodeIfPresent(CapabilitySnapshot.self, forKey: .capabilitySnapshot)
            attachmentRefs = try c.decodeIfPresent([AssistantWorkAttachment].self, forKey: .attachmentRefs) ?? []
            toolRecords = try c.decodeIfPresent([AssistantWorkToolRecord].self, forKey: .toolRecords) ?? []
            plan = try c.decodeIfPresent(BrainPlan.self, forKey: .plan) ?? .empty
            changeBaseline = try c.decodeIfPresent([String: String].self, forKey: .changeBaseline) ?? [:]
            changeBaselinePaths = try c.decodeIfPresent(Set<String>.self, forKey: .changeBaselinePaths) ?? Set(changeBaseline.keys)
            changeBaselineComplete = try c.decodeIfPresent(Bool.self, forKey: .changeBaselineComplete) ?? false
            changeSnapshotComplete = try c.decodeIfPresent(Bool.self, forKey: .changeSnapshotComplete) ?? false
            changeSnapshotNote = try c.decodeIfPresent(String.self, forKey: .changeSnapshotNote)
            changedFiles = try c.decodeIfPresent([WorkDiff].self, forKey: .changedFiles) ?? []
            runtimeSessionID = try c.decodeIfPresent(String.self, forKey: .runtimeSessionID)
            error = try c.decodeIfPresent(String.self, forKey: .error)
            reasoning = try c.decodeIfPresent([String].self, forKey: .reasoning) ?? []
            version = 0
            engineTask = nil
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(prompt, forKey: .prompt)
            try c.encode(status, forKey: .status)
            try c.encode(steps, forKey: .steps)
            try c.encode(stepIndex, forKey: .stepIndex)
            try c.encode(response, forKey: .response)
            try c.encodeIfPresent(diff, forKey: .diff)
            try c.encodeIfPresent(terminal, forKey: .terminal)
            try c.encode(followups, forKey: .followups)
            try c.encode(scopeRevoked, forKey: .scopeRevoked)
            try c.encode(config, forKey: .config)
            try c.encode(snapshotRoots, forKey: .snapshotRoots)
            try c.encodeIfPresent(capabilitySnapshot, forKey: .capabilitySnapshot)
            try c.encode(attachmentRefs, forKey: .attachmentRefs)
            try c.encode(toolRecords, forKey: .toolRecords)
            try c.encode(plan, forKey: .plan)
            try c.encode(changeBaseline, forKey: .changeBaseline)
            try c.encode(changeBaselinePaths, forKey: .changeBaselinePaths)
            try c.encode(changeBaselineComplete, forKey: .changeBaselineComplete)
            try c.encode(changeSnapshotComplete, forKey: .changeSnapshotComplete)
            try c.encodeIfPresent(changeSnapshotNote, forKey: .changeSnapshotNote)
            try c.encode(changedFiles, forKey: .changedFiles)
            try c.encodeIfPresent(runtimeSessionID, forKey: .runtimeSessionID)
            try c.encodeIfPresent(error, forKey: .error)
            try c.encode(reasoning, forKey: .reasoning)
        }

        struct Config: Codable {
            let sessionID: String
            let projectID: String
            let model: String
            let depth: String
            let workspaceName: String
            let projectName: String
            let rootCount: Int
            var workConfiguration: AssistantWorkConfiguration = AssistantWorkConfiguration()
            /// Frozen at submission. Legacy tasks fall back to snapshotRoots.first.
            var workingDirectory: String? = nil

            init(sessionID: String, projectID: String, model: String, depth: String,
                 workspaceName: String, projectName: String, rootCount: Int,
                 workConfiguration: AssistantWorkConfiguration = AssistantWorkConfiguration(),
                 workingDirectory: String? = nil) {
                self.sessionID = sessionID
                self.projectID = projectID
                self.model = model
                self.depth = depth
                self.workspaceName = workspaceName
                self.projectName = projectName
                self.rootCount = rootCount
                self.workConfiguration = workConfiguration
                self.workingDirectory = workingDirectory
            }

            private enum CodingKeys: String, CodingKey {
                case sessionID, projectID, model, depth, workspaceName, projectName, rootCount
                case workConfiguration, workingDirectory
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                sessionID = try c.decode(String.self, forKey: .sessionID)
                projectID = try c.decode(String.self, forKey: .projectID)
                model = try c.decode(String.self, forKey: .model)
                depth = try c.decode(String.self, forKey: .depth)
                workspaceName = try c.decode(String.self, forKey: .workspaceName)
                projectName = try c.decode(String.self, forKey: .projectName)
                rootCount = try c.decode(Int.self, forKey: .rootCount)
                workConfiguration = try c.decodeIfPresent(AssistantWorkConfiguration.self,
                                                           forKey: .workConfiguration)
                    ?? AssistantWorkConfiguration(provider: .glm, model: model, depth: depth)
                workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
            }

            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(sessionID, forKey: .sessionID)
                try c.encode(projectID, forKey: .projectID)
                try c.encode(model, forKey: .model)
                try c.encode(depth, forKey: .depth)
                try c.encode(workspaceName, forKey: .workspaceName)
                try c.encode(projectName, forKey: .projectName)
                try c.encode(rootCount, forKey: .rootCount)
                try c.encode(workConfiguration, forKey: .workConfiguration)
                try c.encodeIfPresent(workingDirectory, forKey: .workingDirectory)
            }
        }

        /// 原型 taskMetadata。
        var metadata: String {
            let providerName = config.workConfiguration.provider.displayName
            let location = config.rootCount == 1 ? "1 个项目目录" : "\(config.rootCount) 个项目目录"
            let freshness = changeSnapshotNote.map { " · \($0)" } ?? ""
            return "\(providerName) · \(config.model) · \(config.workspaceName) › \(config.projectName) · \(location)\(freshness)"
        }
    }

    struct InboxRow: Identifiable {
        let id: String
        var title: String
        var detail: String
        var metadata: String
        var status: TaskStatus
        var ack = false
    }

    // MARK: - State

    @Published var workspaces: [Workspace] = []
    @Published var activeWorkspaceID = ""
    @Published var tasks: [WorkTask] = []
    @Published var inbox: [InboxRow] = []
    /// 任务记录抽屉与「查看全部」。
    @Published var drawerOpen = false
    @Published var drawerAll = false
    private var serial = 0

    private struct PersistedState: Codable {
        // P0-4：写盘格式版本。旧文件无此字段时解码默认 1；未来改格式
        // 时先 bump 此值，再按版本迁移，不要静默按新结构硬解。
        var schemaVersion: Int = 1
        var workspaces: [Workspace]
        var activeWorkspaceID: String
        var tasks: [WorkTask]
        var acknowledgedRows: Set<String>
        var drawerOpen: Bool
        var drawerAll: Bool

        init(workspaces: [Workspace], activeWorkspaceID: String, tasks: [WorkTask],
             acknowledgedRows: Set<String>, drawerOpen: Bool, drawerAll: Bool) {
            self.workspaces = workspaces
            self.activeWorkspaceID = activeWorkspaceID
            self.tasks = tasks
            self.acknowledgedRows = acknowledgedRows
            self.drawerOpen = drawerOpen
            self.drawerAll = drawerAll
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, workspaces, activeWorkspaceID, tasks, acknowledgedRows, drawerOpen, drawerAll
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            workspaces = try c.decode([Workspace].self, forKey: .workspaces)
            activeWorkspaceID = try c.decodeIfPresent(String.self, forKey: .activeWorkspaceID) ?? ""
            tasks = try c.decodeIfPresent([WorkTask].self, forKey: .tasks) ?? []
            acknowledgedRows = try c.decodeIfPresent(Set<String>.self, forKey: .acknowledgedRows) ?? []
            drawerOpen = try c.decodeIfPresent(Bool.self, forKey: .drawerOpen) ?? false
            drawerAll = try c.decodeIfPresent(Bool.self, forKey: .drawerAll) ?? false
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(workspaces, forKey: .workspaces)
            try c.encode(activeWorkspaceID, forKey: .activeWorkspaceID)
            try c.encode(tasks, forKey: .tasks)
            try c.encode(acknowledgedRows, forKey: .acknowledgedRows)
            try c.encode(drawerOpen, forKey: .drawerOpen)
            try c.encode(drawerAll, forKey: .drawerAll)
        }
    }

    init(mode: Mode = .live, rootOverride: URL? = nil,
         runtimeFactory: @escaping @MainActor () -> WorkCodingRuntime = { WorkCodingRuntime() },
         settingsResolver: (@MainActor (AssistantWorkConfiguration) -> AISettings)? = nil,
         skillsStore: SkillsStore? = nil) {
        self.mode = mode
        self.runtimeFactory = runtimeFactory
        self.isolatedSkillsStore = skillsStore
        self.settingsResolver = settingsResolver ?? { configuration in
            guard mode == .live else {
                var settings = AISettings()
                settings.vendor = configuration.provider
                settings.baseURL = configuration.baseURL
                settings.model = configuration.model
                settings.activeProfileID = configuration.profileID
                return settings
            }
            return configuration.makeAISettings()
        }
        let root = rootOverride ?? Self.rootOverride
        if mode == .demo, root == nil {
            let fixtureRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("moppet-work-demo-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
            persistenceURL = fixtureRoot.appendingPathComponent("assistant-work.json")
        } else if let root {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            persistenceURL = root.appendingPathComponent("assistant-work.json")
        } else {
            persistenceURL = Self.persistenceFile
        }
        if mode == .demo {
            seed()
            persist()
        } else {
            loadPersistedState()
        }
    }

    /// Creates an empty live workspace. Projects are added only after the UI
    /// chooses a real directory with its open panel.
    @discardableResult
    func createEmptyWorkspace(named name: String = "新工作区") -> Workspace {
        let workspace = Workspace(id: next("workspace"), name: name,
                                  projects: [], activeProjectID: "")
        workspaces.insert(workspace, at: 0)
        activeWorkspaceID = workspace.id
        persist()
        return workspace
    }

    /// Creates and selects a conversation in the requested project.
    @discardableResult
    func createSession(in projectID: String, titled title: String = "新对话") throws -> Conversation {
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        let conversation = newConversation(in: project, titled: title)
        persist()
        return conversation
    }

    /// Opens a directory selected by the UI. The store never presents a panel.
    @discardableResult
    func openProject(at url: URL, named name: String? = nil,
                     in workspaceID: String? = nil) throws -> Project {
        let requestedWorkspaceID: String?
        if let workspaceID {
            guard workspace(workspaceID) != nil else {
                throw AssistantWorkStoreError.missingProject(workspaceID)
            }
            requestedWorkspaceID = workspaceID
        } else if let activeWorkspace, workspaces.contains(where: { $0.id == activeWorkspace.id }) {
            requestedWorkspaceID = activeWorkspace.id
        } else {
            requestedWorkspaceID = nil
        }
        let access = try validatedRoot(url)
        let targetWorkspaceID = requestedWorkspaceID ?? createEmptyWorkspace().id
        if let existing = workspace(targetWorkspaceID)?.projects.first(where: {
            $0.authorizedRoots.contains(access.url.path)
        }) {
            selectProject(existing.id, in: targetWorkspaceID)
            if let conversation = existing.conversations.first(where: { $0.id == existing.activeSessionID }) {
                selectConversation(conversation.id)
            } else {
                _ = newConversation(in: existing, titled: "新会话")
            }
            return workspace(targetWorkspaceID)?.projects.first(where: { $0.id == existing.id }) ?? existing
        }
        let title = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines) : access.url.lastPathComponent
        let project = Project(id: next("project"), name: title,
                              authorizedRoots: [access.url.path], grants: [access.url.path],
                              conversations: [], activeSessionID: "", demoGrant: false,
                              rootBookmarks: access.bookmark.map { [access.url.path: $0] } ?? [:],
                              modelConfiguration: AssistantWorkConfiguration())
        guard let wsIndex = workspaces.firstIndex(where: { $0.id == targetWorkspaceID }) else {
            if access.isScoped { releaseScope(for: access.url.path) }
            throw AssistantWorkStoreError.missingProject(targetWorkspaceID)
        }
        workspaces[wsIndex].projects.insert(project, at: 0)
        workspaces[wsIndex].activeProjectID = project.id
        let conversation = newConversation(in: project, titled: "新会话", select: false)
        mutateProject(project.id) { $0.activeSessionID = conversation.id }
        activeWorkspaceID = targetWorkspaceID
        persist()
        return workspaces[wsIndex].projects.first(where: { $0.id == project.id }) ?? project
    }

    /// Adds an explicitly chosen directory as an additional project root.
    func addRoot(at url: URL, to projectID: String) throws {
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        let expanded = url.standardizedFileURL.resolvingSymlinksInPath()
        if project.authorizedRoots.contains(expanded.path) { return }
        let access = try validatedRoot(url)
        mutateProject(projectID) { project in
            project.authorizedRoots.append(access.url.path)
            project.grants.insert(access.url.path)
            if let bookmark = access.bookmark { project.rootBookmarks[access.url.path] = bookmark }
            if project.name == "未命名项目" { project.name = access.url.lastPathComponent }
        }
        persist()
    }

    func updateWorkConfiguration(_ configuration: AssistantWorkConfiguration, for projectID: String) throws {
        guard workspaces.flatMap(\.projects).contains(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        mutateProject(projectID) { $0.modelConfiguration = configuration }
        persist()
    }

    /// Updates one capability from current persisted project policy and saves a normalized blocklist.
    /// `knownIDs` supplies the full UI set; IDs absent from an existing blocklist are preserved.
    func setCapabilityEnabled(projectID: String, id: String, enabled: Bool,
                              knownIDs: Set<String>) throws {
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        var normalizedIDs: Set<String>
        var effectiveKnownIDs = knownIDs
        effectiveKnownIDs.insert(id)
        switch project.skillPolicy.mode {
        case .inherit:
            normalizedIDs = []
        case .allowlist:
            normalizedIDs = effectiveKnownIDs.subtracting(project.skillPolicy.ids)
        case .blocklist:
            normalizedIDs = project.skillPolicy.ids
        }
        if enabled {
            normalizedIDs.remove(id)
        } else {
            normalizedIDs.insert(id)
        }
        try updateSkillPolicy(projectID: projectID,
                              policy: .init(mode: .blocklist, ids: normalizedIDs))
    }

    /// Changes future submissions only; previously submitted capability snapshots stay frozen.
    func updateSkillPolicy(projectID: String, policy: SkillPolicy) throws {
        guard workspaces.flatMap(\.projects).contains(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        mutateProject(projectID) { $0.skillPolicy = policy }
        persist()
    }

    func setInspectorOpen(_ open: Bool, conversationID: String, projectID: String) {
        mutateConversation(conversationID, in: projectID) { $0.inspectorOpen = open }
        persist()
    }

    /// Exact ownership comes from the live runtime, never a guessed session prefix.
    func runtimeSource(for taskID: String) -> String? {
        guard tasks.contains(where: { $0.id == taskID && $0.status == .running }) else { return nil }
        return runtimes[taskID]?.requestSource
    }

    /// Derived from the centers' pending + queued requests; no second wait queue.
    var awaitingUserTaskIDs: Set<String> {
        Set(tasks.compactMap { task in
            guard task.status == .running, let source = runtimes[task.id]?.requestSource,
                  ApprovalCenter.shared.hasRequest(source: source)
                    || UserInputCenter.shared.hasRequest(source: source) else { return nil }
            return task.id
        })
    }

    /// Changes only this conversation's cwd; selecting a cwd never grants access.
    func setWorkingDirectory(_ url: URL, conversationID: String, projectID: String) throws {
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        guard project.conversations.contains(where: { $0.id == conversationID }) else {
            throw AssistantWorkStoreError.missingConversation(conversationID)
        }
        let roots = try resolveRoots(for: project)
        let cwd = try Self.resolveWorkingDirectory(url, within: roots)
        mutateConversation(conversationID, in: projectID) { $0.workingDirectory = cwd.path }
        persist()
    }

    /// Canonicalize against existing authorization without acquiring a new grant.
    private static func resolveWorkingDirectory(_ url: URL, within roots: [URL]) throws -> URL {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard canonical.isFileURL,
              FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              roots.contains(where: { root in
                  let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
                  return canonical.path == rootPath
                      || canonical.path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
              }) else {
            throw AssistantWorkStoreError.invalidRoot(canonical.path)
        }
        return canonical
    }

    /// Starts a fresh foreground lifecycle after a window close. Interrupted work
    /// remains historical and is never re-enqueued automatically.
    func reopenWork() {
        guard isClosed else { return }
        isClosed = false
        workGeneration += 1
        persist()
    }

    /// Stops live runtimes and queued tasks without deleting their history.
    func closeWork() {
        guard !isClosed else { return }
        isClosed = true
        workGeneration += 1
        persistTask?.cancel()
        persistTask = nil
        persistRevision += 1
        for index in tasks.indices where tasks[index].status == .pending || tasks[index].status == .running {
            tasks[index].version += 1
            tasks[index].status = .interrupted
            tasks[index].error = "Work 已关闭；任务已中断，不会自动恢复。"
            tasks[index].response = tasks[index].error ?? "任务已中断。"
            for step in tasks[index].steps.indices where tasks[index].steps[step].status == .pending
                || tasks[index].steps[step].status == .running {
                tasks[index].steps[step].status = .cancelled
            }
            tasks[index].engineTask?.cancel()
            tasks[index].engineTask = nil
            recordOutcome(tasks[index])
        }
        let drainEntries = tasks.compactMap { task -> RuntimeDrainEntry? in
            guard let runtime = runtimes[task.id] else { return nil }
            return RuntimeDrainEntry(task: task, runtime: runtime)
        }
        let scopedURLs = Array(scopedURLsByPath.values)
        projectQueues.removeAll()
        drainingProjects.removeAll()
        runtimes.removeAll()
        // Detach these leases so an immediate reopen acquires its own scopes.
        scopedURLsByPath.removeAll()
        retainRuntimeDrain(Dictionary(grouping: drainEntries, by: \.projectID),
                           scopedURLs: scopedURLs)
        // P0-5：closeWork 开头已置 isClosed = true，普通 persist() 会因守卫
        // 直接 return，中断状态本次不落盘。force 写盘先于 isClosed 生效。
        persist(force: true)
    }

    private struct RuntimeDrainEntry {
        let projectID: String
        let taskID: String
        let runtime: WorkCodingRuntime
        let taskVersion: Int
        let terminalStatus: TaskStatus
        let snapshotRoots: [String]

        init(task: WorkTask, runtime: WorkCodingRuntime) {
            projectID = task.config.projectID
            taskID = task.id
            self.runtime = runtime
            taskVersion = task.version
            terminalStatus = task.status
            snapshotRoots = task.snapshotRoots
        }
    }

    /// UI lifecycle methods stay synchronous. Never cancel these cleanup tasks:
    /// stop() completes callbacks before the underlying executor has drained.
    private func retainRuntimeDrain(_ entriesByProject: [String: [RuntimeDrainEntry]],
                                    scopedURLs: [URL] = [], releasePaths: [String] = []) {
        for entries in entriesByProject.values {
            for entry in entries { entry.runtime.stop() }
        }
        drainingScopedURLs.append(contentsOf: scopedURLs)
        pendingScopeReleases.formUnion(releasePaths)
        let previousLeaseDrain = runtimeDrainTask
        runtimeDrainSerial += 1
        let serial = runtimeDrainSerial
        var projectDrains: [Task<Void, Never>] = []
        for (projectID, entries) in entriesByProject {
            let previousProjectDrain = projectRuntimeDrainTasks[projectID]
            projectRuntimeDrainSerials[projectID] = serial
            let projectDrain = Task { @MainActor [self] in
                await previousProjectDrain?.value
                for entry in entries { await entry.runtime.stopAndWait() }
                for entry in entries { mergeDrainedRuntimeEvidence(entry) }
                if projectRuntimeDrainSerials[projectID] == serial {
                    projectRuntimeDrainTasks.removeValue(forKey: projectID)
                    projectRuntimeDrainSerials.removeValue(forKey: projectID)
                }
                persist()
            }
            projectRuntimeDrainTasks[projectID] = projectDrain
            projectDrains.append(projectDrain)
        }
        runtimeDrainTask = Task { @MainActor [self, projectDrains] in
            await previousLeaseDrain?.value
            for drain in projectDrains { await drain.value }
            // A later close/revocation may still need an earlier lease for its
            // final snapshot. Only the tail of the lease chain releases scopes.
            if runtimeDrainSerial == serial {
                for url in drainingScopedURLs { url.stopAccessingSecurityScopedResource() }
                drainingScopedURLs.removeAll()
                for path in pendingScopeReleases { releaseScope(for: path) }
                pendingScopeReleases.removeAll()
                runtimeDrainTask = nil
            }
            persist()
        }
    }

    /// Explicitly joins every runtime drain currently owned by the store. A
    /// lease-tail can append another drain while it is being awaited, so keep
    /// observing both collections until the store is stable.
    func awaitRuntimeDrain() async {
        while true {
            let projectDrains = Array(projectRuntimeDrainTasks.values)
            let leaseDrain = runtimeDrainTask
            guard leaseDrain != nil || !projectDrains.isEmpty else { return }

            if let leaseDrain { await leaseDrain.value }
            for projectDrain in projectDrains { await projectDrain.value }
        }
        await flushPersistence()
    }

    /// Late evidence may update only the exact terminal version that stopped it.
    /// Keep the UI's cancellation/interruption response, error and steps intact.
    private func mergeDrainedRuntimeEvidence(_ entry: RuntimeDrainEntry) {
        guard let index = tasks.firstIndex(where: { $0.id == entry.taskID }),
              tasks[index].config.projectID == entry.projectID,
              tasks[index].version == entry.taskVersion,
              tasks[index].status == entry.terminalStatus,
              entry.terminalStatus == .cancelled || entry.terminalStatus == .interrupted else { return }
        let roots = entry.snapshotRoots.map { URL(fileURLWithPath: $0) }
        if let snapshot = entry.runtime.snapshot {
            tasks[index].runtimeSessionID = snapshot.sessionID
            tasks[index].plan = snapshot.plan
            tasks[index].toolRecords = snapshot.tools.map {
                AssistantWorkToolRecord(id: $0.id, name: $0.name,
                    argumentsJSON: $0.argumentsJSON, command: $0.command, output: $0.output,
                    isError: $0.isError, exitCode: $0.exitCode, execSessionID: $0.execSessionID)
            }
            if let tool = snapshot.tools.last(where: { $0.command != nil }) {
                tasks[index].terminal = WorkTerminal(command: tool.command ?? "",
                    cwd: tasks[index].config.workingDirectory ?? entry.snapshotRoots.first ?? "",
                    output: tool.output)
            }
        }
        recordFileSnapshot(Self.captureTextFiles(under: roots), at: index, roots: roots)
        recordOutcome(tasks[index])
    }

    static func makeDemo(rootOverride: URL? = nil) -> AssistantWorkspaceStore {
        AssistantWorkspaceStore(mode: .demo, rootOverride: rootOverride)
    }

    private struct RootAccess {
        let url: URL
        let bookmark: Data?
        let isScoped: Bool
    }

    private struct TextSnapshot {
        let files: [String: String]
        let paths: Set<String>
        let complete: Bool
    }

    private func validatedRoot(_ url: URL) throws -> RootAccess {
        let expanded = url.path.hasPrefix("~")
            ? URL(fileURLWithPath: NSString(string: url.path).expandingTildeInPath)
            : url
        let canonical = expanded.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard canonical.isFileURL,
              FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AssistantWorkStoreError.invalidRoot(canonical.path)
        }
        let wasAlreadyScoped = scopedURLsByPath[canonical.path] != nil
        let scoped = !wasAlreadyScoped && canonical.startAccessingSecurityScopedResource()
        let bookmark = try? canonical.bookmarkData(options: [.withSecurityScope],
                                                   includingResourceValuesForKeys: nil, relativeTo: nil)
        if scoped { scopedURLsByPath[canonical.path] = canonical }
        return RootAccess(url: canonical, bookmark: bookmark, isScoped: scoped)
    }

    private func releaseScope(for path: String) {
        guard !workspaces.flatMap(\.projects).contains(where: { $0.authorizedRoots.contains(path) }),
              let url = scopedURLsByPath.removeValue(forKey: path) else { return }
        url.stopAccessingSecurityScopedResource()
    }

    private static var persistenceFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Moppet", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("assistant-work.json")
    }

    private func loadPersistedState() {
        // 文件不存在是全新安装：正常空启动，不置损坏标志。
        guard let data = try? Data(contentsOf: persistenceURL) else { return }
        // P0-4：解码失败不再静默空库启动——损坏文件改名保留，置损坏标志
        // 禁写（见 persist()），否则下一次写盘即用空库覆盖损坏文件。
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            Self.quarantineCorruptPersistedFile(at: persistenceURL)
            persistenceLoadFailed = true
            NSLog("Moppet work state corrupt, quarantined; persistence disabled until manual recovery.")
            return
        }
        workspaces = state.workspaces
        activeWorkspaceID = state.activeWorkspaceID
        let repair = Self.clearingAnswerFromStepDetails(state.tasks)
        tasks = repair.tasks
        drawerOpen = state.drawerOpen
        drawerAll = state.drawerAll
        let ack = state.acknowledgedRows
        let wasRecoverable = tasks.contains { $0.status == .running || $0.status == .paused || $0.status == .pending }
        for index in tasks.indices where tasks[index].status == .running || tasks[index].status == .paused || tasks[index].status == .pending {
            tasks[index].status = .interrupted
            tasks[index].engineTask?.cancel()
            tasks[index].engineTask = nil
            tasks[index].error = "应用退出时任务尚未结束。该任务已中断，未自动恢复；请检查已有文件变更后手动重试。"
            tasks[index].response = tasks[index].error ?? "任务已中断。"
            for step in tasks[index].steps.indices where tasks[index].steps[step].status == .running {
                tasks[index].steps[step].status = .failed
            }
        }
        if !workspaces.isEmpty, workspace(activeWorkspaceID) == nil {
            activeWorkspaceID = workspaces[0].id
        }
        inbox = tasks.map { task in
            InboxRow(id: "outcome-" + task.id, title: task.title,
                     detail: task.response, metadata: task.metadata,
                     status: task.status, ack: ack.contains("outcome-" + task.id))
        }.sorted { $0.id > $1.id }
        if wasRecoverable || repair.repaired { persist() }
    }

    /// 旧版本把最终答案抄进了步骤详情（执行过程贴了结论而不是过程）。只清
    /// 「与 response 完全相同」的详情：那是旧 bug 的确定指纹，不会误伤真的
    /// 写过同样文本的步骤。
    static func clearingAnswerFromStepDetails(_ tasks: [WorkTask]) -> (tasks: [WorkTask], repaired: Bool) {
        var tasks = tasks
        var repaired = false
        for index in tasks.indices {
            let answer = tasks[index].response.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { continue }
            for step in tasks[index].steps.indices
                where tasks[index].steps[step].detail.trimmingCharacters(in: .whitespacesAndNewlines) == answer {
                tasks[index].steps[step].detail = ""
                repaired = true
            }
        }
        return (tasks, repaired)
    }

    /// 把损坏的持久化文件改名保留（assistant-work.json.corrupt-<时间戳>），
    /// 供用户手动恢复；改名失败也只记日志，不丢原文件。
    /// nonisolated：只碰 FileManager 与传入的 URL，后台写盘路径也能调。
    private nonisolated static func quarantineCorruptPersistedFile(at url: URL) {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let dest = url.deletingLastPathComponent()
            .appendingPathComponent("assistant-work.json.corrupt-\(stamp)")
        do {
            try FileManager.default.moveItem(at: url, to: dest)
        } catch {
            NSLog("Moppet work state quarantine failed: %@", error.localizedDescription)
        }
    }

    /// 写盘前把上一份保留为 assistant-work.json.bak（P0-4）。
    /// nonisolated：只碰 FileManager 与传入的 URL，后台写盘的
    /// Task.detached 内也能调用（不触 MainActor 隔离）。
    private nonisolated static func backupPersistedFileIfPresent(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let bak = url.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: bak)
        try? FileManager.default.copyItem(at: url, to: bak)
    }

    /// 同步写盘。force 仅供 closeWork() 使用（P0-5）：关闭时 isClosed 已置
    /// 真，普通 persist() 会直接 return，中断状态本次不落盘。
    private func persist(force: Bool = false) {
        guard mode == .live, (!isClosed || force), !persistenceLoadFailed else { return }
        persistRevision += 1
        let state = PersistedState(workspaces: workspaces, activeWorkspaceID: activeWorkspaceID,
                                   tasks: tasks, acknowledgedRows: Set(inbox.filter(\.ack).map(\.id)),
                                   drawerOpen: drawerOpen, drawerAll: drawerAll)
        // Discrete actions (create/rename/delete/close) retain synchronous
        // durability; only the high-frequency streaming path is debounced.
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: persistenceURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        Self.backupPersistedFileIfPresent(at: persistenceURL)
        try? data.write(to: persistenceURL, options: .atomic)
    }

    private func next(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased())"
    }

    /// 原型种子：个人开发(Search Kit/Notes App) + 独立沙盒(Sandbox)，
    /// 预置目录标注 demoGrant（导航与授权详情都会如实标注「模拟」）。
    private func seed() {
        let searchKit = Project(
            id: next("project"), name: "Search Kit",
            authorizedRoots: ["/Users/demo/Developer/SearchKit"],
            grants: ["/Users/demo/Developer/SearchKit"],
            conversations: [], activeSessionID: "", demoGrant: true)
        let notes = Project(
            id: next("project"), name: "Notes App",
            authorizedRoots: ["/Users/demo/Developer/NotesApp"],
            grants: ["/Users/demo/Developer/NotesApp"],
            conversations: [], activeSessionID: "", demoGrant: true)
        let sandboxProject = Project(
            id: next("project"), name: "Sandbox",
            authorizedRoots: ["/Users/demo/Sandbox"],
            grants: ["/Users/demo/Sandbox"],
            conversations: [], activeSessionID: "", demoGrant: true)
        let personal = Workspace(id: next("workspace"), name: "个人开发",
                                 projects: [searchKit, notes], activeProjectID: searchKit.id)
        let sandbox = Workspace(id: next("workspace"), name: "独立沙盒",
                                projects: [sandboxProject], activeProjectID: sandboxProject.id)
        workspaces = [personal, sandbox]
        activeWorkspaceID = personal.id
        let searchConversation = newConversation(in: searchKit, titled: "搜索体验讨论", select: false)
        mutateProject(searchKit.id) { $0.activeSessionID = searchConversation.id }
        let notesConversation = newConversation(in: notes, titled: "新项目对话", select: false)
        mutateProject(notes.id) { $0.activeSessionID = notesConversation.id }
        let sandboxConversation = newConversation(in: sandboxProject, titled: "新项目对话", select: false)
        mutateProject(sandboxProject.id) { $0.activeSessionID = sandboxConversation.id }
        selectProject(searchKit.id, in: personal.id)
    }

    // MARK: - Selection helpers

    var activeWorkspace: Workspace? { workspaces.first { $0.id == activeWorkspaceID } }

    var activeProject: Project? {
        guard let workspace = activeWorkspace else { return nil }
        return workspace.projects.first { $0.id == workspace.activeProjectID }
            ?? workspace.projects.first
    }

    var activeConversation: Conversation? {
        guard let project = activeProject else { return nil }
        return project.conversations.first { $0.id == project.activeSessionID }
            ?? project.conversations.first
    }

    func workspace(_ id: String) -> Workspace? { workspaces.first { $0.id == id } }

    func selectWorkspace(_ id: String) {
        guard let ws = workspace(id) else { return }
        activeWorkspaceID = ws.id
        if let project = ws.projects.first(where: { $0.id == ws.activeProjectID }) ?? ws.projects.first {
            selectProject(project.id, in: ws.id)
        }
        persist()
    }

    func selectProject(_ id: String, in workspaceID: String) {
        guard workspaces.contains(where: { $0.id == workspaceID }),
              let project = workspace(workspaceID)?.projects.first(where: { $0.id == id }) else { return }
        activeWorkspaceID = workspaceID
        workspaces[firstWorkspaceIndex(workspaceID)].activeProjectID = id
        if project.conversations.first(where: { $0.id == project.activeSessionID }) == nil,
           let first = project.conversations.first {
            mutateProject(project.id) { $0.activeSessionID = first.id }
        }
        persist()
    }

    func selectConversation(_ id: String) {
        guard let project = activeProject,
              project.conversations.contains(where: { $0.id == id }) else { return }
        mutateProject(project.id) { $0.activeSessionID = id }
        persist()
    }

    @discardableResult
    func newConversation(in project: Project, titled title: String, select: Bool = true) -> Conversation {
        let conversation = Conversation(id: next("session"), title: title)
        mutateProject(project.id) { $0.conversations.insert(conversation, at: 0) }
        if select { selectConversation(conversation.id) }
        persist()
        return conversation
    }

    /// 会话管理：重命名不触碰该会话下的任务与消息。
    func renameConversation(_ conversationID: String, in projectID: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateConversation(conversationID, in: projectID) { $0.title = trimmed }
        persist()
    }

    /// 会话管理：删除会话及其全部任务。运行中的运行时先停再删（异步 drain），
    /// 避免被删任务在停止后仍把证据写回已消失的行。
    func deleteConversation(_ conversationID: String, in projectID: String) {
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }),
              project.conversations.contains(where: { $0.id == conversationID }) else { return }
        var doomedIDs: Set<String> = []
        var drainEntries: [RuntimeDrainEntry] = []
        for index in tasks.indices where tasks[index].config.projectID == projectID
            && tasks[index].config.sessionID == conversationID {
            doomedIDs.insert(tasks[index].id)
            if tasks[index].status == .pending || tasks[index].status == .running
                || tasks[index].status == .paused {
                tasks[index].version += 1
                tasks[index].engineTask?.cancel()
                tasks[index].engineTask = nil
                tasks[index].status = .cancelled
                tasks[index].error = "会话已删除；任务已停止。"
                tasks[index].response = tasks[index].error ?? "任务已取消。"
                for step in tasks[index].steps.indices where tasks[index].steps[step].status == .pending
                    || tasks[index].steps[step].status == .running
                    || tasks[index].steps[step].status == .paused {
                    tasks[index].steps[step].status = .cancelled
                }
                recordOutcome(tasks[index])
            }
            if let runtime = runtimes.removeValue(forKey: tasks[index].id) {
                drainEntries.append(RuntimeDrainEntry(task: tasks[index], runtime: runtime))
            }
        }
        tasks.removeAll { doomedIDs.contains($0.id) }
        projectQueues[projectID]?.removeAll { doomedIDs.contains($0) }
        inbox.removeAll { row in
            row.id.hasPrefix("outcome-") && doomedIDs.contains(String(row.id.dropFirst("outcome-".count)))
        }
        mutateProject(projectID) { project in
            project.conversations.removeAll { $0.id == conversationID }
            if project.activeSessionID == conversationID {
                project.activeSessionID = project.conversations.first?.id ?? ""
            }
        }
        // A project always keeps one session so the composer never loses its
        // target after deleting the last one.
        if workspaces.flatMap(\.projects).first(where: { $0.id == projectID })?.conversations.isEmpty == true {
            let fresh = Conversation(id: next("session"), title: "新对话")
            mutateProject(projectID) {
                $0.conversations = [fresh]
                $0.activeSessionID = fresh.id
            }
        }
        retainRuntimeDrain(drainEntries.isEmpty ? [:] : [projectID: drainEntries])
        persist()
    }

    /// Moves a session to the top of its project list — the sidebar orders
    /// sessions by recency, so a new turn must surface the session it landed in.
    func promoteConversation(_ conversationID: String, in projectID: String) {
        mutateProject(projectID) { project in
            guard let index = project.conversations.firstIndex(where: { $0.id == conversationID }),
                  index != 0 else { return }
            let conversation = project.conversations.remove(at: index)
            project.conversations.insert(conversation, at: 0)
        }
    }

    func newProject(named name: String?, root: String, in workspaceID: String) {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespaces)
        let title = trimmed.isEmpty ? URL(fileURLWithPath: root).lastPathComponent : trimmed
        let project = Project(id: next("project"), name: title,
                              authorizedRoots: [root], grants: [root],
                              conversations: [], activeSessionID: "", demoGrant: false)
        guard workspaces.contains(where: { $0.id == workspaceID }) else { return }
        workspaces[firstWorkspaceIndex(workspaceID)].projects.insert(project, at: 0)
        let conversation = newConversation(in: project, titled: "新会话", select: false)
        mutateProject(project.id) { $0.activeSessionID = conversation.id }
        selectProject(project.id, in: workspaceID)
    }

    func newWorkspace(named name: String) {
        let project = Project(id: next("project"), name: "未命名项目",
                              authorizedRoots: [], grants: [],
                              conversations: [], activeSessionID: "", demoGrant: false)
        let ws = Workspace(id: next("workspace"), name: name, projects: [project], activeProjectID: project.id)
        workspaces.append(ws)
        let conversation = newConversation(in: project, titled: "新会话", select: false)
        mutateProject(project.id) { $0.activeSessionID = conversation.id }
        selectWorkspace(ws.id)
    }

    // MARK: - Directory grants

    /// 加入目录（管理目录弹窗确认后）。重叠校验由视图完成。
    func addRoot(_ path: String, to projectID: String) {
        mutateProject(projectID) {
            if !$0.authorizedRoots.contains(path) { $0.authorizedRoots.append(path) }
            $0.grants.insert(path)
            if $0.name == "未命名项目" { $0.name = URL(fileURLWithPath: path).lastPathComponent }
        }
    }

    /// Revoking a root blocks every task that captured it. Pending work is
    /// removed from the queue; active runtimes are stopped before access ends.
    func removeRoot(_ path: String, from projectID: String) {
        let canonicalPath = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
            .standardizedFileURL.resolvingSymlinksInPath().path
        mutateProject(projectID) {
            $0.authorizedRoots.removeAll { $0 == canonicalPath || $0 == path }
            $0.grants.remove(canonicalPath)
            $0.grants.remove(path)
            $0.rootBookmarks.removeValue(forKey: canonicalPath)
            $0.rootBookmarks.removeValue(forKey: path)
            // A revoked root cannot remain selected as a conversation cwd.
            // Fall back to the first remaining authorized root on next submit.
            for index in $0.conversations.indices {
                guard let workingDirectory = $0.conversations[index].workingDirectory else { continue }
                let cwdPath = URL(fileURLWithPath: workingDirectory)
                    .standardizedFileURL.resolvingSymlinksInPath().path
                if cwdPath == canonicalPath || cwdPath.hasPrefix(canonicalPath + "/") {
                    $0.conversations[index].workingDirectory = nil
                }
            }
        }
        let affected = tasks.indices.filter { index in
            tasks[index].config.projectID == projectID
                && tasks[index].snapshotRoots.contains(where: {
                    let root = URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path
                    return root == canonicalPath || root.hasPrefix(canonicalPath + "/")
                        || canonicalPath.hasPrefix(root + "/")
                })
        }
        var drainEntries: [RuntimeDrainEntry] = []
        for index in affected {
            let taskID = tasks[index].id
            tasks[index].scopeRevoked = true
            if tasks[index].status == .pending || tasks[index].status == .running || tasks[index].status == .paused {
                tasks[index].version += 1
                tasks[index].engineTask?.cancel()
                tasks[index].engineTask = nil
                tasks[index].status = .cancelled
                tasks[index].error = "项目目录授权已移除；任务已停止，不能沿用旧授权重试。"
                tasks[index].response = tasks[index].error ?? "任务已取消。"
                for step in tasks[index].steps.indices where tasks[index].steps[step].status == .pending
                    || tasks[index].steps[step].status == .running || tasks[index].steps[step].status == .paused {
                    tasks[index].steps[step].status = .cancelled
                }
                recordOutcome(tasks[index])
            }
            if let runtime = runtimes.removeValue(forKey: taskID) {
                drainEntries.append(RuntimeDrainEntry(task: tasks[index], runtime: runtime))
            }
        }
        projectQueues[projectID]?.removeAll { taskID in
            tasks.first(where: { $0.id == taskID })?.status != .pending
        }
        retainRuntimeDrain([projectID: drainEntries],
                           releasePaths: Array(Set([canonicalPath, path])))
        persist()
    }

    // MARK: - Task engine

    /// 原型 workspaceSteps 四步。
    static let stepTemplates: [(String, String)] = [
        ("检查项目", "读取已加入项目目录中的入口与测试结构。"),
        ("编辑代码", "准备搜索实现，并保留修改前后的代码文本。"),
        ("运行测试", "运行项目测试命令并记录完整输出。"),
        ("复核变更", "检查 diff、测试结果和授权范围。"),
    ]

    static let workspaceFile = WorkDiff(
        path: "src/search.js",
        before: "export function search(items, query) {\n  return items;\n}\n",
        after: "export function search(items, query) {\n  const needle = query.trim().toLowerCase();\n  return items.filter(item => item.name.toLowerCase().includes(needle));\n}\n")

    /// Synchronously records and queues a real Work task. Same-project tasks
    /// are drained serially; each project owns an independent drain.
    @discardableResult
    func submitWork(prompt: String, conversationID: String, projectID: String,
                    workspaceID: String, attachments: [AssistantWorkAttachment],
                    configuration: AssistantWorkConfiguration,
                    selection: CapabilitySelection? = nil) throws -> String {
        guard mode == .live, !isClosed else {
            throw AssistantWorkStoreError.runtimeUnavailable
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            throw AssistantWorkStoreError.runtimeUnavailable
        }
        guard let workspace = workspace(workspaceID),
              let project = workspace.projects.first(where: { $0.id == projectID }) else {
            throw AssistantWorkStoreError.missingProject(projectID)
        }
        guard let conversation = project.conversations.first(where: { $0.id == conversationID }) else {
            throw AssistantWorkStoreError.missingConversation(conversationID)
        }
        guard !project.authorizedRoots.isEmpty else { throw AssistantWorkStoreError.noAuthorizedRoots }
        guard configuration.sandboxMode != .dangerFullAccess else {
            throw AssistantWorkStoreError.invalidProject("Work requires a project-scoped sandbox")
        }
        let roots = try resolveRoots(for: project)
        let cwd = try Self.resolveWorkingDirectory(
            URL(fileURLWithPath: conversation.workingDirectory ?? roots[0].path), within: roots)
        var frozenConfiguration = configuration
        if frozenConfiguration.contextWindowTokens == nil {
            frozenConfiguration.contextWindowTokens = settingsResolver(configuration).contextWindowTokens
        }
        let configuredMCPServerIDs = Set(BrainMCPClient.loadConfig().keys)
            .union(MCPHTTPClient.loadConfig().keys)
        let capabilitySnapshot = CapabilitySnapshot(
            modeIsWorkspace: true, skills: skillsStore.availableSkills(in: project),
            allowedMCPServerIDs: project.skillPolicy.allowedMCPServerIDs(from: configuredMCPServerIDs))
        let titleSource = trimmed.isEmpty ? attachments.map(\.name).joined(separator: ", ") : trimmed
        let title = titleSource.count > 32 ? String(titleSource.prefix(32)) + "…" : titleSource
        var task = WorkTask(
            id: next("task"), title: title, prompt: trimmed,
            status: .pending,
            steps: Self.stepTemplates.map { Step(id: $0.0, label: $0.0, detail: $0.1) },
            response: "排队中 · \(frozenConfiguration.model)",
            config: .init(sessionID: conversationID, projectID: projectID,
                          model: frozenConfiguration.model, depth: frozenConfiguration.depth,
                          workspaceName: workspace.name, projectName: project.name,
                          rootCount: roots.count, workConfiguration: frozenConfiguration,
                          workingDirectory: cwd.path),
            snapshotRoots: roots.map(\.path), capabilitySnapshot: capabilitySnapshot,
            attachmentRefs: attachments)
        // 同一会话里的后续任务默认**接着上次的 runtime session 跑**：用户说
        // 「继续」时应当复用已经拿到的结果，而不是换模型/换配置后从头再跑。
        // 目录快照仍必须一致（安全边界）；配置差异不再阻断续跑。
        let resumeID = tasks.last(where: {
            $0.config.projectID == projectID && $0.config.sessionID == conversationID
                && $0.runtimeSessionID != nil && !$0.scopeRevoked
                && $0.snapshotRoots == roots.map(\.path)
        })?.runtimeSessionID
        task.runtimeSessionID = resumeID
        task.version = 1
        tasks.append(task)
        projectQueues[projectID, default: []].append(task.id)
        mutateProject(projectID) { $0.modelConfiguration = frozenConfiguration }
        mutateConversation(conversationID, in: projectID) {
            if let selection { $0.capabilitySelection = selection }
            $0.attachments = attachments
            let lastTaskID = tasks.last(where: {
                $0.config.projectID == projectID && $0.config.sessionID == conversationID
            })?.id
            let resumeID = lastTaskID.flatMap { previous in
                tasks.first(where: { $0.id == previous })?.runtimeSessionID
            }
            if !trimmed.isEmpty { $0.messages.append(Message(role: "user", text: trimmed)) }
            else { $0.messages.append(Message(role: "user", text: titleSource)) }
            let provenance = [capabilitySnapshot.provenance,
                              resumeID == nil ? "" : "Work runtime session resumed"]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            $0.messages.append(Message(role: "assistant", taskID: task.id,
                                       provenance: provenance))
            $0.selectedTaskID = task.id
            $0.planExpanded = false
            $0.sendKind = "new"
            if ["新对话", "新会话", "新项目对话"].contains($0.title) { $0.title = title }
        }
        // Sessions are the navigation unit: the one that just ran moves to the
        // top of the project's session list.
        promoteConversation(conversationID, in: projectID)
        recordOutcome(task)
        persist()
        let generation = workGeneration
        if drainingProjects[projectID] != generation {
            drainingProjects[projectID] = generation
            Task { [weak self] in
                await self?.drainProject(projectID, generation: generation)
            }
        }
        return task.id
    }

    private func resolveRoots(for project: Project) throws -> [URL] {
        var result: [URL] = []
        var acquiredPaths: [String] = []
        do {
            for path in project.authorizedRoots {
                var url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
                if let bookmark = project.rootBookmarks[path] {
                    var stale = false
                    if let resolved = try? URL(resolvingBookmarkData: bookmark,
                                               options: [.withSecurityScope], relativeTo: nil,
                                               bookmarkDataIsStale: &stale) {
                        url = resolved
                    }
                }
                let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { throw AssistantWorkStoreError.invalidRoot(path) }
                if !scopedURLsByPath.keys.contains(canonical.path),
                   canonical.startAccessingSecurityScopedResource() {
                    scopedURLsByPath[canonical.path] = canonical
                    acquiredPaths.append(canonical.path)
                }
                if !result.contains(where: { $0.path == canonical.path }) { result.append(canonical) }
            }
            guard !result.isEmpty else { throw AssistantWorkStoreError.noAuthorizedRoots }
            return result
        } catch {
            for path in acquiredPaths {
                scopedURLsByPath.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
            }
            throw error
        }
    }

    private func drainProject(_ projectID: String, generation: Int) async {
        defer {
            if drainingProjects[projectID] == generation {
                drainingProjects.removeValue(forKey: projectID)
            }
        }
        while !Task.isCancelled, !isClosed, workGeneration == generation,
              drainingProjects[projectID] == generation {
            // A stop callback can resume execution before its cancelled executor
            // exits. Keep the next task (and its baseline) behind final snapshots.
            while let drain = projectRuntimeDrainTasks[projectID] { await drain.value }
            guard !Task.isCancelled, !isClosed, workGeneration == generation,
                  drainingProjects[projectID] == generation,
                  var queue = projectQueues[projectID], !queue.isEmpty else { break }
            let taskID = queue.removeFirst()
            projectQueues[projectID] = queue
            guard tasks.contains(where: { $0.id == taskID && $0.status == .pending }) else { continue }
            await executeWorkTask(taskID, generation: generation)
        }
        guard !isClosed, workGeneration == generation,
              drainingProjects[projectID] == generation else { return }
        projectQueues[projectID] = nil
    }

    private func executeWorkTask(_ taskID: String, generation: Int) async {
        guard !isClosed, workGeneration == generation,
              let index = tasks.firstIndex(where: { $0.id == taskID }),
              tasks[index].status == .pending else { return }
        let taskVersion = tasks[index].version
        let projectID = tasks[index].config.projectID
        guard let project = workspaces.flatMap(\.projects).first(where: { $0.id == projectID }),
              !tasks[index].scopeRevoked,
              Set(project.authorizedRoots).isSuperset(of: Set(tasks[index].snapshotRoots)) else {
            failWorkTask(taskID, expectedVersion: taskVersion, generation: generation,
                         error: "工作目录授权已变化；请确认当前目录后手动重新提交。")
            return
        }
        let task = tasks[index]
        do {
            let resolvedRoots = try resolveRoots(for: project)
            guard Set(resolvedRoots.map(\.path)) == Set(task.snapshotRoots) else {
                throw AssistantWorkStoreError.invalidRoot("Task roots no longer match the submitted authorization snapshot")
            }
            // Preserve the frozen order too: legacy tasks used their first root as cwd.
            let roots = task.snapshotRoots.map { URL(fileURLWithPath: $0, isDirectory: true) }
            guard let cwdPath = task.config.workingDirectory ?? task.snapshotRoots.first else {
                throw AssistantWorkStoreError.noAuthorizedRoots
            }
            let cwd = try Self.resolveWorkingDirectory(URL(fileURLWithPath: cwdPath), within: roots)
            let images = try task.attachmentRefs.map { try $0.dataURL() }
            let baseline = Self.captureTextFiles(under: roots)
            guard !isClosed, workGeneration == generation,
                  let currentIndex = tasks.firstIndex(where: { $0.id == taskID }),
                  tasks[currentIndex].version == taskVersion, tasks[currentIndex].status == .pending else { return }
            tasks[currentIndex].changeBaseline = baseline.files
            tasks[currentIndex].changeBaselinePaths = baseline.paths
            tasks[currentIndex].changeBaselineComplete = baseline.complete
            tasks[currentIndex].changeSnapshotComplete = false
            tasks[currentIndex].changeSnapshotNote = baseline.complete
                ? nil : "任务前快照不完整；仅展示可确认的新增或修改，不推断删除。"
            tasks[currentIndex].status = .running
            tasks[currentIndex].error = nil
            tasks[currentIndex].steps = [Step(id: "execute", label: "执行任务", detail: Self.workStepPlaceholder)]
            tasks[currentIndex].stepIndex = 0
            tasks[currentIndex].steps[0].status = .running
            tasks[currentIndex].response = "正在执行 · \(task.config.model)"
            recordOutcome(tasks[currentIndex])
            persist()

            let runtime = runtimeFactory()
            runtimes[taskID] = runtime
            let settings = settingsResolver(task.config.workConfiguration)
            let snapshot: WorkCodingRuntime.Snapshot = try await withCheckedThrowingContinuation { continuation in
                do {
                    try runtime.start(
                        prompt: task.prompt, images: images, settings: settings, roots: roots, cwd: cwd,
                        resumeSessionID: task.runtimeSessionID,
                        sandboxMode: task.config.workConfiguration.sandboxMode,
                        approvalPolicy: task.config.workConfiguration.approvalPolicy,
                        networkAccess: task.config.workConfiguration.networkAccess,
                        allowedMCPServerIDs: task.capabilitySnapshot?.allowedMCPServerIDs,
                        turnInstructions: task.capabilitySnapshot?.turnInstructions,
                        onUpdate: { [weak self] value in
                            self?.applyRuntimeSnapshot(value, to: taskID,
                                                       expectedVersion: taskVersion,
                                                       generation: generation)
                        },
                        onComplete: { [weak self] value in
                            self?.applyRuntimeSnapshot(value, to: taskID,
                                                       expectedVersion: taskVersion,
                                                       generation: generation)
                            continuation.resume(returning: value)
                        })
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            if runtimes[taskID] === runtime { runtimes.removeValue(forKey: taskID) }
            guard !isClosed, workGeneration == generation,
                  let finalIndex = tasks.firstIndex(where: { $0.id == taskID }),
                  tasks[finalIndex].version == taskVersion, tasks[finalIndex].status == .running else { return }
            recordFileSnapshot(Self.captureTextFiles(under: roots), at: finalIndex, roots: roots)
            tasks[finalIndex].runtimeSessionID = snapshot.sessionID
            tasks[finalIndex].plan = snapshot.plan
            if !snapshot.reasoning.isEmpty { tasks[finalIndex].reasoning = snapshot.reasoning }
            tasks[finalIndex].toolRecords = snapshot.tools.map {
                AssistantWorkToolRecord(id: $0.id, name: $0.name,
                    argumentsJSON: $0.argumentsJSON, command: $0.command, output: $0.output,
                    isError: $0.isError, exitCode: $0.exitCode, execSessionID: $0.execSessionID)
            }
            if let tool = snapshot.tools.last(where: { $0.command != nil }) {
                tasks[finalIndex].terminal = WorkTerminal(command: tool.command ?? "",
                    cwd: cwd.path, output: tool.output)
            }
            let status: TaskStatus = snapshot.cancelled ? .cancelled : (snapshot.error == nil ? .success : .partial)
            for step in tasks[finalIndex].steps.indices {
                if status == .success { tasks[finalIndex].steps[step].status = .success }
                else if step == min(tasks[finalIndex].stepIndex, tasks[finalIndex].steps.count - 1) {
                    tasks[finalIndex].steps[step].status = status == .cancelled ? .cancelled : .failed
                }
            }
            tasks[finalIndex].status = status
            tasks[finalIndex].error = snapshot.error
            let answer = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            tasks[finalIndex].response = answer.isEmpty
                ? (snapshot.error ?? (snapshot.cancelled ? "任务已停止。" : "任务已完成。")) : answer
            // 占位说明只属于「还在跑」：任务落定后不要留一句「正在提交…」。
            for step in tasks[finalIndex].steps.indices
                where tasks[finalIndex].steps[step].detail == Self.workStepPlaceholder {
                tasks[finalIndex].steps[step].detail = ""
            }
            tasks[finalIndex].engineTask = nil
            recordOutcome(tasks[finalIndex])
            mutateConversation(tasks[finalIndex].config.sessionID, in: projectID) { conversation in
                if let messageIndex = conversation.messages.lastIndex(where: { $0.taskID == taskID }) {
                    conversation.messages[messageIndex].text = tasks[finalIndex].response
                }
            }
            persist()
        } catch {
            if runtimes[taskID] != nil { runtimes.removeValue(forKey: taskID) }
            failWorkTask(taskID, expectedVersion: taskVersion, generation: generation,
                         error: error.localizedDescription)
        }
    }

    private func applyRuntimeSnapshot(_ snapshot: WorkCodingRuntime.Snapshot, to taskID: String,
                                     expectedVersion: Int, generation: Int) {
        guard !isClosed, workGeneration == generation,
              let index = tasks.firstIndex(where: { $0.id == taskID }),
              tasks[index].version == expectedVersion, tasks[index].status == .running else { return }
        tasks[index].runtimeSessionID = snapshot.sessionID
        tasks[index].plan = snapshot.plan
        tasks[index].toolRecords = snapshot.tools.map {
            AssistantWorkToolRecord(id: $0.id, name: $0.name,
                argumentsJSON: $0.argumentsJSON, command: $0.command, output: $0.output,
                isError: $0.isError, exitCode: $0.exitCode, execSessionID: $0.execSessionID)
        }
        if !snapshot.text.isEmpty { tasks[index].response = snapshot.text }
        tasks[index].error = snapshot.error
        // 思考是累积的：本回合还没写出新的思考时不要清掉上一段。
        if !snapshot.reasoning.isEmpty { tasks[index].reasoning = snapshot.reasoning }
        // 步骤详情不再写模型正文：执行过程要回答「它怎么想的」，而 snapshot.text
        // 是最终答案。把答案抄进步骤，等于在过程区里再贴一遍结果（历史 bug）。
        recordOutcome(tasks[index])
        schedulePersist()
    }

    private func failWorkTask(_ taskID: String, expectedVersion: Int, generation: Int, error: String) {
        guard !isClosed, workGeneration == generation,
              let index = tasks.firstIndex(where: { $0.id == taskID }),
              tasks[index].version == expectedVersion,
              tasks[index].status == .pending || tasks[index].status == .running else { return }
        tasks[index].status = .partial
        tasks[index].error = error
        tasks[index].response = error
        if tasks[index].steps.indices.contains(tasks[index].stepIndex) {
            tasks[index].steps[tasks[index].stepIndex].status = .failed
        }
        tasks[index].engineTask = nil
        recordOutcome(tasks[index])
        persist()
    }

    /// Updates file evidence only; runtime/terminal status guards belong to the caller.
    private func recordFileSnapshot(_ after: TextSnapshot, at index: Int, roots: [URL]) {
        let diffs = Self.makeDiffs(before: TextSnapshot(
            files: tasks[index].changeBaseline,
            paths: tasks[index].changeBaselinePaths,
            complete: tasks[index].changeBaselineComplete), after: after, roots: roots)
        tasks[index].changedFiles = diffs
        tasks[index].diff = diffs.first
        tasks[index].changeSnapshotComplete = after.complete
        if !after.complete {
            tasks[index].changeSnapshotNote = "任务后快照不完整；仅展示两次快照中均可确认的新增或修改。"
        } else if !tasks[index].changeBaselineComplete {
            tasks[index].changeSnapshotNote = "任务前快照不完整；未推断可能遗漏文件的删除。"
        } else {
            tasks[index].changeSnapshotNote = nil
        }
    }

    private static func captureTextFiles(under roots: [URL]) -> TextSnapshot {
        var files: [String: String] = [:]
        var paths = Set<String>()
        var totalBytes = 0
        var visitedFiles = 0
        var visitedEntries = 0
        var complete = true
        let maxFiles = 160
        let maxEntries = 4_096
        let maxFileBytes = 96 * 1024
        let maxTotalBytes = 3 * 1_048_576

        for root in roots {
            guard complete else { break }
            let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
            guard let enumerator = FileManager.default.enumerator(
                at: canonicalRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileResourceTypeKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    complete = false
                    return false
                }) else {
                complete = false
                break
            }

            while let object = enumerator.nextObject() {
                guard let entry = object as? URL else {
                    complete = false
                    break
                }
                visitedEntries += 1
                if visitedEntries > maxEntries {
                    complete = false
                    break
                }
                let canonical = entry.standardizedFileURL.resolvingSymlinksInPath()
                let rootPath = canonicalRoot.path.hasSuffix("/")
                    ? canonicalRoot.path : canonicalRoot.path + "/"
                guard canonical.path.hasPrefix(rootPath) else {
                    complete = false
                    continue
                }
                guard let values = try? canonical.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileResourceTypeKey, .fileSizeKey]) else {
                    complete = false
                    continue
                }
                guard let isRegularFile = values.isRegularFile else {
                    complete = false
                    continue
                }
                guard isRegularFile else {
                    if values.isDirectory != true
                        && (values.fileResourceType == nil || values.fileResourceType == .unknown || values.fileResourceType == .regular) {
                        complete = false
                    }
                    continue
                }
                visitedFiles += 1
                if visitedFiles > maxFiles {
                    complete = false
                    break
                }
                guard let size = values.fileSize, size >= 0,
                      size <= maxFileBytes, size <= maxTotalBytes - totalBytes else {
                    complete = false
                    continue
                }
                totalBytes += size
                paths.insert(canonical.path)

                var data = Data()
                do {
                    let handle = try FileHandle(forReadingFrom: canonical)
                    defer { try? handle.close() }
                    let maximumRead = size
                    while data.count < maximumRead {
                        let remaining = maximumRead - data.count
                        guard let chunk = try handle.read(upToCount: min(16 * 1024, remaining)),
                              !chunk.isEmpty else { break }
                        data.append(chunk)
                    }
                } catch {
                    complete = false
                    continue
                }
                let finalAttributes: [FileAttributeKey: Any]
                do {
                    finalAttributes = try FileManager.default.attributesOfItem(atPath: canonical.path)
                } catch {
                    complete = false
                    continue
                }
                guard let finalSize = (finalAttributes[.size] as? NSNumber)?.intValue,
                      data.count == size, finalSize == size else {
                    // The file changed size after its metadata was read, or could not
                    // be read completely within the bounded snapshot size.
                    complete = false
                    continue
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    // Binary files remain known paths and count toward the byte budget.
                    continue
                }
                files[canonical.path] = text
            }
            if !complete { break }
        }
        return TextSnapshot(files: files, paths: paths, complete: complete)
    }

    private static func makeDiffs(before: TextSnapshot, after: TextSnapshot,
                                  roots: [URL]) -> [WorkDiff] {
        var pathsToCompare = Set(before.files.keys).intersection(after.files.keys)
        if before.complete {
            pathsToCompare.formUnion(Set(after.files.keys).subtracting(before.paths))
        }
        if after.complete {
            pathsToCompare.formUnion(Set(before.files.keys).subtracting(after.paths))
        }
        return pathsToCompare.sorted().compactMap { path in
            let old = before.files[path]
            let new = after.files[path]
            guard old != new else { return nil }
            let matchingRoot = roots.first(where: { root in
                let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                return path.hasPrefix(prefix)
            })
            let displayPath: String
            if roots.count == 1, let root = matchingRoot {
                let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                displayPath = String(path.dropFirst(prefix.count))
            } else {
                displayPath = path
            }
            return WorkDiff(path: displayPath, before: old ?? "", after: new ?? "")
        }
    }

    private func schedulePersist() {
        persistTask?.cancel()
        persistRevision += 1
        let revision = persistRevision
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled, let self, revision == self.persistRevision,
                  self.mode == .live, !self.isClosed, !self.persistenceLoadFailed else { return }
            let state = PersistedState(workspaces: self.workspaces,
                activeWorkspaceID: self.activeWorkspaceID, tasks: self.tasks,
                acknowledgedRows: Set(self.inbox.filter(\.ack).map(\.id)),
                drawerOpen: self.drawerOpen, drawerAll: self.drawerAll)
            let url = self.persistenceURL
            let previousWrite = self.persistWriteTask
            let write = Task { @MainActor [weak self] in
                await previousWrite?.value
                guard !Task.isCancelled, let self, revision == self.persistRevision else { return }
                do {
                    let data = try await Task.detached(priority: .utility) {
                        try JSONEncoder().encode(state)
                    }.value
                    guard revision == self.persistRevision else { return }
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                                 withIntermediateDirectories: true)
                        Self.backupPersistedFileIfPresent(at: url)
                        try data.write(to: url, options: .atomic)
                    }.value
                } catch {
                    NSLog("Work checkpoint failed: %@", error.localizedDescription)
                }
            }
            self.persistWriteTask = write
            await write.value
        }
    }

    /// Test/lifecycle hook: wait for the latest coalesced checkpoint. Normal UI
    /// code does not await this and therefore never blocks on disk I/O.
    /// P0-3：旧实现只取消去抖 Task、等一个可能尚未创建的写盘 Task——
    /// 750ms 去抖窗口内调用会直接丢弃待写状态。现在改为：先提升 revision
    /// （使在途旧写盘因 revision 失配而放弃），取消去抖，等在途写盘落定，
    /// 再立即写一次最新状态。调用方是 awaitRuntimeDrain()，写盘顺序即
    /// 新鲜度顺序：flush 写完后磁盘即最新，不存在“flush 后仍丢数据”。
    func flushPersistence() async {
        persistTask?.cancel()
        persistTask = nil
        persistRevision += 1
        await persistWriteTask?.value
        guard mode == .live, !isClosed, !persistenceLoadFailed else { return }
        let state = PersistedState(workspaces: workspaces, activeWorkspaceID: activeWorkspaceID,
                                   tasks: tasks, acknowledgedRows: Set(inbox.filter(\.ack).map(\.id)),
                                   drawerOpen: drawerOpen, drawerAll: drawerAll)
        do {
            let data = try JSONEncoder().encode(state)
            let url = persistenceURL
            try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                Self.backupPersistedFileIfPresent(at: url)
                try data.write(to: url, options: .atomic)
            }.value
        } catch {
            NSLog("Work checkpoint flush failed: %@", error.localizedDescription)
        }
    }

    /// 提交任务。演示模式保留旧模拟引擎；live 始终进入独立真实运行时。
    @discardableResult
    func startTask(prompt: String, conversation: Conversation,
                   project: Project, workspace: Workspace,
                   model: String, depth: String,
                   selection: CapabilitySelection) -> WorkTask? {
        let roots = project.authorizedRoots
        guard !roots.isEmpty else { return nil }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if mode == .live {
            var configuration = project.modelConfiguration ?? AssistantWorkConfiguration()
            configuration.model = model
            configuration.depth = depth
            let taskID = try? submitWork(prompt: trimmed, conversationID: conversation.id,
                                         projectID: project.id, workspaceID: workspace.id,
                                         attachments: conversation.attachments,
                                         configuration: configuration, selection: selection)
            return taskID.flatMap { id in tasks.first(where: { $0.id == id }) }
        }
        // Demo-only compatibility surface for the render and interaction fixtures.
        // 原型：标题取前 32 字。
        let title = trimmed.count > 32 ? String(trimmed.prefix(32)) + "…" : trimmed
        let configuredMCPServerIDs = Set(BrainMCPClient.loadConfig().keys)
            .union(MCPHTTPClient.loadConfig().keys)
        let snapshot = CapabilitySnapshot(
            modeIsWorkspace: true, skills: skillsStore.availableSkills(in: project),
            allowedMCPServerIDs: project.skillPolicy.allowedMCPServerIDs(from: configuredMCPServerIDs))
        var task = WorkTask(
            id: next("task"), title: title, prompt: trimmed,
            steps: Self.stepTemplates.map { Step(id: $0.0, label: $0.0, detail: $0.1) },
            response: "正在用 \(model) · \(depth) 核对 \(project.name) 的授权范围（模拟）…",
            config: .init(sessionID: conversation.id, projectID: project.id,
                          model: model, depth: depth,
                          workspaceName: workspace.name, projectName: project.name,
                          rootCount: roots.count),
            snapshotRoots: roots,
            capabilitySnapshot: snapshot)
        task.engineTask = schedule(task.id)
        tasks.append(task)
        mutateConversation(conversation.id, in: project.id) {
            $0.messages.append(Message(role: "user", text: trimmed))
            $0.messages.append(Message(role: "assistant", taskID: task.id,
                                       provenance: snapshot.provenance))
            $0.selectedTaskID = task.id
            $0.planExpanded = false
            $0.sendKind = "new"
            if ["新对话", "新会话", "新项目对话"].contains($0.title) { $0.title = title }
        }
        promoteConversation(conversation.id, in: project.id)
        recordOutcome(task)
        return task
    }

    /// 补充所选任务：追加 followups，不新建任务。
    func appendFollowup(_ text: String, to taskID: String,
                        conversation: Conversation, project: Project) {
        mutateTask(taskID) { $0.followups.append(text) }
        mutateConversation(conversation.id, in: project.id) {
            $0.messages.append(Message(role: "user", text: text))
        }
    }

    /// 引擎节拍（原型 workspaceSchedule：1600ms 起步 + 2400ms/步）。
    private func schedule(_ taskID: String, delay: UInt64 = 1_600_000_000) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            await self?.advance(taskID)
        }
    }

    private func advance(_ taskID: String) async {
        guard mode == .demo, !isClosed,
              let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        guard tasks[index].status == .running else { return }
        let version = tasks[index].version
        guard tasks[index].stepIndex < tasks[index].steps.count else { return }
        tasks[index].steps[tasks[index].stepIndex].status = .running
        tasks[index].response = "\(tasks[index].steps[tasks[index].stepIndex].label)：\(tasks[index].steps[tasks[index].stepIndex].detail)"
        recordOutcome(tasks[index])
        try? await Task.sleep(nanoseconds: 2_400_000_000)
        guard let i = tasks.firstIndex(where: { $0.id == taskID }),
              tasks[i].version == version, tasks[i].status == .running,
              tasks[i].stepIndex < tasks[i].steps.count else { return }
        // 原型失败位：提示语含 失败/failure 时第 3 步（运行测试）失败。
        if tasks[i].stepIndex == 2,
           tasks[i].prompt.range(of: "失败|failure", options: [.regularExpression, .caseInsensitive]) != nil {
            tasks[i].steps[tasks[i].stepIndex].status = .failed
            tasks[i].terminal = WorkTerminal(
                command: "npm test -- --runInBand",
                cwd: tasks[i].snapshotRoots.first ?? "",
                output: "FAIL src/search.test.js\nExpected 3 results, received 2\n模拟退出码：1")
            finishTask(i, status: .partial,
                       response: "运行测试未通过，已停在第 \(tasks[i].stepIndex + 1) 步。重试只执行失败步骤及后续步骤，已完成的步骤保持不变。")
            return
        }
        tasks[i].steps[tasks[i].stepIndex].status = .success
        if tasks[i].steps[tasks[i].stepIndex].id == "编辑代码" {
            tasks[i].diff = Self.workspaceFile
        }
        if tasks[i].steps[tasks[i].stepIndex].id == "运行测试" {
            tasks[i].terminal = WorkTerminal(
                command: "npm test -- --runInBand",
                cwd: tasks[i].snapshotRoots.first ?? "",
                output: "PASS src/search.test.js\n4 tests passed\n模拟退出码：0")
        }
        tasks[i].stepIndex += 1
        if tasks[i].stepIndex >= tasks[i].steps.count {
            finishTask(i, status: .success,
                       response: "项目任务已完成。可检查此任务的变更、测试输出与授权快照。所有文件与命令均为模拟结果。")
            return
        }
        tasks[i].response = "已完成“\(tasks[i].steps[tasks[i].stepIndex - 1].label)”，下一步：\(tasks[i].steps[tasks[i].stepIndex].label)。"
        recordOutcome(tasks[i])
        tasks[i].engineTask = schedule(taskID)
    }

    private func finishTask(_ index: Int, status: TaskStatus, response: String) {
        tasks[index].engineTask?.cancel()
        tasks[index].status = status
        var text = response
        if !tasks[index].followups.isEmpty && status != .cancelled {
            text += "\n已纳入 \(tasks[index].followups.count) 条补充：\(tasks[index].followups.joined(separator: "；"))"
        }
        // 原型 applyDemo：任务完成时按提交时快照附加所选 MCP 工具的模拟结果
        //（真实服务器也未发起调用——选择器只登记来源，调用为本地模拟）。
        if status == .success, let tools = tasks[index].capabilitySnapshot?.tools, !tools.isEmpty {
            text += "\n\nMCP 工具结果（固定本地模拟）\n"
                + tools.map { "\($0.serverName) / \($0.id)：模拟调用完成；未发起真实请求。" }
                    .joined(separator: "\n")
        }
        tasks[index].response = text
        recordOutcome(tasks[index])
    }

    func pauseTask(_ id: String) {
        guard mode == .demo,
              let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].status == .running else { return }
        tasks[index].version += 1
        tasks[index].engineTask?.cancel()
        tasks[index].status = .paused
        if tasks[index].stepIndex < tasks[index].steps.count {
            tasks[index].steps[tasks[index].stepIndex].status = .paused
        }
        tasks[index].response = "已暂停在第 \(tasks[index].stepIndex + 1) 步。恢复后从当前检查点继续，其他任务保持运行。"
        recordOutcome(tasks[index])
    }

    func resumeTask(_ id: String) {
        guard mode == .demo,
              let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].status == .paused else { return }
        tasks[index].version += 1
        tasks[index].status = .running
        if tasks[index].stepIndex < tasks[index].steps.count {
            tasks[index].steps[tasks[index].stepIndex].status = .pending
        }
        tasks[index].response = "已恢复，从“\(tasks[index].stepIndex < tasks[index].steps.count ? tasks[index].steps[tasks[index].stepIndex].label : "复核变更")”继续；沿用原模型与目录授权快照。"
        recordOutcome(tasks[index])
        tasks[index].engineTask = schedule(id, delay: 300_000_000)
    }

    func cancelTask(_ id: String, reason: String = "") {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].status == .pending || tasks[index].status == .running
                || tasks[index].status == .paused else { return }
        let generation = workGeneration
        let projectID = tasks[index].config.projectID
        let isLive = mode == .live
        let taskID = tasks[index].id
        tasks[index].version += 1
        tasks[index].engineTask?.cancel()
        tasks[index].engineTask = nil
        for step in tasks[index].steps.indices
        where [.pending, .running, .paused].contains(tasks[index].steps[step].status) {
            tasks[index].steps[step].status = .cancelled
        }
        tasks[index].status = .cancelled
        tasks[index].error = reason.isEmpty ? "任务已停止。" : reason
        tasks[index].response = tasks[index].error ?? "任务已停止。"
        recordOutcome(tasks[index])
        mutateConversation(tasks[index].config.sessionID, in: projectID) { conversation in
            if let messageIndex = conversation.messages.lastIndex(where: { $0.taskID == taskID }) {
                conversation.messages[messageIndex].text = tasks[index].response
            }
        }
        if var queue = projectQueues[projectID] {
            queue.removeAll { $0 == taskID }
            projectQueues[projectID] = queue.isEmpty ? nil : queue
        }
        if isLive, let runtime = runtimes.removeValue(forKey: taskID) {
            retainRuntimeDrain([projectID: [RuntimeDrainEntry(task: tasks[index], runtime: runtime)]])
        }
        persist()
        if isLive, !isClosed, workGeneration == generation,
           drainingProjects[projectID] != generation,
           !(projectQueues[projectID]?.isEmpty ?? true) {
            drainingProjects[projectID] = generation
            Task { [weak self] in
                await self?.drainProject(projectID, generation: generation)
            }
        }
    }

    /// Live retry is a full task rerun from the conversation UI. Checkpoint
    /// retry remains available only to the explicit demo fixture.
    func retryTask(_ id: String) {
        guard mode == .demo,
              let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].status == .partial,
              let failed = tasks[index].steps.firstIndex(where: { $0.status == .failed }) else { return }
        tasks[index].version += 1
        tasks[index].stepIndex = failed
        tasks[index].steps[failed].status = .pending
        tasks[index].status = .running
        tasks[index].response = "正在重试失败步骤“\(tasks[index].steps[failed].label)”，已保留之前的 diff、检查点与执行配置。"
        recordOutcome(tasks[index])
        tasks[index].engineTask = schedule(id, delay: 300_000_000)
    }

    /// 任务记录行（原型 recordOutcome：提交即在账，终态随任务刷新）。
    private func recordOutcome(_ task: WorkTask) {
        let rowID = "outcome-" + task.id
        if let index = inbox.firstIndex(where: { $0.id == rowID }) {
            inbox[index].detail = task.response
            inbox[index].metadata = task.metadata
            inbox[index].status = task.status
        } else {
            inbox.insert(.init(id: rowID, title: task.title, detail: task.response,
                               metadata: task.metadata, status: task.status), at: 0)
        }
    }

    /// 探针种子记账（正式路径 recordOutcome 为私有）。
    func recordOutcomeForProbe(_ task: WorkTask) {
        recordOutcome(task)
    }

    func acknowledge(_ rowID: String) {
        guard let index = inbox.firstIndex(where: { $0.id == rowID }) else { return }
        inbox[index].ack = true
    }

    // MARK: - Mutators

    private func firstWorkspaceIndex(_ workspaceID: String) -> Int {
        workspaces.firstIndex { $0.id == workspaceID }!
    }

    func mutateProject(_ projectID: String, _ mutate: (inout Project) -> Void) {
        guard let wsIndex = workspaces.firstIndex(where: { $0.projects.contains { $0.id == projectID } }),
              let pIndex = workspaces[wsIndex].projects.firstIndex(where: { $0.id == projectID }) else { return }
        mutate(&workspaces[wsIndex].projects[pIndex])
    }

    func mutateConversation(_ conversationID: String, in projectID: String, _ mutate: (inout Conversation) -> Void) {
        mutateProject(projectID) { project in
            guard let cIndex = project.conversations.firstIndex(where: { $0.id == conversationID }) else { return }
            mutate(&project.conversations[cIndex])
        }
    }

    /// 计划胶囊的展开/折叠。两件事必须同时做：
    /// 1) 按会话**实际**所属项目定位——只认传入的 projectID 时，一旦活动项目
    ///    与会话不同步，toggle 会静默失效（点了没反应，胶囊像卡住）。
    /// 2) 落盘——mutateConversation 不触发持久化，下次读盘会把折叠状态还原，
    ///    用户看到的是「刚折叠又自己展开了」。
    func togglePlanExpanded(_ conversationID: String) {
        for wIndex in workspaces.indices {
            for pIndex in workspaces[wIndex].projects.indices {
                guard let cIndex = workspaces[wIndex].projects[pIndex].conversations
                    .firstIndex(where: { $0.id == conversationID }) else { continue }
                workspaces[wIndex].projects[pIndex].conversations[cIndex].planExpanded.toggle()
                schedulePersist()
                return
            }
        }
    }

    private func mutateTask(_ taskID: String, _ mutate: (inout WorkTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        mutate(&tasks[index])
    }

    /// 当前会话（检查器/计划胶囊共用的任务选择）：会话内、同项目。
    func inspectedTask(for conversation: Conversation, in projectID: String) -> WorkTask? {
        sessionTasks(for: conversation, in: projectID)
            .first { $0.id == conversation.selectedTaskID }
            ?? sessionTasks(for: conversation, in: projectID).last
    }

    /// 会话内任务（原型 sessionTasks）。
    func sessionTasks(for conversation: Conversation, in projectID: String) -> [WorkTask] {
        tasks.filter { $0.config.projectID == projectID && $0.config.sessionID == conversation.id }
    }

    /// 会话是 Work 的导航单元：侧栏与标题都读这一份聚合状态。
    /// 枚举本身不带文案，标签由视图按当前语言渲染。
    enum SessionPhase {
        case draft, running, done, attention, stopped
    }

    func sessionPhase(for conversationID: String, in projectID: String) -> SessionPhase {
        let sessionTasks = tasks.filter {
            $0.config.projectID == projectID && $0.config.sessionID == conversationID
        }
        guard !sessionTasks.isEmpty else { return .draft }
        if sessionTasks.contains(where: {
            $0.status == .running || $0.status == .pending || $0.status == .paused
        }) { return .running }
        if sessionTasks.contains(where: { $0.status == .partial }) { return .attention }
        if sessionTasks.contains(where: { $0.status == .cancelled || $0.status == .interrupted }) {
            return .stopped
        }
        return .done
    }

    /// 同项目的全部任务（任务记录按项目聚合；原型 renderInbox）。
    func projectTasks(in projectID: String) -> [WorkTask] {
        tasks.filter { $0.config.projectID == projectID }
    }
}
