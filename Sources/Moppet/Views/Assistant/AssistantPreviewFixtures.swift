import Foundation

/// Read-only transcript state for rendering the real AssistantView in probes.
struct AssistantPreviewSnapshot {
    let items: [BrainResponseItem]
    let isWorking: Bool
    let streamingText: String
    let lastError: String?

    init(items: [BrainResponseItem], isWorking: Bool = false,
         streamingText: String = "", lastError: String? = nil) {
        self.items = items
        self.isWorking = isWorking
        self.streamingText = streamingText
        self.lastError = lastError
    }

    static let conversation = AssistantPreviewSnapshot(items: [
        .message(role: "user", content: "请帮我检查这个改动，并说明验证结果。"),
        .reasoning(summary: "先检查变更，再运行相关验证。"),
        .functionCall(callID: "preview-success", name: "read_file",
                      arguments: "{\"path\":\"Sources/Example.swift\"}"),
        .functionCallOutput(callID: "preview-success",
                            output: "读取成功：发现一个需要补充测试的分支。"),
        .functionCall(callID: "preview-failure", name: "exec_command",
                      arguments: "{\"command\":\"swift test --filter Preview\"}"),
        .functionCallOutput(callID: "preview-failure",
                            output: "error: 测试命令返回非零状态。"),
        .functionCall(callID: "preview-incomplete", name: "request_user_input",
                      arguments: "{\"question\":\"是否继续执行有副作用的操作？\"}"),
        .message(role: "assistant", content: "检查已完成。读取成功，验证命令失败；有副作用的步骤仍等待确认。")
    ])

    static let thinking = AssistantPreviewSnapshot(
        items: [.message(role: "user", content: "总结最近一次检查的发现。")],
        isWorking: true
    )

    static let stopped = AssistantPreviewSnapshot(
        items: [
            .message(role: "user", content: "帮我分析这个问题。"),
            .functionCall(callID: "preview-interrupted", name: "exec_command",
                          arguments: "{\"command\":\"swift test\"}"),
            .message(role: "assistant", content: "我先整理检查结果，"),
            .reasoning(summary: "正在查看可用上下文。")
        ],
        lastError: "cancelled"
    )
}

#if DEBUG
/// State and mounted actions shared by the offline assistant interaction probes.
@MainActor
final class AssistantNavigationProbe {
    var actions: [String: () -> Void] = [:]
    var openCapabilities: (() -> Void)?
    var page = ""
    var selectedSkillID = ""
    var tab = ""
    var surfaceMode = ""
    var disappearances = 0
    var managingHistory = false
    var selectedSessionIDs: Set<String> = []
    var pendingDeletionIDs: [String] = []
    var displayedSessionIDs: [String] = []
    var historyCount = 0
    var railVisible = true
    var draft = ""
    var brainID: ObjectIdentifier?
    var activeWorkspaceID = ""
    var setDraft: ((String) -> Void)?

    var setWorkDraft: ((String) -> Void)?
    var workDraft = ""
    var setChatAttachments: (([ChatAttachment]) -> Void)?
    var setWorkAttachments: (([AssistantWorkAttachment]) -> Void)?
    var chatAttachmentNames: [String] = []
    var workAttachmentNames: [String] = []
    var setChatModel: ((String) -> Void)?
    var setWorkModel: ((String) -> Void)?
    var chatModel = ""
    var workModel = ""
    var activeProjectID = ""
    var workConversationID = ""
    var workMessageTexts: [String] = []
    var workTaskProjectIDs: [String] = []
    var canSendChat = false
    var canSendWork = false

    @discardableResult
    func press(_ id: String) -> Bool {
        guard let action = actions[id] else { return false }
        action()
        return true
    }
}

/// Redirect every persistent store reached while constructing the preview to
/// one temporary root before any singleton is initialized.
@MainActor
enum AssistantPreviewFixtures {
    @discardableResult
    static func prepareIsolatedStores() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("moppet-assistant-preview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        BrainRollout.rootOverride = root.appendingPathComponent("rollouts", isDirectory: true)
        GrowthPaths.rootOverride = root.appendingPathComponent("growth", isDirectory: true)
        HarnessStore.rootOverride = root.appendingPathComponent("harness", isDirectory: true)
        GrowthSettings.enabledOverride = false
        GrowthSettings.evolveOverride = false
        AssistantWorkspaceStore.rootOverride = root.appendingPathComponent("work", isDirectory: true)
        AssistantChatPresentationStore.fileURLOverride = root.appendingPathComponent("chat-presentations.json")
        BrainMCPClient.configFileOverride = root.appendingPathComponent("mcp.json")
        SkillsStore.storeFileOverride = root.appendingPathComponent("skills.json")
        MCPCapabilityCenter.httpConfigFileOverride = root.appendingPathComponent("mcp-http.json")
        return root
    }

    /// Explicit live-mode store backed only by the preview root. Rendering
    /// never starts a turn; interaction probes inject their own gated model.
    static func makeWorkspaceStore(
        in root: URL,
        runtimeFactory: @escaping @MainActor () -> WorkCodingRuntime = {
            WorkCodingRuntime(model: ScriptedModel(scripted: [
                [.textDelta("Offline Work fixture response"),
                 .completed(finalMessage: "Offline Work fixture response", usage: nil)]
            ]))
        }
    ) -> AssistantWorkspaceStore {
        AssistantWorkspaceStore(mode: .live,
            rootOverride: root.appendingPathComponent("work", isDirectory: true),
            runtimeFactory: runtimeFactory,
            settingsResolver: { offlineSettings(for: $0) })
    }

    /// Preserve the selected model without consulting profile files or Keychain.
    static func offlineSettings(for configuration: AssistantWorkConfiguration) -> AISettings {
        var settings = AISettings()
        settings.vendor = configuration.provider
        settings.baseURL = configuration.baseURL
        settings.model = configuration.model
        settings.activeProfileID = nil
        settings.apiKey = ""
        return settings
    }

    /// A real, disposable directory grant, created only by explicit probes.
    /// Both rendering and mounted interaction use the same project contents.
    static func prepareProjectDirectory(named name: String, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "struct Fixture { let message = \"Offline Work fixture\" }\n"
            .write(to: directory.appendingPathComponent("Fixture.swift"),
                   atomically: true, encoding: .utf8)
        return directory
    }
}
#endif
