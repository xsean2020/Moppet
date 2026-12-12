import Foundation

/// Offline schema/resolution checks. The smoke runner can append run() failures.
/// Uses a private defaults suite and provider file, with no credentials or requests.
enum AIContextWindowSmoke {
    @MainActor
    static func run() -> [String] {
#if DEBUG
        var failures: [String] = []
        func expect(_ value: Bool, _ name: String) { if !value { failures.append(name) } }
        let suite = "moppet-context-window-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return ["Context defaults fixture"] }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-window-\(UUID().uuidString)", isDirectory: true)
        let previousDefaults = AIModelCatalog.defaultsOverride
        let previousFile = AIProviderRegistry.fileURLOverride
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { return ["Context fixture directory: \(error)"] }
        AIModelCatalog.defaultsOverride = defaults
        AIProviderRegistry.fileURLOverride = root.appendingPathComponent("providers.json")
        defer {
            AIModelCatalog.defaultsOverride = previousDefaults
            AIProviderRegistry.fileURLOverride = previousFile
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        do {
            let legacyProfile = try JSONDecoder().decode(AIProviderProfile.self, from: Data(
                #"{"id":"offline","name":"Offline","baseURL":"https://offline.invalid/v1","models":["same-model"]}"#.utf8))
            expect(legacyProfile.modelContextWindows == nil, "Legacy profile has no metadata")
            let oldSettings = Data(#"{"vendor":"custom","baseURL":"https://offline.invalid/v1","model":"same-model","apiKey":""}"#.utf8)
            var settings = try JSONDecoder().decode(AISettings.self, from: oldSettings)
            expect(settings.contextWindowOverride == nil, "Legacy settings decode optional override")
            expect(settings.contextWindowTokens == 8192 && !settings.hasExplicitContextWindow,
                   "Unknown model fallback is 8192")
            AIModelCatalog.setModels(["same-model", "other"], for: .custom)
            expect(AIModelCatalog.setContextWindowTokens(32000, for: .custom, model: "same-model"),
                   "Vendor metadata accepts positive tokens")
            expect(settings.contextWindowTokens == 32000 && settings.hasExplicitContextWindow,
                   "Vendor exact model metadata resolves")
            settings.vendor = .openai
            expect(settings.contextWindowTokens == 8192, "Same id does not leak across vendors")
            settings.model = "same-model-128k"
            expect(settings.contextWindowTokens == 8192, "Model name cannot infer capacity")
            settings.vendor = .custom
            settings.model = "same-model"
            AIModelCatalog.setModels(["other"], for: .custom)
            AIModelCatalog.setModels(["same-model", "new-from-api"], for: .custom)
            expect(settings.contextWindowTokens == 32000, "Replacing vendor ids preserves metadata")
            expect(AIModelCatalog.models(for: .custom) == ["same-model", "new-from-api"],
                   "Catalog remains an array of ids")

            var profile = legacyProfile
            profile.modelContextWindows = ["same-model": 64000, "invalid": -1]
            AIProviderRegistry.upsert(profile)
            AIProviderRegistry.upsert(legacyProfile)
            expect(AIProviderRegistry.profile(id: profile.id)?.modelContextWindows?["same-model"] == 64000,
                   "Legacy profile import preserves saved metadata")
            settings.activeProfileID = profile.id
            expect(settings.contextWindowTokens == 64000, "Profile metadata takes provider scope")
            AIModelCatalog.setModels(["same-model", "imported"], forProfile: profile.id)
            expect(AIProviderRegistry.profile(id: profile.id)?.modelContextWindows?["same-model"] == 64000,
                   "Profile id refresh preserves metadata")
            settings.model = "invalid"
            expect(settings.contextWindowTokens == 8192 && !settings.hasExplicitContextWindow,
                   "Invalid profile metadata is ignored")
            settings.model = "same-model"
            settings.activeProfileID = "missing-profile"
            expect(settings.contextWindowTokens == 8192, "Missing profile cannot inherit custom vendor metadata")
            settings.activeProfileID = profile.id
            settings.contextWindowOverride = 12000
            expect(settings.contextWindowTokens == 12000, "Snapshot override precedes metadata")
            let encodedSettings = try JSONEncoder().encode(settings)
            expect(try JSONDecoder().decode(AISettings.self, from: encodedSettings).contextWindowTokens == 12000,
                   "Settings override round trip")
            settings.contextWindowOverride = 0
            expect(settings.contextWindowTokens == 64000, "Nonpositive override ignored")
            settings.contextWindowOverride = nil

            let work = AssistantWorkConfiguration(settings: settings)
            expect(work.contextWindowTokens == 64000, "Work captures effective size")
            AIModelCatalog.setContextWindowTokens(128000, forProfile: profile.id, model: "same-model")
            let restored = work.makeAISettings(apiKey: "")
            expect(restored.contextWindowOverride == 64000 && restored.contextWindowTokens == 64000,
                   "Work reconstruction keeps frozen size after metadata changes")
            let workData = try JSONEncoder().encode(work)
            expect(try JSONDecoder().decode(AssistantWorkConfiguration.self, from: workData).contextWindowTokens == 64000,
                   "Work size round trip")
            var legacyWorkJSON = try JSONSerialization.jsonObject(with: workData) as! [String: Any]
            legacyWorkJSON.removeValue(forKey: "contextWindowTokens")
            let legacyWorkData = try JSONSerialization.data(withJSONObject: legacyWorkJSON)
            let legacyWork = try JSONDecoder().decode(AssistantWorkConfiguration.self, from: legacyWorkData)
            expect(legacyWork.contextWindowTokens == nil, "Legacy Work decodes without frozen size")
            expect(AssistantWorkConfiguration().contextWindowTokens == nil, "Direct default Work stays unfrozen")
            expect(!String(decoding: workData, as: UTF8.self).contains("apiKey"), "Work stays credential free")
            expect(AIModelCatalog.validatedContextWindow(" 8192 \n") == 8192, "Positive integer validates")
            for invalid in ["", "0", "-1", "8k", "8.5", "1e6", "+8192", String(repeating: "9", count: 30)] {
                expect(AIModelCatalog.validatedContextWindow(invalid) == nil, "Reject invalid context size: \(invalid)")
            }
            expect(!AIModelCatalog.setContextWindowTokens(0, for: .custom, model: "same-model"),
                   "Vendor rejects zero capacity")
            expect(!AIModelCatalog.setContextWindowTokens(-1, forProfile: profile.id, model: "same-model"),
                   "Profile rejects negative capacity")
        } catch { failures.append("Context window schema: \(error)") }
        return failures
#else
        return []
#endif
    }
}
