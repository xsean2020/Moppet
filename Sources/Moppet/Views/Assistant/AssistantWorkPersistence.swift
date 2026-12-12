import Foundation

/// Persisted, credential-free model/runtime settings for Work tasks.
struct AssistantWorkConfiguration: Codable, Equatable {
    var provider: AIVendor
    var baseURL: String
    var model: String
    var profileID: String?
    /// Frozen effective model capacity; nil in legacy Work configurations.
    var contextWindowTokens: Int?
    var depth: String
    var sandboxMode: BrainSandboxMode
    var approvalPolicy: BrainApprovalPolicy
    var networkAccess: Bool

    init(provider: AIVendor = .glm,
         baseURL: String = AIVendor.glm.defaultBaseURL ?? "",
         model: String = AIVendor.glm.defaultModel,
         profileID: String? = nil,
         contextWindowTokens: Int? = nil,
         depth: String = "auto",
         sandboxMode: BrainSandboxMode = .workspaceWrite,
         approvalPolicy: BrainApprovalPolicy = .onRequest,
         networkAccess: Bool = false) {
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.profileID = profileID
        self.contextWindowTokens = contextWindowTokens
        self.depth = depth
        self.sandboxMode = sandboxMode
        self.approvalPolicy = approvalPolicy
        self.networkAccess = networkAccess
    }

    init(settings: AISettings, depth: String = "auto",
         sandboxMode: BrainSandboxMode = .workspaceWrite,
         approvalPolicy: BrainApprovalPolicy = .onRequest,
         networkAccess: Bool = false) {
        self.init(provider: settings.vendor, baseURL: settings.baseURL,
                  model: settings.model, profileID: settings.activeProfileID,
                  contextWindowTokens: settings.contextWindowTokens,
                  depth: depth, sandboxMode: sandboxMode,
                  approvalPolicy: approvalPolicy, networkAccess: networkAccess)
    }

    /// Credential-free reconstruction for callers that already resolved a key.
    func makeAISettings(apiKey: String) -> AISettings {
        var settings = AISettings()
        settings.vendor = provider
        settings.baseURL = baseURL
        settings.model = model
        settings.activeProfileID = profileID
        settings.contextWindowOverride = contextWindowTokens
        settings.apiKey = apiKey
        return settings
    }

    /// Rehydrate the selected credential only in memory. The Work store never
    /// encodes or retains API keys in its persisted configuration.
    func makeAISettings() -> AISettings {
        var settings = makeAISettings(apiKey: "")
        if let profileID, AIProviderRegistry.profile(id: profileID) != nil {
            settings.apiKey = APIKeyStore.read(slot: AIProviderProfileKey(profileID)) ?? ""
        } else {
            settings.activeProfileID = nil
            settings.apiKey = APIKeyStore.read(for: provider) ?? ""
        }
        return settings
    }
}

/// Persistent reference to a selected image. Image bytes are loaded only when
/// a Work turn is submitted; the Work database stores a path, not a data URL.
struct AssistantWorkAttachment: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var path: String
    var mediaType: String?

    init(id: String = UUID().uuidString, name: String, path: String, mediaType: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.mediaType = mediaType
    }

    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL), data.count <= 10 * 1_048_576,
              let mime = BrainTools.imageMIME(data) else { return nil }
        self.init(name: fileURL.lastPathComponent, path: fileURL.standardizedFileURL.path,
                  mediaType: mime)
    }

    func dataURL() throws -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let data = try Data(contentsOf: url)
        guard data.count <= 10 * 1_048_576,
              let mime = BrainTools.imageMIME(data), mediaType == nil || mediaType == mime else {
            throw AssistantWorkStoreError.invalidAttachment(path)
        }
        return "data:\(mime);base64," + data.base64EncodedString()
    }
}

struct AssistantWorkToolRecord: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var argumentsJSON: String
    var command: String?
    var output: String
    var isError: Bool
    var exitCode: Int32?
    var execSessionID: String?
}

struct AssistantWorkStoreError: LocalizedError, Equatable {
    enum Kind: Equatable { case invalidProject, invalidRoot, invalidAttachment, noAuthorizedRoots,
                           missingProject, missingConversation, taskNotRetryable, runtimeUnavailable }
    var kind: Kind
    var detail: String

    private init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }

    static func invalidProject(_ path: String) -> Self {
        .init(kind: .invalidProject, detail: "Not an accessible directory: \(path)")
    }
    static func invalidRoot(_ path: String) -> Self {
        .init(kind: .invalidRoot, detail: "Not an accessible directory: \(path)")
    }
    static func invalidAttachment(_ path: String) -> Self {
        .init(kind: .invalidAttachment, detail: "Missing, unsupported, or oversized image: \(path)")
    }
    static var noAuthorizedRoots: Self {
        .init(kind: .noAuthorizedRoots, detail: "Add a valid project directory before starting Work.")
    }
    static func missingProject(_ id: String) -> Self {
        .init(kind: .missingProject, detail: "Project not found: \(id)")
    }
    static func missingConversation(_ id: String) -> Self {
        .init(kind: .missingConversation, detail: "Conversation not found: \(id)")
    }
    static func taskNotRetryable(_ id: String) -> Self {
        .init(kind: .taskNotRetryable, detail: "Task cannot be retried with its current authorization: \(id)")
    }
    static var runtimeUnavailable: Self {
        .init(kind: .runtimeUnavailable, detail: "The Work runtime is unavailable.")
    }

    var errorDescription: String? { detail }
}

extension CapabilitySelection: Codable {
    private enum WorkCodingKeys: String, CodingKey { case skillID, toolKey }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WorkCodingKeys.self)
        skillID = try container.decodeIfPresent(String.self, forKey: .skillID) ?? ""
        toolKey = try container.decodeIfPresent(String.self, forKey: .toolKey) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WorkCodingKeys.self)
        try container.encode(skillID, forKey: .skillID)
        try container.encode(toolKey, forKey: .toolKey)
    }
}

extension CapabilitySnapshot: Codable {
    private enum WorkCodingKeys: String, CodingKey {
        case modeIsWorkspace, skills, skill, tools, allowedMCPServerIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WorkCodingKeys.self)
        modeIsWorkspace = try container.decode(Bool.self, forKey: .modeIsWorkspace)
        if let decodedSkills = try container.decodeIfPresent([AssistantSkill].self, forKey: .skills) {
            skills = decodedSkills
        } else {
            let legacySkill = try container.decodeIfPresent(AssistantSkill.self, forKey: .skill)
            skills = legacySkill.map { [$0] } ?? []
        }
        tools = try container.decode([ToolRef].self, forKey: .tools)
        allowedMCPServerIDs = try container.decodeIfPresent(Set<String>.self, forKey: .allowedMCPServerIDs)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WorkCodingKeys.self)
        try container.encode(modeIsWorkspace, forKey: .modeIsWorkspace)
        try container.encode(skills, forKey: .skills)
        // Keep the first skill readable by older app versions.
        try container.encodeIfPresent(skill, forKey: .skill)
        try container.encode(tools, forKey: .tools)
        try container.encodeIfPresent(allowedMCPServerIDs, forKey: .allowedMCPServerIDs)
    }
}

extension CapabilitySnapshot.ToolRef: Codable {
    private enum WorkCodingKeys: String, CodingKey { case id, name, serverName }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WorkCodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        serverName = try container.decode(String.self, forKey: .serverName)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WorkCodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(serverName, forKey: .serverName)
    }
}
