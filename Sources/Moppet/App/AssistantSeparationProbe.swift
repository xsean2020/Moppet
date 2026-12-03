#if DEBUG
import AppKit
import SwiftUI

/// Drives the send closures registered by the real mounted Chat / Work
/// buttons. Every model response is scripted; no SDK transport is constructed.
@MainActor
enum AssistantSeparationProbe {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// A manually released response makes project-switch attribution
    /// deterministic, independent of host speed and network timing.
    private final class ScriptedProbeModel: BrainModel, @unchecked Sendable {
            struct Input: Sendable {
            let texts: [String]
            let images: [String]
        }
        private let lock = NSLock()
        private var inputs: [Input] = []
        private var pending: [AsyncThrowingStream<BrainStreamEvent, Error>.Continuation] = []

        var received: [Input] { lock.withLock { inputs } }

        func streamTurn(system: String, developer: String,
                        history: [BrainResponseItem], specs: [BrainTools.Spec]) async throws
            -> AsyncThrowingStream<BrainStreamEvent, Error> {
            let input = Input(texts: history.compactMap {
                if case .message("user", let text) = $0 { return text }
                return nil
            }, images: history.compactMap {
                if case .imageItem(_, let dataURL) = $0 { return dataURL }
                return nil
            })
            return AsyncThrowingStream { continuation in
                lock.withLock {
                    inputs.append(input)
                    pending.append(continuation)
                }
            }
        }

        func complete(_ text: String) {
            let continuations = lock.withLock {
                let value = pending
                pending.removeAll()
                return value
            }
            for continuation in continuations {
                continuation.yield(.textDelta(text))
                continuation.yield(.completed(finalMessage: text,
                    usage: BrainUsage(inputTokens: 1, outputTokens: 1)))
                continuation.finish()
            }
        }
    }

    static func run(outputPath: String) async -> Never {
        var report: [String] = []
        var succeeded = false
        do {
            try await exercise(outputPath: outputPath, report: &report)
            report.append("ASSISTANT SEPARATION PASS")
            succeeded = true
        } catch {
            report.append("FAIL: \(error)")
            report.append("ASSISTANT SEPARATION FAIL")
        }
        let text = report.joined(separator: "\n") + "\n"
        print(text, terminator: "")
        do {
            try text.write(to: URL(fileURLWithPath: outputPath), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("separation probe report write failed: \(error)\n".utf8))
            exit(1)
        }
        exit(succeeded ? 0 : 1)
    }

    private static func exercise(outputPath: String, report: inout [String]) async throws {
        let root = AssistantPreviewFixtures.prepareIsolatedStores()
        let temporaryPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        try require(root.resolvingSymlinksInPath().path.hasPrefix(temporaryPath),
                    "all persistence and project fixtures live under a temporary root", report: &report)
        defer { try? FileManager.default.removeItem(at: root) }
        let isolatedPaths = [BrainRollout.rootOverride, GrowthPaths.rootOverride,
            HarnessStore.rootOverride, AssistantWorkspaceStore.rootOverride,
            BrainMCPClient.configFileOverride, SkillsStore.storeFileOverride,
            MCPCapabilityCenter.httpConfigFileOverride]
        let fixturePrefix = root.resolvingSymlinksInPath().path + "/"
        try require(isolatedPaths.allSatisfy {
            $0?.resolvingSymlinksInPath().path.hasPrefix(fixturePrefix) == true
        }, "rollout, Work, growth, harness, Skills and MCP paths are isolated", report: &report)

        let chatModel = ScriptedProbeModel()
        let workModel = ScriptedProbeModel()
        let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root) {
            WorkCodingRuntime(model: workModel, mcpEnabled: false)
        }
        defer {
            workspace.closeWork()
            workModel.complete("Fixture teardown")
            chatModel.complete("Fixture teardown")
        }
        try require(workspace.workspaces.isEmpty && workspace.tasks.isEmpty,
                    "isolated production Work starts without demo projects or tasks", report: &report)
        let directoryA = try AssistantPreviewFixtures.prepareProjectDirectory(named: "Project-A", in: root)
        let directoryB = try AssistantPreviewFixtures.prepareProjectDirectory(named: "Project-B", in: root)
        try require(workspace.workspaces.isEmpty && workspace.tasks.isEmpty
            && FileManager.default.fileExists(atPath: directoryA.appendingPathComponent("Fixture.swift").path),
                    "temporary directories alone do not seed a Work project", report: &report)
        let projectA = try workspace.openProject(at: directoryA, named: "Project A")
        let projectB = try workspace.openProject(at: directoryB, named: "Project B")
        guard let workspaceID = workspace.activeWorkspace?.id else {
            throw Failure(description: "opening real fixture directories did not create a workspace")
        }
        workspace.selectProject(projectA.id, in: workspaceID)

        let chat = ChatSessionStore(isolatedForPreview: true)
        chat.brain.swapModel(chatModel)
        chat.brain.mcpEnabled = false
        chat.brain.announcesToPet = false
        defer { chat.brain.cancel() }
        let probe = AssistantNavigationProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.isOpaque = true
        let host = NSHostingView(rootView: AssistantView(
            preview: AssistantPreviewSnapshot(items: []), navigationProbe: probe,
            isolatedStore: chat, isolatedWorkspaceStore: workspace))
        host.frame = NSRect(x: 0, y: 0, width: 1240, height: 860)
        host.appearance = window.appearance
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.white.cgColor
        window.contentView = host
        window.setContentSize(NSSize(width: 1240, height: 860))
        defer {
            window.contentView = nil
            probe.actions.removeAll()
            probe.openCapabilities = nil
            probe.setDraft = nil
            probe.setWorkDraft = nil
            probe.setChatAttachments = nil
            probe.setWorkAttachments = nil
            probe.setChatModel = nil
            probe.setWorkModel = nil
            window.close()
        }
        try require(await waitUntil { probe.setDraft != nil && probe.setWorkDraft != nil
            && probe.setChatAttachments != nil && probe.setWorkAttachments != nil
            && probe.setChatModel != nil && probe.setWorkModel != nil },
                    "real assistant mounts separate Chat and Work input bindings", report: &report)
        guard let setChatDraft = probe.setDraft, let setWorkDraft = probe.setWorkDraft,
              let setChatAttachments = probe.setChatAttachments,
              let setWorkAttachments = probe.setWorkAttachments,
              let setChatModel = probe.setChatModel, let setWorkModel = probe.setWorkModel else {
            throw Failure(description: "mounted isolation input hooks are incomplete")
        }
        let brainID = ObjectIdentifier(chat.brain)
        setChatDraft("Unsent Chat draft")
        try await press("assistant.tab.workspace", probe: probe)
        setWorkDraft("First Work draft")
        await settle()
        try await press("assistant.tab.chat", probe: probe)
        try require(probe.draft == "Unsent Chat draft" && probe.workDraft == "First Work draft",
                    "Chat and Work preserve different drafts across a tab round trip", report: &report)
        setChatDraft("")
        await settle()
        try await press("assistant.tab.workspace", probe: probe)
        try require(probe.draft.isEmpty && probe.canSendWork,
                    "Work send is enabled while Chat draft is empty", report: &report)
        try await press("assistant.workspace.send", probe: probe)
        try require(await waitUntil { workModel.received.count == 1 },
                    "mounted Work send reaches only its scripted runtime", report: &report)
        try require(probe.workDraft.isEmpty && probe.draft.isEmpty && chatModel.received.isEmpty
            && workModel.received[0].texts.contains(where: { $0.contains("First Work draft") }),
                    "Work send consumes only its draft and never submits Chat", report: &report)

        try await press("assistant.workspace.project.\(projectB.id)", probe: probe)
        try require(probe.activeProjectID == projectB.id, "mounted project button switches to B during A's turn",
                    report: &report)
        workModel.complete("Project A delayed result")
        try require(await waitUntil {
            workspace.tasks.contains { $0.config.projectID == projectA.id
                && $0.response.contains("Project A delayed result") && $0.status != .running }
        }, "delayed Work completion retains its originating project", report: &report)
        try require(!probe.workMessageTexts.contains { $0.contains("Project A delayed result") }
            && !workspace.tasks.contains { $0.config.projectID == projectB.id },
                    "project B receives neither project A's result nor task", report: &report)
        try await press("assistant.workspace.project.\(projectA.id)", probe: probe)
        try require(await waitUntil { probe.workMessageTexts.contains { $0.contains("Project A delayed result") } },
                    "returning to A reveals its delayed result", report: &report)

        let chatImageData = try imageData(red: 0.9, green: 0.1, blue: 0.1)
        let workImageData = try imageData(red: 0.1, green: 0.2, blue: 0.9)
        let workImageURL = directoryA.appendingPathComponent("work-only.png")
        try workImageData.write(to: workImageURL)
        guard let chatAttachment = ChatAttachment(data: chatImageData),
              let workAttachment = AssistantWorkAttachment(fileURL: workImageURL) else {
            throw Failure(description: "separate image attachment fixtures could not be loaded")
        }
        let workImageURLString = try workAttachment.dataURL()
        try await press("assistant.tab.chat", probe: probe)
        setChatDraft("Chat owns this prompt")
        setChatAttachments([chatAttachment])
        setChatModel("offline-chat-model")
        await settle()
        try await press("assistant.tab.workspace", probe: probe)
        setWorkDraft("Work owns this prompt")
        setWorkAttachments([workAttachment])
        setWorkModel("offline-work-model")
        await settle()
        try require(probe.chatModel == "offline-chat-model" && probe.workModel == "offline-work-model"
            && probe.chatAttachmentNames.count == 1 && probe.workAttachmentNames == [workAttachment.name],
                    "Chat and Work retain separate models and image attachments", report: &report)
        try await press("assistant.workspace.send", probe: probe)
        try require(await waitUntil { workModel.received.count == 2 },
                    "second mounted Work send reaches scripted transport", report: &report)
        try require(probe.workDraft.isEmpty && probe.workAttachmentNames.isEmpty
            && probe.draft == "Chat owns this prompt" && probe.chatAttachmentNames.count == 1
            && probe.chatModel == "offline-chat-model",
                    "Work send consumes Work inputs and preserves all Chat inputs", report: &report)
        let workInput = workModel.received[1]
        try require(workInput.texts.contains { $0.contains("Work owns this prompt") }
            && !workInput.texts.contains { $0.contains("Chat owns this prompt") }
            && workInput.images.contains(workImageURLString)
            && !workInput.images.contains(chatAttachment.dataURL)
            && workspace.tasks.contains(where: { $0.prompt == "Work owns this prompt"
                && $0.config.model == "offline-work-model" }),
                    "Work transport receives only its prompt, image, and selected model", report: &report)
        workModel.complete("Work attachment response")
        try require(await waitUntil { workspace.tasks.allSatisfy { $0.status != .running } },
                    "second Work turn settles offline", report: &report)

        setWorkDraft("Keep Work unsent")
        setWorkAttachments([workAttachment])
        await settle()
        try await press("assistant.tab.chat", probe: probe)
        try require(probe.canSendChat, "Chat send stays enabled for its own inputs", report: &report)
        try await press("assistant.chat.send", probe: probe)
        try require(await waitUntil { chatModel.received.count == 1 },
                    "mounted Chat send reaches its independent scripted transport", report: &report)
        try require(probe.draft.isEmpty && probe.chatAttachmentNames.isEmpty
            && probe.workDraft == "Keep Work unsent" && probe.workAttachmentNames == [workAttachment.name]
            && probe.workModel == "offline-work-model",
                    "Chat send consumes Chat inputs and preserves all Work inputs", report: &report)
        let chatInput = chatModel.received[0]
        try require(chatInput.texts.contains { $0.contains("Chat owns this prompt") }
            && !chatInput.texts.contains { $0.contains("Work owns this prompt") }
            && chatInput.images == [chatAttachment.dataURL]
            && !chatInput.images.contains(workImageURLString)
            && workModel.received.count == 2 && probe.chatModel == "offline-chat-model",
                    "Chat transport receives only Chat prompt and image without starting Work", report: &report)
        chatModel.complete("Chat offline response")
        try require(await waitUntil { !chat.brain.isRunning }, "Chat scripted turn settles offline", report: &report)
        try await press("assistant.tab.workspace", probe: probe)
        try require(ObjectIdentifier(chat.brain) == brainID && probe.disappearances == 0,
                    "all sends and navigation preserve the mounted Chat agent", report: &report)
        try await capture(host, width: 980, outputPath: outputPath, report: &report)
        try await capture(host, width: 1240, outputPath: outputPath, report: &report)
    }

    private static func imageData(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw Failure(description: "image fixture bitmap missing")
        }
        let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: 1)
        for x in 0..<2 {
            for y in 0..<2 { bitmap.setColor(color, atX: x, y: y) }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(description: "image fixture PNG encoding failed")
        }
        return data
    }

    private static func require(_ condition: Bool, _ name: String,
                                report: inout [String]) throws {
        guard condition else { throw Failure(description: name) }
        report.append("PASS: \(name)")
    }

    private static func press(_ id: String, probe: AssistantNavigationProbe) async throws {
        guard await waitUntil({ probe.actions[id] != nil }), probe.press(id) else {
            throw Failure(description: "mounted button action missing: \(id)")
        }
        await settle()
    }

    private static func settle() async {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    private static func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { await settle() }
        return condition()
    }

    private static func capture(_ host: NSView, width: CGFloat, outputPath: String,
                                report: inout [String]) async throws {
        host.window?.setContentSize(NSSize(width: width, height: 860))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 860)
        await settle()
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw Failure(description: "screenshot bitmap missing at \(width)")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(description: "screenshot PNG encoding failed at \(width)")
        }
        let base = URL(fileURLWithPath: outputPath).deletingPathExtension().path
        let path = "\(base)-work-\(Int(width)).png"
        try png.write(to: URL(fileURLWithPath: path))
        report.append("SCREENSHOT: \(path)")
    }
}
#endif
