import Foundation

/// Holds a scripted turn without tools, network, credentials, or process execution.
private final class SkillPolicySmokeModel: BrainModel {
    private let lock = NSLock()
    private var held: Bool
    private var developers: [String] = []
    private var systems: [String] = []

    init(held: Bool = false) { self.held = held }
    var receivedDevelopers: [String] { lock.withLock { developers } }
    var receivedSystems: [String] { lock.withLock { systems } }
    func release() { lock.withLock { held = false } }

    func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                    specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        lock.withLock {
            developers.append(developer)
            systems.append(system)
        }
        while lock.withLock({ held }) { try await Task.sleep(nanoseconds: 10_000_000) }
        try Task.checkCancellation()
        return AsyncThrowingStream { continuation in
            continuation.yield(.completed(finalMessage: "offline skill result",
                                          usage: BrainUsage(inputTokens: 1, outputTokens: 1)))
            continuation.finish()
        }
    }
}

/// In-memory transport: no process, socket, credentials, or approval prompt.
private final class SkillPolicySmokeMCPTransport: BrainMCPTransport, @unchecked Sendable {
    let serverName: String
    private let lock = NSLock()
    private var calls: [String] = []
    var receivedCalls: [String] { lock.withLock { calls } }
    init(serverName: String) { self.serverName = serverName }
    func listToolInfos() async throws -> [BrainMCPClient.ToolInfo] { [] }
    func callTool(name: String, arguments: [String: Any]) async throws -> String {
        lock.withLock { calls.append(name) }
        return "offline:\(serverName)/\(name)"
    }
    func listResources() async throws -> [BrainMCPClient.ResourceInfo] { [] }
    func listResourceTemplates() async throws -> [BrainMCPClient.ResourceInfo] { [] }
    func readResource(uri: String) async throws -> String { "" }
}

/// Runs through the real Store → Runtime → Brain developer path under scoped files.
/// The production singleton and UserDefaults are never changed.
enum AssistantSkillPolicySmoke {
    @MainActor
    static func run() async -> [String] {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("skill-policy-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = scratch.appendingPathComponent("project", isDirectory: true)
        var failures: [String] = []
        func expect(_ value: Bool, _ name: String) { if !value { failures.append(name) } }
        do {
            try fm.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        } catch { return ["Skill policy fixture setup failed: \(error)"] }
        let savedRollouts = BrainRollout.rootOverride
        let savedHarness = HarnessStore.rootOverride
        let savedGrowth = GrowthPaths.rootOverride
        let savedEnabled = GrowthSettings.enabledOverride
        let savedEvolve = GrowthSettings.evolveOverride
        let savedMCPConfig = BrainMCPClient.configFileOverride
        let savedHTTPConfig = MCPCapabilityCenter.httpConfigFileOverride
        BrainMCPClient.configFileOverride = scratch.appendingPathComponent("mcp.json")
        MCPCapabilityCenter.httpConfigFileOverride = scratch.appendingPathComponent("mcp-http.json")
        BrainRollout.rootOverride = scratch.appendingPathComponent("rollouts", isDirectory: true)
        HarnessStore.rootOverride = scratch.appendingPathComponent("harness", isDirectory: true)
        GrowthPaths.rootOverride = scratch.appendingPathComponent("growth", isDirectory: true)
        GrowthSettings.enabledOverride = false
        GrowthSettings.evolveOverride = false
        defer {
            BrainRollout.rootOverride = savedRollouts
            HarnessStore.rootOverride = savedHarness
            GrowthPaths.rootOverride = savedGrowth
            GrowthSettings.enabledOverride = savedEnabled
            GrowthSettings.evolveOverride = savedEvolve
            BrainMCPClient.configFileOverride = savedMCPConfig
            MCPCapabilityCenter.httpConfigFileOverride = savedHTTPConfig
            try? fm.removeItem(at: scratch)
        }
        func waitUntil(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
            for _ in 0..<500 {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        do {
            // Configured names are frozen without starting processes or opening connections.
            let configuredMCPIDs: Set<String> = ["fixture", "fixture-extra", "http-fixture"]
            try JSONEncoder().encode([
                "fixture": BrainMCPClient.ServerConfig(command: "/never-executed"),
                "fixture-extra": BrainMCPClient.ServerConfig(command: "/never-executed"),
            ]).write(to: BrainMCPClient.configFile)
            try Data(#"{"http-fixture":{"url":"https://offline.invalid/mcp"}}"#.utf8)
                .write(to: MCPCapabilityCenter.httpConfigFile)
            let file = scratch.appendingPathComponent("skills.json")
            var legacy = SkillsStore.seedSkills
            for index in legacy.indices { legacy[index].enabled = false }
            let sentinel = "skill-policy-instructions-\(UUID().uuidString)"
            var custom = AssistantSkill(id: "fixture-custom", name: "Fixture", command: "fixture",
                                        skillDescription: "offline", scope: "workspace", enabled: false,
                                        instructions: sentinel, source: "fixture")
            legacy.append(custom)
            let legacyData = try JSONEncoder().encode(legacy)
            try legacyData.write(to: file)
            let skills = SkillsStore(storeFile: file)
            expect(skills.skill("release-notes")?.enabled == true,
                   "release-notes migration did not enable the former disabled seed")
            expect(skills.skills.filter(\.enabled).map(\.id) == ["release-notes"],
                   "migration overwrote another built-in or custom disabled choice")
            expect(try Data(contentsOf: file.appendingPathExtension("bak")) == legacyData,
                   "migration did not back up the previous library")
            skills.setEnabled("release-notes", false)
            skills.reload()
            expect(skills.skill("release-notes")?.enabled == false,
                   "release-notes migration ran twice after user disabled it")
            let fresh = SkillsStore(storeFile: scratch.appendingPathComponent("fresh.json"))
            expect(fresh.skills.allSatisfy(\.enabled), "fresh library did not enable all seeds")

            let corruptFile = scratch.appendingPathComponent("corrupt.json")
            let corruptBytes = Data("{ broken".utf8)
            try corruptBytes.write(to: corruptFile)
            let corrupt = SkillsStore(storeFile: corruptFile)
            corrupt.add(custom)
            let persistedCorrupt = try Data(contentsOf: corruptFile)
            expect(corrupt.persistenceLoadFailed && persistedCorrupt == corruptBytes,
                   "corrupt library was overwritten instead of blocking writes")
            expect(!fm.fileExists(atPath: corruptFile.appendingPathExtension("migratedDefaultAllOn.v1").path),
                   "corrupt library recorded a successful migration")

            var project = AssistantWorkspaceStore.Project(
                id: "fixture-project", name: "Fixture", authorizedRoots: [projectRoot.path], grants: [projectRoot.path],
                conversations: [], activeSessionID: "", demoGrant: false)
            for mode in [AssistantWorkspaceStore.SkillPolicy.Mode.inherit, .allowlist, .blocklist] {
                for contains in [false, true] {
                    project.skillPolicy = .init(mode: mode, ids: contains ? [custom.id] : [])
                    for workspace in [false, true] {
                        for enabled in [false, true] {
                            for workspaceOnly in [false, true] {
                                var candidate = custom
                                candidate.enabled = enabled
                                candidate.scope = workspaceOnly ? "workspace" : "chat"
                                let globalAllows = enabled && (!workspaceOnly || workspace)
                                let projectAllows = !workspace || mode == .inherit
                                    || (mode == .allowlist ? contains : !contains)
                                expect(skills.isAvailable(candidate, in: project, workspaceMode: workspace)
                                       == (globalAllows && projectAllows),
                                       "availability truth table failed: \(mode)/\(contains)/\(workspace)/\(enabled)/\(workspaceOnly)")
                                expect(skills.isAvailable(candidate, in: nil, workspaceMode: workspace) == globalAllows,
                                       "availability without project changed scope/global rules")
                            }
                        }
                    }
                }
                let roundtrip = try JSONDecoder().decode(AssistantWorkspaceStore.Project.self,
                                                         from: JSONEncoder().encode(project))
                expect(roundtrip.skillPolicy == project.skillPolicy, "project policy Codable roundtrip failed")
            }
            var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as! [String: Any]
            oldJSON.removeValue(forKey: "skillPolicy")
            let oldProject = try JSONDecoder().decode(AssistantWorkspaceStore.Project.self,
                from: JSONSerialization.data(withJSONObject: oldJSON))
            expect(oldProject.skillPolicy == .init(), "legacy project did not inherit global skills")

            typealias Policy = AssistantWorkspaceStore.SkillPolicy
            expect(Policy.mcpID("fixture") == "mcp:fixture"
                   && Policy.mcpID("fixture-extra") == "mcp:fixture-extra",
                   "MCP policy IDs lost their server namespace")
            for mode in [Policy.Mode.inherit, .allowlist, .blocklist] {
                for contains in [false, true] {
                    let policy = Policy(mode: mode, ids: contains
                        ? [custom.id, Policy.mcpID("fixture"), Policy.mcpID("unconfigured")] : ["fixture"])
                    let allowed = mode == .inherit || (mode == .allowlist ? contains : !contains)
                    expect(policy.permits(custom.id) == allowed
                           && policy.permits(Policy.mcpID("fixture")) == allowed,
                           "Skill/MCP policy truth table failed: \(mode)/\(contains)")
                    let expected: Set<String> = mode == .inherit ? configuredMCPIDs
                        : (mode == .allowlist ? (contains ? ["fixture"] : [])
                           : (contains ? configuredMCPIDs.subtracting(["fixture"]) : configuredMCPIDs))
                    expect(policy.allowedMCPServerIDs(from: configuredMCPIDs) == expected,
                           "configured MCP policy truth table failed: \(mode)/\(contains)")
                    expect(policy.allowedMCPServerIDs(from: []).isEmpty,
                           "MCP policy invented an unconfigured server")
                }
            }

            let legacyScope = WorkCodingScope(id: "legacy-policy", roots: [projectRoot])
            let deniedScope = WorkCodingScope(id: "deny-policy", roots: [projectRoot], allowedMCPServerIDs: [])
            let scoped = WorkCodingScope(id: "allow-policy", roots: [projectRoot], allowedMCPServerIDs: ["fixture"])
            for name in WorkCodingScope.allowedToolNames {
                expect(legacyScope.allowsTool(name) && deniedScope.allowsTool(name) && scoped.allowsTool(name),
                       "MCP policy removed a Work built-in: \(name)")
            }
            expect(legacyScope.allowsMCPServer("fixture") && legacyScope.allowsTool("mcp__fixture__echo")
                   && legacyScope.allowsTool("mcp__other__echo"), "nil MCP scope broke legacy server access")
            expect(!deniedScope.allowsMCPServer("fixture") && !deniedScope.allowsTool("mcp__fixture__echo"),
                   "empty MCP scope allowed a server")
            expect(scoped.allowsMCPServer("fixture") && !scoped.allowsMCPServer("fixture-extra")
                   && scoped.allowsTool("mcp__fixture__echo")
                   && !scoped.allowsTool("mcp__fixture-extra__echo")
                   && !scoped.allowsTool("mcp__fixture") && !scoped.allowsTool("mcp__fixture__")
                   && !scoped.allowsTool("mcp__other__echo") && !scoped.allowsTool("request_user_input"),
                   "MCP scope accepted a denied server, prefix collision, or malformed tool")
            let collisionScope = WorkCodingScope(id: "collision-policy", roots: [projectRoot], allowedMCPServerIDs: ["foo"])
            let mcpTools: [(server: String, name: String, description: String, schema: [String: Any])] = [
                ("foo", "echo", "offline", [:]),
                ("foo__bar", "echo", "offline", [:]),
                ("fixture", "echo", "offline", [:]),
                ("fixture-extra", "echo", "offline", [:]),
            ]
            let scopedNames = Set(BrainTools.allSpecs(mcpTools: mcpTools, mcpConnected: true, workScope: scoped).map(\.name))
            expect(scopedNames.contains("mcp__fixture__echo")
                   && !scopedNames.contains("mcp__fixture-extra__echo")
                   && !scopedNames.contains("mcp__foo__echo"), "MCP specs ignored project server policy")
            let collisionNames = Set(BrainTools.allSpecs(mcpTools: mcpTools, mcpConnected: true,
                                                        workScope: collisionScope).map(\.name))
            expect(collisionNames.contains("mcp__foo__echo") && !collisionNames.contains("mcp__foo__bar__echo"),
                   "MCP specs confused an allowed server with a blocked server containing __")
            let deniedNames = Set(BrainTools.allSpecs(mcpTools: mcpTools, mcpConnected: true,
                                                     workScope: deniedScope).map(\.name))
            expect(deniedNames.isSuperset(of: WorkCodingScope.allowedToolNames)
                   && !deniedNames.contains(where: { $0.hasPrefix("mcp__") }),
                   "empty MCP policy exposed external tool specs")
            for (scope, name) in [(deniedScope, "mcp__fixture__echo"), (scoped, "mcp__fixture-extra__echo")] {
                let output = await BrainTools.dispatch(
                    call: BrainToolCall(callID: "policy-denied", name: name, argumentsJSON: "{}"),
                    context: BrainTools.Context(
                        turn: BrainTurnContext(cwd: projectRoot.path, sandboxMode: .workspaceWrite,
                                               approvalPolicy: .never, model: "offline-policy"),
                        workspaceRoot: projectRoot, workScope: scope), emit: { _ in })
                expect(output.contains("tool is not available in Work coding"),
                       "blocked MCP dispatch bypassed the Work boundary: \(output)")
            }

            let shortServer = SkillPolicySmokeMCPTransport(serverName: "foo")
            let longServer = SkillPolicySmokeMCPTransport(serverName: "foo__bar")
            for allowsLongServer in [false, true] {
                let scope = WorkCodingScope(id: "dispatch-collision", roots: [projectRoot],
                    allowedMCPServerIDs: allowsLongServer ? ["foo__bar"] : ["foo"])
                let output = await BrainTools.dispatch(
                    call: BrainToolCall(callID: "collision", name: "mcp__foo__bar__list_tools", argumentsJSON: "{}"),
                    context: BrainTools.Context(
                        turn: BrainTurnContext(cwd: projectRoot.path, sandboxMode: .workspaceWrite,
                                               approvalPolicy: .never, model: "offline-policy"),
                        workspaceRoot: projectRoot, mcpClients: ["foo": shortServer, "foo__bar": longServer],
                        workScope: scope), emit: { _ in })
                if allowsLongServer {
                    expect(output == "offline:foo__bar/list_tools" && longServer.receivedCalls == ["list_tools"],
                           "allowed MCP server with __ did not dispatch to its exact transport: \(output)")
                } else {
                    expect(output.contains("MCP server is not available in Work coding: foo__bar")
                           && longServer.receivedCalls.isEmpty,
                           "blocked MCP server inherited an allowed server's prefix: \(output)")
                }
                expect(shortServer.receivedCalls.isEmpty, "MCP dispatch chose a shorter colliding server ID")
            }

            custom.enabled = true
            skills.update(custom)
            let peerSentinel = "second-skill-instructions-\(UUID().uuidString)"
            var peer = AssistantSkill(id: "fixture-peer", name: "Peer", command: "peer",
                                      skillDescription: "offline", scope: "chat", enabled: true,
                                      instructions: peerSentinel, source: "fixture")
            let disabledSentinel = "globally-disabled-\(UUID().uuidString)"
            let disabled = AssistantSkill(id: "fixture-disabled", name: "Disabled", command: "disabled",
                                         skillDescription: "offline", scope: "chat", enabled: false,
                                         instructions: disabledSentinel, source: "fixture")
            skills.add(peer)
            skills.add(disabled)
            let multiSnapshot = CapabilitySnapshot(modeIsWorkspace: true, skills: [custom, peer],
                                                   allowedMCPServerIDs: ["fixture"])
            let multiData = try JSONEncoder().encode(multiSnapshot)
            let decodedSnapshot = try JSONDecoder().decode(CapabilitySnapshot.self, from: multiData)
            expect(decodedSnapshot == multiSnapshot && decodedSnapshot.skill == custom
                   && decodedSnapshot.turnInstructions?.contains(sentinel) == true
                   && decodedSnapshot.turnInstructions?.contains(peerSentinel) == true
                   && decodedSnapshot.provenance.contains(custom.name)
                   && decodedSnapshot.provenance.contains(peer.name),
                   "multi-skill capability snapshot lost skills, instructions, provenance, or MCP policy")
            var legacySnapshotJSON = try JSONSerialization.jsonObject(with: multiData) as! [String: Any]
            legacySnapshotJSON.removeValue(forKey: "skills")
            legacySnapshotJSON.removeValue(forKey: "allowedMCPServerIDs")
            let legacySnapshot = try JSONDecoder().decode(CapabilitySnapshot.self,
                from: JSONSerialization.data(withJSONObject: legacySnapshotJSON))
            expect(legacySnapshot.skills == [custom] && legacySnapshot.allowedMCPServerIDs == nil
                   && legacySnapshot.turnInstructions == sentinel,
                   "legacy single-skill snapshot lost its instructions or unrestricted MCP default")
            legacySnapshotJSON.removeValue(forKey: "skill")
            let emptyLegacySnapshot = try JSONDecoder().decode(CapabilitySnapshot.self,
                from: JSONSerialization.data(withJSONObject: legacySnapshotJSON))
            expect(emptyLegacySnapshot.skills.isEmpty && emptyLegacySnapshot.turnInstructions == nil
                   && emptyLegacySnapshot.allowedMCPServerIDs == nil,
                   "legacy snapshot without skill failed to preserve empty instructions")
            legacySnapshotJSON["skills"] = []
            legacySnapshotJSON["skill"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(custom))
            legacySnapshotJSON["allowedMCPServerIDs"] = []
            let emptyCanonicalSnapshot = try JSONDecoder().decode(CapabilitySnapshot.self,
                from: JSONSerialization.data(withJSONObject: legacySnapshotJSON))
            expect(emptyCanonicalSnapshot.skills.isEmpty && emptyCanonicalSnapshot.skill == nil
                   && emptyCanonicalSnapshot.allowedMCPServerIDs == [],
                   "canonical empty skill/server arrays fell back to legacy privileges")
            expect(try JSONDecoder().decode(CapabilitySnapshot.self,
                from: JSONEncoder().encode(emptyCanonicalSnapshot)) == emptyCanonicalSnapshot,
                   "empty MCP deny policy changed during snapshot Codable roundtrip")

            var models: [SkillPolicySmokeModel] = []
            var holdNextModel = false
            let settings = AISettings(vendor: .glm, baseURL: "", model: "offline-skill", apiKey: "", activeProfileID: nil)
            let storeRoot = scratch.appendingPathComponent("work", isDirectory: true)
            let store = AssistantWorkspaceStore(rootOverride: storeRoot, runtimeFactory: {
                let model = SkillPolicySmokeModel(held: holdNextModel)
                models.append(model)
                return WorkCodingRuntime(model: model, mcpEnabled: false)
            }, settingsResolver: { _ in settings }, skillsStore: skills)
            defer { store.closeWork() }
            let workspace = store.createEmptyWorkspace(named: "Offline")
            let liveProject = try store.openProject(at: projectRoot, in: workspace.id)
            let conversationID = liveProject.activeSessionID
            let config = AssistantWorkConfiguration()
            let capabilityIDs: Set<String> = [
                custom.id, peer.id, disabled.id,
                Policy.mcpID("fixture"), Policy.mcpID("fixture-extra"), Policy.mcpID("http-fixture"),
            ]
            func currentPolicy() -> Policy {
                store.workspaces.flatMap(\.projects).first(where: { $0.id == liveProject.id })?.skillPolicy
                    ?? .init(mode: .blocklist, ids: ["missing-policy"])
            }
            let defaultPolicy = currentPolicy()
            expect(defaultPolicy == .init() && capabilityIDs.allSatisfy(defaultPolicy.permits),
                   "new project capabilities did not default to enabled")
            let missingPolicy = defaultPolicy
            do {
                try store.setCapabilityEnabled(projectID: "missing-project", id: custom.id,
                                               enabled: false, knownIDs: capabilityIDs)
                failures.append("missing project toggle did not throw")
            } catch let error as AssistantWorkStoreError {
                expect(error == .missingProject("missing-project"),
                       "missing project toggle threw the wrong error")
            } catch {
                failures.append("missing project toggle threw an unexpected error: \(error)")
            }
            expect(currentPolicy() == missingPolicy,
                   "missing project toggle mutated another project or policy")

            try store.setCapabilityEnabled(projectID: liveProject.id, id: custom.id,
                                           enabled: false, knownIDs: capabilityIDs)
            var togglePolicy = currentPolicy()
            expect(togglePolicy.mode == .blocklist && togglePolicy.ids == [custom.id]
                   && capabilityIDs.subtracting([custom.id]).allSatisfy(togglePolicy.permits),
                   "first capability disable did not leave every other capability enabled")
            try store.setCapabilityEnabled(projectID: liveProject.id, id: Policy.mcpID("fixture"),
                                           enabled: false, knownIDs: capabilityIDs)
            togglePolicy = currentPolicy()
            expect(!togglePolicy.permits(custom.id) && !togglePolicy.permits(Policy.mcpID("fixture"))
                   && togglePolicy.permits(peer.id) && togglePolicy.permits(Policy.mcpID("fixture-extra")),
                   "Skill and MCP toggles were not independent")
            try store.setCapabilityEnabled(projectID: liveProject.id, id: custom.id,
                                           enabled: true, knownIDs: capabilityIDs)
            expect(currentPolicy().permits(custom.id) && !currentPolicy().permits(Policy.mcpID("fixture")),
                   "reenabling a Skill changed an unrelated MCP toggle")
            try store.setCapabilityEnabled(projectID: liveProject.id, id: Policy.mcpID("fixture"),
                                           enabled: true, knownIDs: capabilityIDs)
            expect(currentPolicy().ids.isEmpty && capabilityIDs.allSatisfy(currentPolicy().permits),
                   "reenabling the MCP did not restore the default all-on policy")

            let legacyAllowlistedID = "legacy-allowlisted"
            try store.updateSkillPolicy(projectID: liveProject.id,
                policy: .init(mode: .allowlist,
                              ids: [custom.id, Policy.mcpID("fixture"), legacyAllowlistedID]))
            try store.setCapabilityEnabled(projectID: liveProject.id, id: peer.id,
                                           enabled: false, knownIDs: capabilityIDs)
            let convertedBlocklist = capabilityIDs.subtracting([custom.id, Policy.mcpID("fixture")])
            expect(currentPolicy() == .init(mode: .blocklist, ids: convertedBlocklist)
                   && currentPolicy().permits(custom.id) && currentPolicy().permits(Policy.mcpID("fixture"))
                   && !currentPolicy().permits(peer.id),
                   "allowlist conversion did not preserve effective known capabilities")
            try store.setCapabilityEnabled(projectID: liveProject.id, id: peer.id,
                                           enabled: true, knownIDs: capabilityIDs)
            expect(currentPolicy().ids == convertedBlocklist.subtracting([peer.id]),
                   "reenabling after allowlist conversion left the target blocked")

            let unknownBlocklistID = "legacy-unknown"
            try store.updateSkillPolicy(projectID: liveProject.id,
                policy: .init(mode: .blocklist, ids: [unknownBlocklistID, custom.id]))
            try store.setCapabilityEnabled(projectID: liveProject.id, id: custom.id,
                                           enabled: true, knownIDs: capabilityIDs)
            expect(currentPolicy().ids == [unknownBlocklistID] && !currentPolicy().permits(unknownBlocklistID),
                   "unknown blocklist IDs were not preserved")

            try store.updateSkillPolicy(projectID: liveProject.id, policy: .init())

            // Occupy the queue, then freeze a second task before editing live policy/library.
            holdNextModel = true
            let blockerID = try store.submitWork(prompt: "hold queue for snapshot test", conversationID: conversationID,
                projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config)
            let blockerStarted = await waitUntil { models.first?.receivedDevelopers.isEmpty == false }
            expect(blockerStarted, "queue blocker did not reach the offline model")
            holdNextModel = false
            expect(store.activeConversation?.capabilitySelection.skillID.isEmpty == true,
                   "automatic-skill fixture unexpectedly selected a skill")
            let includedID = try store.submitWork(prompt: "automatically use every permitted skill", conversationID: conversationID,
                projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config,
                selection: .init())
            let frozenSnapshot = store.tasks.first(where: { $0.id == includedID })?.capabilitySnapshot
            expect(frozenSnapshot?.skills == [custom, peer]
                   && frozenSnapshot?.allowedMCPServerIDs == configuredMCPIDs,
                   "empty selection did not freeze all allowed skills and configured MCP servers")
            expect(store.tasks.first(where: { $0.id == includedID })?.status == .pending && models.count == 1,
                   "snapshot fixture was not queued behind the held turn")
            custom.instructions = "edited-after-submit"
            custom.enabled = false
            peer.instructions = "peer-edited-after-submit"
            peer.enabled = false
            skills.update(custom)
            skills.update(peer)
            try store.updateSkillPolicy(projectID: liveProject.id,
                policy: .init(mode: .blocklist, ids: [custom.id, peer.id, Policy.mcpID("fixture")]))
            models.first?.release()
            let includedDone = await waitUntil { store.tasks.first(where: { $0.id == includedID })?.status == .success }
            expect(includedDone && store.tasks.first(where: { $0.id == blockerID })?.status == .success,
                   "queued multi-skill Work tasks did not complete")
            let includedDeveloper = models.count > 1 ? models[1].receivedDevelopers.first : nil
            expect(includedDeveloper?.contains(sentinel) == true && includedDeveloper?.contains(peerSentinel) == true,
                   "Work developer message omitted a frozen skill's instructions")
            expect(includedDeveloper?.contains("edited-after-submit") == false
                   && includedDeveloper?.contains(disabledSentinel) == false,
                   "Work reread live instructions or included a globally disabled skill")
            expect(models.count > 1 && models[1].receivedSystems.allSatisfy {
                !$0.contains(sentinel) && !$0.contains(peerSentinel)
            }, "automatic skills leaked into the system prompt")
            expect(store.runtimeSource(for: includedID) == nil && !store.awaitingUserTaskIDs.contains(includedID),
                   "completed Work task retained runtime ownership")

            // The next submission resumes the rollout but must discard both blocked skills.
            custom.enabled = true
            custom.instructions = sentinel
            peer.enabled = true
            peer.instructions = peerSentinel
            skills.update(custom)
            skills.update(peer)
            let includedSession = store.tasks.first(where: { $0.id == includedID })?.runtimeSessionID
            let excludedModelIndex = models.count
            let excludedID = try store.submitWork(prompt: "resume with project-disabled fixture skills", conversationID: conversationID,
                projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config,
                selection: .init(skillID: custom.id))
            let excludedSnapshot = store.tasks.first(where: { $0.id == excludedID })?.capabilitySnapshot
            expect(excludedSnapshot?.skills.isEmpty == true
                   && excludedSnapshot?.allowedMCPServerIDs == configuredMCPIDs.subtracting(["fixture"]),
                   "blocked skills or MCP server entered resumed task snapshot")
            expect(includedSession != nil && store.tasks.first(where: { $0.id == excludedID })?.runtimeSessionID == includedSession,
                   "excluded-skill regression did not exercise a resumed Work session")
            let excludedDone = await waitUntil { store.tasks.first(where: { $0.id == excludedID })?.status == .success }
            expect(excludedDone, "excluded skill Work task did not complete")
            expect(models.count > excludedModelIndex && !models[excludedModelIndex].receivedDevelopers.isEmpty
                   && models[excludedModelIndex].receivedDevelopers.allSatisfy {
                       !$0.contains(sentinel) && !$0.contains(peerSentinel) && !$0.contains(disabledSentinel)
                   }, "project-disabled skills reached resumed Work developer message")

            // Every policy mode submits the entire allowed set, regardless of a stale selection.
            let policyCases: [(Policy, [AssistantSkill])] = [
                (.init(), [custom, peer]),
                (.init(mode: .allowlist), []),
                (.init(mode: .allowlist, ids: [custom.id, peer.id, disabled.id]), [custom, peer]),
                (.init(mode: .blocklist, ids: [custom.id]), [peer]),
                (.init(mode: .blocklist, ids: [custom.id, peer.id]), []),
            ]
            for (policy, expectedSkills) in policyCases {
                try store.updateSkillPolicy(projectID: liveProject.id, policy: policy)
                let modelIndex = models.count
                let taskID = try store.submitWork(prompt: "automatic policy \(policy.mode)", conversationID: conversationID,
                    projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config,
                    selection: .init(skillID: disabled.id))
                let submittedSnapshot = store.tasks.first(where: { $0.id == taskID })?.capabilitySnapshot
                expect(submittedSnapshot?.skills == expectedSkills
                       && submittedSnapshot?.allowedMCPServerIDs == policy.allowedMCPServerIDs(from: configuredMCPIDs),
                       "automatic skill/MCP submission mismatch for \(policy.mode)/\(policy.ids)")
                let completed = await waitUntil { store.tasks.first(where: { $0.id == taskID })?.status == .success }
                expect(completed && models.count > modelIndex, "automatic policy task did not complete: \(policy.mode)")
                if models.count > modelIndex, let developer = models[modelIndex].receivedDevelopers.first {
                    for candidate in [custom, peer, disabled] {
                        expect(developer.contains(candidate.instructions) == expectedSkills.contains(where: { $0.id == candidate.id }),
                               "developer skills diverged from policy snapshot: \(policy.mode)/\(candidate.id)")
                    }
                } else { failures.append("automatic policy task did not reach model: \(policy.mode)") }
            }

            // Capture a real task from the public per-capability toggles.
            try store.updateSkillPolicy(projectID: liveProject.id, policy: .init())
            try store.setCapabilityEnabled(projectID: liveProject.id, id: custom.id,
                                           enabled: false, knownIDs: capabilityIDs)
            try store.setCapabilityEnabled(projectID: liveProject.id, id: Policy.mcpID("fixture"),
                                           enabled: false, knownIDs: capabilityIDs)
            let disabledSnapshotTaskID = try store.submitWork(
                prompt: "snapshot disabled capabilities", conversationID: conversationID,
                projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config,
                selection: .init(skillID: custom.id))
            let disabledSnapshot = store.tasks.first(where: { $0.id == disabledSnapshotTaskID })?.capabilitySnapshot
            expect(disabledSnapshot?.skills.contains(where: { $0.id == custom.id }) == false
                   && disabledSnapshot?.skills.contains(where: { $0.id == peer.id }) == true
                   && disabledSnapshot?.allowedMCPServerIDs == configuredMCPIDs.subtracting(["fixture"]),
                   "task snapshot included a disabled Skill or MCP server")
            let disabledSnapshotDone = await waitUntil {
                store.tasks.first(where: { $0.id == disabledSnapshotTaskID })?.status == .success
            }
            expect(disabledSnapshotDone, "disabled-capability snapshot task did not complete")
            try store.updateSkillPolicy(projectID: liveProject.id,
                                        policy: .init(mode: .blocklist, ids: [custom.id, peer.id]))
            try store.setCapabilityEnabled(projectID: liveProject.id, id: Policy.mcpID("fixture"),
                                           enabled: false, knownIDs: capabilityIDs)
            store.setInspectorOpen(false, conversationID: conversationID, projectID: liveProject.id)
            await store.flushPersistence()
            let restored = AssistantWorkspaceStore(rootOverride: storeRoot, skillsStore: skills)
            expect(restored.workspaces.first?.projects.first?.skillPolicy
                   == .init(mode: .blocklist, ids: [custom.id, peer.id, Policy.mcpID("fixture")]),
                   "Store capability toggle was not persisted")
            expect(restored.tasks.first(where: { $0.id == includedID })?.capabilitySnapshot == frozenSnapshot,
                   "Store persistence lost the queued multi-skill/MCP snapshot")
            expect(restored.tasks.first(where: { $0.id == excludedID })?.capabilitySnapshot == excludedSnapshot,
                   "Store persistence lost the resumed task's blocked-skill/server snapshot")
            expect(restored.workspaces.first?.projects.first?.conversations.first?.inspectorOpen == false,
                   "Store inspector setter was not persisted")
            restored.closeWork()

            holdNextModel = true
            let waitingID = try store.submitWork(prompt: "hold the offline turn", conversationID: conversationID,
                projectID: liveProject.id, workspaceID: workspace.id, attachments: [], configuration: config)
            let started = await waitUntil { store.runtimeSource(for: waitingID) != nil }
            expect(started, "held Work runtime did not expose its source")
            if let source = store.runtimeSource(for: waitingID) {
                let unrelatedSource = "unrelated-\(UUID().uuidString)"
                let unrelated = Task { @MainActor in
                    await ApprovalCenter.shared.request(title: "unrelated fixture", detail: "", source: unrelatedSource)
                }
                let unrelatedShown = await waitUntil { ApprovalCenter.shared.hasRequest(source: unrelatedSource) }
                expect(unrelatedShown && !store.awaitingUserTaskIDs.contains(waitingID),
                       "unrelated request attributed to a Work task")
                let matching = Task { @MainActor in
                    await ApprovalCenter.shared.request(title: "matching fixture", detail: "", source: source)
                }
                let matchingShown = await waitUntil { store.awaitingUserTaskIDs.contains(waitingID) }
                expect(matchingShown, "queued approval with exact runtime source was not attributed")
                ApprovalCenter.shared.dismissForSource(source)
                let resolved = await waitUntil { !store.awaitingUserTaskIDs.contains(waitingID) }
                expect(resolved, "resolved approval left the Work task awaiting")
                let savedInputSurface = UserInputCenter.chatSurfaceVisible
                UserInputCenter.chatSurfaceVisible = true
                defer { UserInputCenter.chatSurfaceVisible = savedInputSurface }
                let question = UserInputQuestion(id: "offline", header: "Fixture", question: "Continue?", options: [
                    .init(label: "Yes", description: "Continue"), .init(label: "No", description: "Stop")])
                let unrelatedInput = Task {
                    await UserInputCenter.shared.request(questions: [question], source: unrelatedSource)
                }
                let inputShown = await waitUntil { UserInputCenter.shared.hasRequest(source: unrelatedSource) }
                expect(inputShown && !store.awaitingUserTaskIDs.contains(waitingID),
                       "unrelated question attributed to a Work task")
                let matchingInput = Task {
                    await UserInputCenter.shared.request(questions: [question], source: source)
                }
                let queuedInputShown = await waitUntil { store.awaitingUserTaskIDs.contains(waitingID) }
                expect(queuedInputShown, "queued question with exact runtime source was not attributed")
                store.cancelTask(waitingID)
                await store.awaitRuntimeDrain()
                expect(store.runtimeSource(for: waitingID) == nil && !store.awaitingUserTaskIDs.contains(waitingID)
                       && !ApprovalCenter.shared.hasRequest(source: source)
                       && !UserInputCenter.shared.hasRequest(source: source),
                       "cancelled Work runtime retained source ownership or requests")
                expect(ApprovalCenter.shared.hasRequest(source: unrelatedSource)
                       && UserInputCenter.shared.hasRequest(source: unrelatedSource),
                       "Work cancellation dismissed another source's request")
                ApprovalCenter.shared.dismissForSource(unrelatedSource)
                UserInputCenter.shared.dismissForSource(unrelatedSource)
                _ = await matching.value
                _ = await unrelated.value
                _ = await matchingInput.value
                _ = await unrelatedInput.value
            }
            store.closeWork()
            await store.awaitRuntimeDrain()
        } catch {
            failures.append("Skill policy smoke failed: \(error)")
        }
        return failures
    }
}
