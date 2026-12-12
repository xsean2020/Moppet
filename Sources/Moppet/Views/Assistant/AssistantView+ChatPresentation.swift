import Foundation

extension AssistantView {
    var chatPresentationForStorage: AssistantChatPresentation {
        var value = chatPresentation
        value.draft = draft
        value.attachmentDataURLs = attachments.map(\.dataURL)
        value.skillID = chatSelection.skillID
        value.disabledSkillIDs = chatDisabledSkillIDs.sorted()
        value.disabledMCPServerIDs = chatDisabledMCPServerIDs.sorted()
        return value
    }

    func persistChatPresentation(sessionID: String? = nil) {
        guard preview == nil else { return }
        let key = sessionID ?? (presentationSessionID.isEmpty ? brain.sessionID : presentationSessionID)
        AssistantChatPresentationStore.save(chatPresentationForStorage, sessionID: key)
    }

    func restoreChatConfiguration(for sessionID: String, applyToAgent: Bool) {
        guard preview == nil else { return }
        presentationSessionID = sessionID
        let saved = AssistantChatPresentationStore.load(sessionID: sessionID)
        chatPresentation = saved
        draft = saved.draft
        attachments = saved.attachmentDataURLs.compactMap(attachment(from:))
        chatSelection = CapabilitySelection(skillID: saved.skillID)
        // 旧数据只有单选 skillID：迁移为「只启用该 Skill」；新数据用关闭集合，
        // 空集合表示全部启用，新安装的 Skill 也会自动可用。
        if let disabled = saved.disabledSkillIDs {
            chatDisabledSkillIDs = Set(disabled)
        } else if !saved.skillID.isEmpty {
            let eligible = skills.skills
                .filter { $0.enabled && $0.allowed(inWorkspace: false) }
                .map(\.id)
            chatDisabledSkillIDs = Set(eligible.filter { $0 != saved.skillID })
        } else {
            chatDisabledSkillIDs = []
        }
        chatDisabledMCPServerIDs = Set(saved.disabledMCPServerIDs ?? [])
        applyChatMCPPolicy()
        applyChatSettings(saved: saved, applyToAgent: applyToAgent)
    }

    /// Refresh provider credentials/configuration without replacing draft or attachments.
    func refreshChatSettingsFromSharedCatalog(applyToAgent: Bool) {
        guard preview == nil else { return }
        let saved = chatPresentation
        applyChatSettings(saved: saved, applyToAgent: applyToAgent)
    }

    private func applyChatSettings(saved: AssistantChatPresentation, applyToAgent: Bool) {
        var settings = AISettings.load()
        if let profileID = saved.profileID,
           let profile = AIProviderRegistry.profile(id: profileID) {
            settings.selectProfile(id: profileID)
            settings.baseURL = saved.baseURL.isEmpty ? profile.baseURL : saved.baseURL
            if !saved.model.isEmpty { settings.model = saved.model }
            settings.apiKey = APIKeyStore.read(slot: AIProviderProfileKey(profileID)) ?? ""
        } else if let raw = saved.vendorRawValue,
                  let vendor = AIVendor(rawValue: raw) {
            settings.switchVendor(to: vendor)
            if !saved.baseURL.isEmpty { settings.baseURL = saved.baseURL }
            if !saved.model.isEmpty { settings.model = saved.model }
            settings.apiKey = APIKeyStore.read(for: vendor) ?? ""
        }
        chatSettings = settings
        if applyToAgent, !brain.isRunning, !store.scheduler.hasActive {
            brain.refreshModel(settings: settings)
        }
    }

    func attachment(from dataURL: String) -> ChatAttachment? {
        guard let comma = dataURL.firstIndex(of: ","),
              dataURL[..<comma].hasPrefix("data:"),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else {
            return nil
        }
        return ChatAttachment(data: data)
    }

    func persistChatProviderSelection() {
        chatPresentation.vendorRawValue = chatSettings.vendor.rawValue
        chatPresentation.profileID = chatSettings.activeProfileID
        chatPresentation.baseURL = chatSettings.baseURL
        chatPresentation.model = chatSettings.model
        persistChatPresentation()
    }

    func selectChatProvider(_ option: AIProviderOption) {
        guard !brain.isRunning, !store.scheduler.hasActive else { return }
        guard preview == nil || navigationProbe != nil else { return }
        var settings = chatSettings
        switch option {
        case .builtin(let vendor):
            if preview == nil {
                settings.switchVendor(to: vendor)
            } else {
                settings.vendor = vendor
                settings.baseURL = vendor.defaultBaseURL ?? ""
                settings.model = vendor.defaultModel
                settings.activeProfileID = nil
                settings.apiKey = ""
            }
        case .profile(let id):
            if preview == nil {
                settings.selectProfile(id: id)
            } else {
                settings.vendor = .custom
                settings.activeProfileID = id
                settings.apiKey = ""
            }
        }
        chatSettings = settings
        if preview == nil {
            brain.refreshModel(settings: settings)
            persistChatProviderSelection()
        }
        captureNavigation()
    }

    func selectChatModel(_ model: String) {
        guard !brain.isRunning, !store.scheduler.hasActive else { return }
        guard preview == nil || navigationProbe != nil else { return }
        chatSettings.model = model
        if preview == nil {
            brain.refreshModel(settings: chatSettings)
            persistChatProviderSelection()
        }
        captureNavigation()
    }
}
