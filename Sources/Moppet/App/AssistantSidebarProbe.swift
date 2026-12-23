#if DEBUG
import AppKit
import SwiftUI

/// Narrow, offline integration drive for the mounted assistant sidebar.
/// Enter through --probe-render so normal application services never start.
@MainActor
enum AssistantSidebarProbe {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func run(outputPath: String) async -> Never {
        var report: [String] = []
        var succeeded = false
        do {
            try await exercise(outputPath: outputPath, report: &report)
            report.append("ASSISTANT SIDEBAR PASS")
            succeeded = true
        } catch {
            report.append("FAIL: \(error)")
            report.append("ASSISTANT SIDEBAR FAIL")
        }
        let text = report.joined(separator: "\n") + "\n"
        print(text, terminator: "")
        do {
            try text.write(to: URL(fileURLWithPath: outputPath), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("sidebar probe report write failed: \(error)\n".utf8))
            exit(1)
        }
        exit(succeeded ? 0 : 1)
    }

    private static func exercise(outputPath: String, report: inout [String]) async throws {
        let fixtureRoot = AssistantPreviewFixtures.prepareIsolatedStores()
        guard let rolloutRoot = BrainRollout.rootOverride else {
            throw Failure(description: "isolated rollout root was not installed")
        }
        let temporaryPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        guard rolloutRoot.resolvingSymlinksInPath().path.hasPrefix(temporaryPath) else {
            throw Failure(description: "refusing fixture writes outside the temporary directory")
        }
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: fixtureRoot)
        defer { workspace.closeWork() }
        try require(workspace.workspaces.isEmpty && workspace.tasks.isEmpty,
                    "sidebar fixture uses empty isolated production Work", report: &report)

        let ids = (0..<3).map { _ in UUID().uuidString.lowercased() }
        let childIDs = ids.map { $0 + "-t1234abcd" }
        for (index, id) in ids.enumerated() {
            seed(id: id, title: "Sidebar fixture \(index + 1)",
                 date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)), child: false)
            seed(id: childIDs[index], title: "Synthetic child \(index + 1)",
                 date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)), child: true)
        }
        let originalBytes = try Dictionary(uniqueKeysWithValues: (ids + childIDs).map {
            ($0, try Data(contentsOf: BrainRollout.fileURL(for: $0)))
        })
        // 任务锚点：给第一个会话播两条账本记录，验证侧栏任务子列表与跳转入口。
        TaskLedger.shared.submit(id: "probe-task-a", sessionID: ids[0], lane: "task",
                                 title: "Sidebar task A", prompt: "Sidebar task A prompt",
                                 hasImages: false, stage: "running")
        TaskLedger.shared.update(id: "probe-task-a", stage: "ended", outcome: "completed",
                                 summary: "Probe summary A")
        TaskLedger.shared.submit(id: "probe-task-b", sessionID: ids[0], lane: "task",
                                 title: "Sidebar task B", prompt: "Sidebar task B prompt",
                                 hasImages: false, stage: "running")
        TaskLedger.shared.update(id: "probe-task-b", stage: "ended", outcome: "failed",
                                 summary: "Probe summary B")
        let store = ChatSessionStore(isolatedForPreview: true)
        store.refresh()
        let loaded = await waitUntil { Set(store.sessions.map(\.id)) == Set(ids) && store.totalSessions == 3 }
        if !loaded {
            let disk = BrainRollout.listSessions(limit: 50)
            report.append("DIAGNOSTIC: expected=\(ids.sorted()) store=\(store.sessions.map(\.id).sorted()) total=\(store.totalSessions) direct=\(disk.sessions.map(\.id).sorted()) directTotal=\(disk.total)")
        }
        try require(loaded, "synthetic parents load, task children stay out of history", report: &report)
        try require(store.currentSessionID == nil, "fixture has no active production conversation", report: &report)

        // 锚点约定：任务结果行必须用 "task-<taskID>" 作为滚动锚点，
        // 任务记录/侧栏任务才能跳到这里。纯函数校验，不触碰会话状态。
        let anchorRows = AssistantTranscriptProjector.rows(from: [
            .taskResult(taskID: "probe-anchor", title: "t", status: "completed",
                        summary: "s", usageTokens: nil)
        ])
        try require(anchorRows.contains { $0.id == ChatDeepLink.taskAnchor("probe-anchor") },
                    "task result row exposes its jump anchor", report: &report)

        // 深链只消费一次：登记 → take → 清空。
        ChatDeepLink.request(anchor: "anchor-x", sessionID: "session-x")
        let taken = ChatDeepLink.take()
        try require(taken?.anchor == "anchor-x" && taken?.sessionID == "session-x"
                    && !ChatDeepLink.hasPending,
                    "deep link is queued once and consumed once", report: &report)

        let probe = AssistantNavigationProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.isOpaque = true
        let domain = "Moppet.SidebarProbe." + UUID().uuidString
        guard let preferences = UserDefaults(suiteName: domain) else {
            throw Failure(description: "could not isolate sidebar preferences")
        }
        defer { preferences.removePersistentDomain(forName: domain) }
        let collapsedKey = AssistantPaneMetrics.railCollapsedKey
        preferences.set(false, forKey: collapsedKey)
        let host = NSHostingView(rootView: AssistantView(
            preview: AssistantPreviewSnapshot(items: []), navigationProbe: probe, isolatedStore: store,
            isolatedWorkspaceStore: workspace).defaultAppStorage(preferences))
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
        try require(await waitUntil { probe.actions["assistant.tab.workspace"] != nil
            && Set(probe.displayedSessionIDs) == Set(ids) },
                    "real assistant sidebar mounts with synthetic history", report: &report)
        try require(probe.surfaceMode == "chat" && probe.railVisible && probe.historyCount == 3,
                    "initial Chat tab exposes the history rail and true count", report: &report)
        try await capture(host, name: "chat", outputPath: outputPath, report: &report)
        // 侧栏会话下的任务子列表：展开 → 出现两条任务 → 收起。
        try await press("assistant.history.tasks.\(ids[0])", probe: probe)
        try require(probe.expandedSessionTaskIDs.contains(ids[0]),
                    "chat row expands its task list", report: &report)
        try await capture(host, name: "chat-tasks", outputPath: outputPath, report: &report)
        try await press("assistant.history.tasks.\(ids[0])", probe: probe)
        try require(probe.expandedSessionTaskIDs.isEmpty,
                    "chat row collapses its task list", report: &report)
        let brainID = ObjectIdentifier(store.brain)
        let workspaceID = probe.activeWorkspaceID
        guard let setDraft = probe.setDraft else { throw Failure(description: "mounted draft binding missing") }
        setDraft("Keep this unsent fixture draft")
        await settle()
        try await press("assistant.tab.workspace", probe: probe)
        try require(probe.surfaceMode == "workspace", "Workspace button selects Workspace", report: &report)
        try await capture(host, name: "workspace", outputPath: outputPath, report: &report)
        try await press("assistant.tab.chat", probe: probe)
        try require(probe.surfaceMode == "chat" && probe.draft == "Keep this unsent fixture draft"
            && ObjectIdentifier(store.brain) == brainID && probe.activeWorkspaceID == workspaceID
            && probe.disappearances == 0,
                    "tab round trip preserves draft, agent, workspace, and mounted lifecycle", report: &report)

        try await press("assistant.rail.collapse", probe: probe)
        try require(probe.railVisible && preferences.bool(forKey: collapsedKey),
                    "collapse keeps the compact sidebar mounted", report: &report)
        try await press("assistant.rail.expand", probe: probe)
        try require(probe.railVisible && !preferences.bool(forKey: collapsedKey)
                    && probe.draft == "Keep this unsent fixture draft" && ObjectIdentifier(store.brain) == brainID,
                    "expand restores the full sidebar and keeps the draft and agent", report: &report)

        try await press("assistant.history.manage", probe: probe)
        try require(probe.managingHistory && probe.selectedSessionIDs.isEmpty,
                    "Manage starts with no selected conversations", report: &report)
        try await press("assistant.history.row.\(ids[0])", probe: probe)
        try require(probe.selectedSessionIDs == Set([ids[0]]), "row button selects one conversation", report: &report)
        try await press("assistant.history.row.\(ids[0])", probe: probe)
        try require(probe.selectedSessionIDs.isEmpty, "row button toggles selection off", report: &report)
        try await press("assistant.history.all", probe: probe)
        try require(probe.selectedSessionIDs == Set(ids), "Select all selects displayed conversations", report: &report)
        try await press("assistant.history.all", probe: probe)
        try require(probe.selectedSessionIDs.isEmpty, "all-selected action clears selection", report: &report)
        try await press("assistant.history.row.\(ids[0])", probe: probe)
        try await press("assistant.history.all", probe: probe)
        try require(probe.selectedSessionIDs.isEmpty, "partial-selection action clears selection", report: &report)
        try await press("assistant.history.cancel", probe: probe)
        try require(!probe.managingHistory && probe.selectedSessionIDs.isEmpty,
                    "Cancel exits history management", report: &report)

        try await press("assistant.history.manage", probe: probe)
        try await press("assistant.history.row.\(ids[0])", probe: probe)
        try await press("assistant.tab.workspace", probe: probe)
        try require(!probe.managingHistory && probe.selectedSessionIDs.isEmpty,
                    "changing tabs clears history management and selection", report: &report)
        try await press("assistant.tab.chat", probe: probe)
        try await press("assistant.history.manage", probe: probe)
        for id in ids.prefix(2) { try await press("assistant.history.row.\(id)", probe: probe) }
        try await capture(host, name: "selection", outputPath: outputPath, report: &report)
        try await press("assistant.history.delete", probe: probe)
        try require(Set(probe.pendingDeletionIDs) == Set(ids.prefix(2)),
                    "Delete snapshots exactly the selected IDs", report: &report)
        try await press("assistant.history.confirm.cancel", probe: probe)
        try require(probe.pendingDeletionIDs.isEmpty && probe.selectedSessionIDs == Set(ids.prefix(2)),
                    "confirmation Cancel preserves selection", report: &report)
        try require((ids + childIDs).allSatisfy {
            (try? Data(contentsOf: BrainRollout.fileURL(for: $0))) == originalBytes[$0]
        }, "cancel leaves every parent and child rollout unchanged", report: &report)

        try await press("assistant.history.delete", probe: probe)
        try await press("assistant.history.confirm.delete", probe: probe)
        try require(await waitUntil { Set(store.sessions.map(\.id)) == Set([ids[2]])
            && store.totalSessions == 1 && probe.historyCount == 1 },
                    "confirmed bulk deletion refreshes history and total", report: &report)
        try require((Array(ids.prefix(2)) + Array(childIDs.prefix(2))).allSatisfy {
            !FileManager.default.fileExists(atPath: BrainRollout.fileURL(for: $0).path)
        }, "real deleteAll removes selected parent and task-child rollouts", report: &report)
        try require([ids[2], childIDs[2]].allSatisfy {
            (try? Data(contentsOf: BrainRollout.fileURL(for: $0))) == originalBytes[$0]
        }, "unselected parent and child rollouts survive byte-for-byte", report: &report)
        try require(probe.pendingDeletionIDs.isEmpty && probe.selectedSessionIDs.isEmpty
            && store.currentSessionID == nil && ObjectIdentifier(store.brain) == brainID,
                    "deletion clears pending selection without replacing the scripted agent", report: &report)
    }

    private static func capture(_ host: NSView, name: String, outputPath: String,
                                report: inout [String]) async throws {
        await settle()
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw Failure(description: "screenshot bitmap missing: \(name)")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(description: "screenshot PNG encoding failed: \(name)")
        }
        let base = URL(fileURLWithPath: outputPath).deletingPathExtension().path
        let path = "\(base)-\(name).png"
        try png.write(to: URL(fileURLWithPath: path))
        report.append("SCREENSHOT: \(path)")
    }

    private static func seed(id: String, title: String, date: Date, child: Bool) {
        let writer = BrainRollout.Writer(meta: BrainRollout.SessionMeta(
            id: id, timestamp: date, cwd: "/tmp", originator: child ? BrainRollout.taskOriginator : "sidebar-probe",
            cliVersion: "sidebar-probe", instructions: nil))
        writer.append(item: .message(role: "user", content: title))
        writer.append(item: .message(role: "assistant", content: "Synthetic offline fixture."))
    }

    private static func press(_ id: String, probe: AssistantNavigationProbe) async throws {
        guard await waitUntil({ probe.actions[id] != nil }), probe.press(id) else {
            throw Failure(description: "mounted button action missing: \(id)")
        }
        await settle()
    }

    private static func require(_ condition: Bool, _ name: String, report: inout [String]) throws {
        guard condition else { throw Failure(description: name) }
        report.append("PASS: \(name)")
    }

    private static func settle() async {
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    private static func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await settle() }
        return condition()
    }
}
#endif
