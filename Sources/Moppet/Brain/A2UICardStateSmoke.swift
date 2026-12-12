import Foundation
import A2UICore
import A2UISwiftUI

/// Real JSONL and native action-chain regressions; never reads or writes user sessions.
@MainActor
enum A2UICardStateSmoke {
    static func run() async -> [String] {
        var failures: [String] = []
        func expect(_ name: String, _ condition: Bool) {
            FileHandle.standardError.write(Data("\(condition ? "PASS" : "FAIL") a2ui-state: \(name)\n".utf8))
            if !condition { failures.append(name) }
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("a2ui-state-smoke-\(UUID().uuidString)", isDirectory: true)
        let previousRoot = BrainRollout.rootOverride
        BrainRollout.rootOverride = root
        defer {
            BrainRollout.rootOverride = previousRoot
            try? FileManager.default.removeItem(at: root)
        }
        let source = "card \"确认\"\n  button primary \"保守清理\" -> clean_safe"
        let markdown = "请选择：\n```a2ui\n\(source)\n```"
        let choice = A2UICardSelection(action: "clean_safe", label: "保守清理")
        func seed(_ items: [BrainResponseItem]) -> (String, BrainRollout.Writer) {
            let id = UUID().uuidString.lowercased()
            let writer = BrainRollout.Writer(meta: .init(
                id: id, timestamp: Date(), cwd: root.path,
                originator: "a2ui-state-smoke", cliVersion: "test", instructions: nil))
            for item in items { writer.append(item: item) }
            return (id, writer)
        }
        func agent(_ id: String, model: BrainModel? = nil) -> BrainAgent {
            var settings = AISettings()
            settings.contextWindowOverride = 128_000
            let result = BrainAgent(model: model ?? ScriptedModel(scripted: []), settings: settings)
            result.mcpEnabled = false
            result.announcesToPet = false
            result.resume(sessionID: id)
            return result
        }
        func text(_ items: [BrainResponseItem], _ index: Int) -> String {
            guard items.indices.contains(index), case .message(_, let content) = items[index] else { return "" }
            return content
        }
        func selected(_ items: [BrainResponseItem], _ index: Int) -> Bool {
            A2UICardState.selection(in: text(items, index)) == choice
        }
        func save(_ target: BrainAgent, _ index: Int, expected: String? = nil,
                  block: Int = 0, cardSource: String? = nil, session: String? = nil) -> Bool {
            target.recordA2UISelection(sessionID: session ?? target.sessionID, at: index,
                expectedContent: expected ?? text(target.items, index), blockIndex: block,
                source: cardSource ?? source, selection: choice)
        }
        let original: [BrainResponseItem] = [
            .message(role: "user", content: "goal"), .message(role: "assistant", content: markdown),
            .functionCall(callID: "call-a", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "call-a", output: "tool result"),
            .message(role: "assistant", content: markdown), .message(role: "user", content: "later"),
        ]
        let (id, writer) = seed(original)
        let active = agent(id)
        let (otherID, _) = seed(original)
        expect("reject session/index/role/content/source/block mismatches",
            !save(active, 1, session: otherID) && !save(active, -1) && !save(active, 99)
            && !save(active, 0) && !save(active, 1, expected: "stale")
            && !save(active, 1, cardSource: "wrong source") && !save(active, 1, block: 1)
            && active.items == original)
        let rolloutURL = BrainRollout.fileURL(for: id)
        let beforeFirstSelection = try? Data(contentsOf: rolloutURL)
        expect("write succeeds before publishing the selected marker", save(active, 1)
            && selected(active.items, 1) && selected(active.displayItems(), 1))
        let firstSelectionBackup = try? Data(contentsOf: rolloutURL.appendingPathExtension("bak"))
        expect("first selection backs up the exact preselection JSONL", beforeFirstSelection != nil
            && firstSelectionBackup == beforeFirstSelection)
        let changed = active.items
        expect("duplicate rejected with both stale and updated expected content",
            !save(active, 1, expected: markdown) && !save(active, 1)
            && active.items == changed)
        let reopened = agent(id)
        expect("new BrainAgent resumes selected card without adding messages",
            reopened.items == changed && reopened.items.count == original.count)
        expect("identical card in another item/session stays unselected",
            !selected(reopened.items, 4) && agent(otherID).items == original)
        writer.append(item: .message(role: "assistant", content: "late append"))
        expect("replacement preserves tool pairs and append order",
            BrainRollout.load(sessionID: id)?.items == changed + [.message(role: "assistant", content: "late append")])
        writer.append(.messageReplacement(index: -1, expectedContent: markdown, replacement: "bad"))
        writer.append(.messageReplacement(index: 999, expectedContent: markdown, replacement: "bad"))
        writer.append(.messageReplacement(index: 0, expectedContent: "goal", replacement: "bad"))
        writer.append(.messageReplacement(index: 4, expectedContent: "stale", replacement: "bad"))
        expect("replay ignores invalid indices, user targets and stale content without clearing history",
            BrainRollout.load(sessionID: id)?.items == changed + [.message(role: "assistant", content: "late append")])

        let doubled = markdown + "\n" + markdown
        let (doubleID, _) = seed([.message(role: "assistant", content: doubled)])
        let doubleAgent = agent(doubleID)
        expect("identical blocks in one message use block index", save(doubleAgent, 0, block: 1)
            && text(agent(doubleID).items, 0).components(separatedBy: "# moppet-selected-v1: ").count == 2)
        expect("second block selection does not consume first block", save(doubleAgent, 0, block: 0)
            && text(agent(doubleID).items, 0).components(separatedBy: "# moppet-selected-v1: ").count == 3)
        let (modernID, modernWriter) = seed([.message(role: "assistant", content: doubled)])
        let modernAgent = agent(modernID)
        let modernSaved = save(modernAgent, 0)
        modernWriter.append(item: .message(role: "user", content: "你在卡片里点击了：保守清理（动作 clean_safe）"))
        expect("modern click reply cannot migrate another identical unselected block", modernSaved
            && text(agent(modernID).items, 0) == text(modernAgent.items, 0))
        let malformed = source + "\n# moppet-selected-v1: not-base64!"
        let malformedCard = "```a2ui\n\(malformed)\n```"
        expect("malformed annotation does not masquerade as a saved decision",
            A2UICardState.selection(in: malformed) == nil
            && A2UICardState.selecting(in: malformedCard, blockIndex: 0,
                                      expectedSource: malformed, selection: choice) != nil)
        let example = "````markdown\n```a2ui\n\(source)\n```\n````"
        expect("fenced examples cannot be selected", A2UICardState.selecting(
            in: example, blockIndex: 0, expectedSource: source, selection: choice) == nil)

        var long: [BrainResponseItem] = [.message(role: "user", content: "first goal"),
                                         .message(role: "assistant", content: markdown)]
        long += (0..<6).map { .message(role: "assistant", content: "middle-\($0)") }
        long += [.message(role: "user", content: "recent"), .message(role: "assistant", content: markdown),
                 .functionCall(callID: "tail", name: "read_file", arguments: "{}"),
                 .functionCallOutput(callID: "tail", output: "tail output")]
        let (compactID, _) = seed(long)
        let compactAgent = agent(compactID)
        compactAgent.compactThreshold = 8
        compactAgent.compactKeepTail = 4
        compactAgent.compactHistoryIfNeeded()
        expect("automatic compaction shifts card index", compactAgent.items.count == 7
            && text(compactAgent.items, 4) == markdown)
        expect("auto-compacted retained tail persists against durable replay index", save(compactAgent, 4)
            && selected(agent(compactID).items, 9) && !selected(agent(compactID).items, 1))
        expect("retained head with identical tail remains precisely selectable", save(compactAgent, 1)
            && selected(agent(compactID).items, 1) && selected(agent(compactID).items, 9))
        let compactReplay = agent(compactID).items
        expect("automatic compaction replacement keeps original tools and other items",
            Array(compactReplay[2..<9]) == Array(long[2..<9])
            && Array(compactReplay[10..<12]) == Array(long[10..<12]))
        let (ambiguousID, ambiguousWriter) = seed(Array(original.prefix(2)))
        let ambiguousAgent = agent(ambiguousID)
        ambiguousWriter.append(item: .message(role: "assistant", content: markdown))
        expect("conflicting prefix/suffix duplicate mapping is rejected", !save(ambiguousAgent, 1)
            && !selected(ambiguousAgent.items, 1))
        let (missingID, missingWriter) = seed(Array(original.prefix(2)))
        let missingAgent = agent(missingID)
        missingWriter.append(.compacted(summary: "only summary remains on disk"))
        expect("missing durable card never reports saved", !save(missingAgent, 1)
            && !selected(missingAgent.items, 1) && missingAgent.lastError?.contains("尚未保存") == true)

        let (failureID, _) = seed(Array(original.prefix(2)))
        let failureAgent = agent(failureID)
        let failureURL = BrainRollout.fileURL(for: failureID)
        let beforeFailure = try? Data(contentsOf: failureURL)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: failureURL.path)
            expect("real file permission error returns false with no memory or disk selection",
                !save(failureAgent, 1) && !selected(failureAgent.items, 1)
                && failureAgent.lastError?.contains("尚未保存") == true
                && (try? Data(contentsOf: failureURL)) == beforeFailure)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: failureURL.path)
        } catch { expect("permission failure fixture", false) }
        failureAgent.invalidateRollout()
        expect("invalidated writer rejects selection", !save(failureAgent, 1)
            && !selected(failureAgent.items, 1))

        let (corruptID, _) = seed(Array(original.prefix(2)))
        let corruptAgent = agent(corruptID)
        let corruptURL = BrainRollout.fileURL(for: corruptID)
        let beforeCorruptSelection = corruptAgent.items
        do {
            var corruptBytes = try Data(contentsOf: corruptURL)
            corruptBytes.append(Data("{this is not valid JSON}\n".utf8))
            try corruptBytes.write(to: corruptURL)
            expect("newline-terminated corrupt record blocks selection and preserves original bytes",
                BrainRollout.load(sessionID: corruptID)?.items == beforeCorruptSelection
                && !save(corruptAgent, 1) && !selected(corruptAgent.items, 1)
                && corruptAgent.items == beforeCorruptSelection
                && corruptAgent.lastError?.contains("损坏") == true
                && (try? Data(contentsOf: corruptURL)) == corruptBytes)
        } catch { expect("corrupt rollout fixture", false) }

        for legacyReply in ["你在卡片里点击了：保守清理（动作 clean_safe）",
                            "I tapped “保守清理” on the card (action clean_safe)."] {
            let (legacyID, _) = seed([.message(role: "assistant", content: markdown),
                                      .message(role: "user", content: legacyReply)])
            let legacyAgent = agent(legacyID)
            expect("legacy generated reply restores on real rollout resume: \(legacyReply.prefix(8))",
                selected(legacyAgent.items, 0) && legacyAgent.items.count == 2
                && BrainRollout.records(sessionID: legacyID).count == 4)
        }
        let (ordinaryID, _) = seed([.message(role: "assistant", content: markdown),
                                   .message(role: "user", content: "我选择保守清理")])
        expect("ordinary user replies are not guessed as legacy clicks", !selected(agent(ordinaryID).items, 0))
        let (legacyAmbiguousID, _) = seed([.message(role: "assistant", content: doubled),
            .message(role: "user", content: "你在卡片里点击了：保守清理（动作 clean_safe）")])
        expect("ambiguous old identical cards remain untouched", text(agent(legacyAmbiguousID).items, 0) == doubled)
        let secondSource = "card \"继续\"\n  button default \"稍后\" -> later"
        let mixedMarkdown = markdown + "\n```a2ui\n\(secondSource)\n```"
        let (mixedID, _) = seed([.message(role: "assistant", content: mixedMarkdown),
            .message(role: "user", content: "你在卡片里点击了：保守清理（动作 clean_safe）")])
        let mixedAgent = agent(mixedID)
        let secondChoice = A2UICardSelection(action: "later", label: "稍后")
        let savedSecond = mixedAgent.recordA2UISelection(sessionID: mixedID, at: 0,
            expectedContent: text(mixedAgent.items, 0), blockIndex: 1, source: secondSource, selection: secondChoice)
        expect("new replacement replays after legacy migration of another block", savedSecond
            && agent(mixedID).items == mixedAgent.items)

        let reasoningModel = ScriptedModel(scripted: [
            [.reasoningDelta("consider the choices"), .textDelta(markdown),
             .completed(finalMessage: markdown, usage: nil)],
            [.textDelta(markdown), .completed(finalMessage: markdown, usage: nil)],
        ])
        let (reasoningID, _) = seed([])
        let reasoningAgent = agent(reasoningID, model: reasoningModel)
        for prompt in ["first", "another identical card"] {
            _ = await reasoningAgent.trySubmit(prompt)
            let end = Date().addingTimeInterval(5)
            while reasoningAgent.isRunning && Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        expect("reasoning notes shift display indices without changing raw history",
            reasoningAgent.items.count == 4 && reasoningAgent.displayItems().count == 5
            && text(reasoningAgent.displayItems(), 2) == markdown)
        expect("projected card index maps precisely past reasoning; identical card stays unselected",
            save(reasoningAgent, 2, expected: markdown) && selected(reasoningAgent.items, 1)
            && !selected(reasoningAgent.items, 3) && selected(agent(reasoningID).items, 1))

        let liveModel = CallbackModel()
        let (liveID, _) = seed(Array(original.prefix(2)))
        let liveAgent = agent(liveID, model: liveModel)
        liveModel.callback = { _ = save(liveAgent, 1) }
        _ = await liveAgent.trySubmit("continue")
        let deadline = Date().addingTimeInterval(5)
        while liveAgent.isRunning && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        liveModel.callback = nil
        expect("active model with an old history snapshot cannot overwrite selection", !liveAgent.isRunning
            && selected(liveAgent.items, 1) && selected(agent(liveID).items, 1)
            && text(liveAgent.items, liveAgent.items.count - 1) == "late model answer")
        let compactModel = CallbackModel()
        let (manualID, _) = seed(Array(original.prefix(2)))
        let manualAgent = agent(manualID, model: compactModel)
        compactModel.callback = { _ = save(manualAgent, 1) }
        _ = await manualAgent.compactNow()
        compactModel.callback = nil
        expect("manual compaction rereads retained head after model await", selected(manualAgent.items, 1))

        // Compile a real native card and dispatch its actual ResolvedAction.
        let (bridgeID, _) = seed(Array(original.prefix(2)))
        let bridgeAgent = agent(bridgeID)
        let bridgeURL = BrainRollout.fileURL(for: bridgeID)
        let bridge = A2UIActionBridge()
        let surfaceID = "a2ui-smoke-\(UUID().uuidString)"
        let previousHook = A2UIActionBridge.onAction
        var fired = 0
        A2UIActionBridge.onAction = { _, _ in fired += 1 }
        defer {
            A2UIActionBridge.onAction = previousHook
            A2UIActionRegistry.shared.selections.removeValue(forKey: surfaceID)
        }
        bridge.saveSelection = { decision in
            bridgeAgent.recordA2UISelection(sessionID: bridgeID, at: 1,
                expectedContent: text(bridgeAgent.items, 1), blockIndex: 0, source: source, selection: decision)
        }
        do {
            let processor = MessageProcessor(catalogs: A2UIMoppetCatalog.all, actionHandler: bridge)
            let parser = MessageParser()
            for raw in try A2UIDSL.compile(source, surfaceID: surfaceID) {
                processor.process(message: try parser.parse(jsonString: raw))
            }
            let vm = processor.surfaceGroupModel.surfacesMap.values.first
            vm?.actionHandler = bridge
            if let button = firstButtonNode(vm?.rootNode),
               let action = button.action(for: "action", userActivation: true) {
                try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: bridgeURL.path)
                action()
                expect("native action with real persistence failure never submits or selects", fired == 0
                    && !selected(bridgeAgent.items, 1) && A2UIActionRegistry.shared.selections[surfaceID] == nil)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bridgeURL.path)
                action()
                action()
                expect("native action submits once after durable save and rejects repeat", fired == 1
                    && selected(agent(bridgeID).items, 1)
                    && A2UIActionRegistry.shared.selections[surfaceID] == choice.label)
            } else { expect("native button action fixture", false) }
        } catch { expect("native action fixture: \(error.localizedDescription)", false) }
        return failures
    }

    private static func firstButtonNode(_ node: Node?) -> Node? {
        guard let node else { return nil }
        if node.action(for: "action", userActivation: true) != nil { return node }
        for key in ["children", "child"] {
            for child in node.children(for: key) {
                if let hit = firstButtonNode(child) { return hit }
            }
            if let hit = firstButtonNode(node.child(for: key)) { return hit }
        }
        return nil
    }

    private final class CallbackModel: BrainModel {
        var callback: (() -> Void)?
        func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                        specs: [BrainTools.Spec]) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
            callback?()
            return AsyncThrowingStream { continuation in
                continuation.yield(.textDelta("late model answer"))
                continuation.yield(.completed(finalMessage: "late model answer", usage: nil))
                continuation.finish()
            }
        }
    }
}
