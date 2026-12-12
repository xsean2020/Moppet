import Foundation

/// Offline integration checks for AssistantWorkspaceStore. No provider, credential
/// store, network transport, or user project is used; an empty result means success.
enum AssistantWorkSmoke {
    @MainActor
    static func run() async -> [String] {
        await run(root: FileManager.default.temporaryDirectory)
    }

    /// Always create a unique fixture below `root`; it is never itself an
    /// authorized Work directory.
    @MainActor
    static func run(root: URL) async -> [String] {
        let fm = FileManager.default
        let scratch = root.appendingPathComponent("assistant-work-smoke-\(UUID().uuidString)",
                                                   isDirectory: true)
        let projectAURL = scratch.appendingPathComponent("project-a", isDirectory: true)
        let projectBURL = scratch.appendingPathComponent("project-b", isDirectory: true)
        let rollouts = scratch.appendingPathComponent("rollouts", isDirectory: true)
        var failures: [String] = []
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
            try fm.createDirectory(at: projectAURL, withIntermediateDirectories: false)
            try fm.createDirectory(at: projectBURL, withIntermediateDirectories: false)
            try fm.createDirectory(at: rollouts, withIntermediateDirectories: false)
            try "offline fixture\n".write(
                to: projectAURL.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
            try "offline fixture\n".write(
                to: projectBURL.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: scratch)
            return ["Assistant Work smoke fixture setup failed: \(error.localizedDescription)"]
        }

        let savedWorkspaceRoot = AssistantWorkspaceStore.rootOverride
        let savedRolloutRoot = BrainRollout.rootOverride
        let savedHarnessRoot = HarnessStore.rootOverride
        let savedGrowthRoot = GrowthPaths.rootOverride
        let savedGrowthEnabled = GrowthSettings.enabledOverride
        let savedGrowthEvolve = GrowthSettings.evolveOverride
        AssistantWorkspaceStore.rootOverride = scratch.appendingPathComponent("workspace-store", isDirectory: true)
        BrainRollout.rootOverride = rollouts
        HarnessStore.rootOverride = scratch.appendingPathComponent("harness", isDirectory: true)
        GrowthPaths.rootOverride = scratch.appendingPathComponent("growth", isDirectory: true)
        GrowthSettings.enabledOverride = false
        GrowthSettings.evolveOverride = false

        let runtimeTracker = RuntimeTracker()
        var stores: [AssistantWorkspaceStore] = []
        let gatedModel = GatedModel()
        let cwdGatedModel = GatedModel()

        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        func makeStore(root: URL, model: BrainModel) -> AssistantWorkspaceStore {
            AssistantWorkspaceStore(
                mode: .live,
                rootOverride: root,
                runtimeFactory: {
                    let runtime = WorkCodingRuntime(model: model, mcpEnabled: false)
                    runtimeTracker.append(runtime)
                    return runtime
                },
                settingsResolver: { configuration in
                    // Explicitly keyless/offline even when fixture configuration names a vendor.
                    AISettings(vendor: configuration.provider, baseURL: "", model: configuration.model,
                               apiKey: "", activeProfileID: nil)
                })
        }

        func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        // Negative assertions still yield the executor repeatedly, but never
        // use an unbounded wait or assume one sleep lets a queued task run.
        func remainsTrue(timeout: TimeInterval = 0.2, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                guard condition() else { return false }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        // MARK: Pure layout / capsule math (no fixture, provider or disk)

        func capsuleTask(_ id: String,
                         _ status: AssistantWorkspaceStore.TaskStatus)
            -> AssistantWorkspaceStore.WorkTask {
            AssistantWorkspaceStore.WorkTask(
                id: id, title: id, prompt: id, status: status, steps: [], response: "",
                config: .init(sessionID: "session", projectID: "project", model: "offline",
                              depth: "low", workspaceName: "workspace",
                              projectName: "project", rootCount: 1),
                snapshotRoots: [], capabilitySnapshot: nil)
        }

        let hiddenCapsule = WorkCapsuleReducer.summarize(
            tasks: [], awaitingTaskIDs: [], focusID: nil)
        expect(hiddenCapsule.mode == .hidden && hiddenCapsule.dots.isEmpty,
               "capsule: zero tasks hides the capsule")

        let singleCapsule = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("single", .running)], awaitingTaskIDs: [], focusID: nil)
        expect(singleCapsule.mode == .single
                && singleCapsule.running == 1
                && singleCapsule.focusTaskID == "single"
                && singleCapsule.dots.count == 1,
               "capsule: one task keeps the existing single-task shape")

        let allDoneCapsule = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("a", .success), capsuleTask("b", .success),
                    capsuleTask("c", .cancelled)],
            awaitingTaskIDs: [], focusID: nil)
        expect(allDoneCapsule.mode == .allDone
                && allDoneCapsule.finished == 3
                && allDoneCapsule.dots.allSatisfy { $0.kind == .done || $0.kind == .cancelled },
               "capsule: terminal sessions collapse into allDone")

        var many: [AssistantWorkspaceStore.WorkTask] = []
        for index in 0..<12 { many.append(capsuleTask("t\(index)", .running)) }
        let manyCapsule = WorkCapsuleReducer.summarize(
            tasks: many, awaitingTaskIDs: [], focusID: "t11")
        expect(manyCapsule.mode == .multi
                && manyCapsule.running == 12
                && manyCapsule.dots.count == WorkCapsuleReducer.maxDots
                && manyCapsule.overflow == 4
                && manyCapsule.dots.contains { $0.id == "t11" && $0.isFocus },
               "capsule: dots cap at 8, report overflow, and keep the focus task visible")

        let mixedCapsule = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("running", .running),
                    capsuleTask("waiting", .paused),
                    capsuleTask("failed", .partial),
                    capsuleTask("queued", .pending)],
            awaitingTaskIDs: ["running"], focusID: nil)
        expect(mixedCapsule.mode == .multi
                && mixedCapsule.running == 1
                && mixedCapsule.queued == 1
                && mixedCapsule.paused == 1
                && mixedCapsule.failed == 1
                && mixedCapsule.awaitingUser == 2
                && mixedCapsule.orderedTaskIDs.first == "running"
                && mixedCapsule.orderedTaskIDs.last == "queued",
               "capsule: attention waits sort ahead of running and queued")

        let fallbackCapsule = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("done", .success), capsuleTask("active", .running)],
            awaitingTaskIDs: [], focusID: "missing")
        expect(fallbackCapsule.focusTaskID == "active",
               "capsule: an invalid selected task falls back to the task needing attention")

        let reloadedCapsule = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("running", .running),
                    capsuleTask("waiting", .paused),
                    capsuleTask("failed", .partial),
                    capsuleTask("queued", .pending)],
            awaitingTaskIDs: ["running"], focusID: nil)
        expect(reloadedCapsule == mixedCapsule,
               "capsule: repeated summaries are stable and Equatable-friendly")

        // Presentation helpers use task facts, without inventing progress or diff totals.
        let emptyPresentationTask = capsuleTask("empty-presentation", .pending)
        expect(hiddenCapsule == WorkCapsuleSummary()
                && WorkCapsulePresentation.completedSteps(emptyPresentationTask) == 0
                && WorkCapsulePresentation.preview(emptyPresentationTask).isEmpty
                && !WorkCapsulePresentation.snapshotIsComplete(emptyPresentationTask),
               "capsule presentation: empty tasks have no progress, preview, or complete snapshot")

        var progressTask = capsuleTask("progress", .running)
        progressTask.steps = [
            .init(id: "done-a", label: "Read", detail: "", status: .success),
            .init(id: "active", label: "Edit", detail: "", status: .running),
            .init(id: "next", label: "Verify", detail: "", status: .pending),
            .init(id: "failed", label: "Check", detail: "", status: .failed),
            .init(id: "cancelled", label: "Skip", detail: "", status: .cancelled),
            .init(id: "paused", label: "Wait", detail: "", status: .paused),
            .init(id: "done-b", label: "Inspect", detail: "", status: .success)
        ]
        progressTask.stepIndex = progressTask.steps.count
        expect(WorkCapsulePresentation.completedSteps(progressTask) == 2,
               "capsule presentation: progress counts successful steps rather than cursor or terminal steps")
        progressTask.status = .success
        expect(WorkCapsulePresentation.completedSteps(progressTask) == 2,
               "capsule presentation: task success does not fabricate completed steps")

        let presentationGroups: [(AssistantWorkspaceStore.TaskStatus, Int, Int)] = [
            (.pending, 1, 0), (.running, 1, 0), (.paused, 0, 0),
            (.partial, 0, 0), (.interrupted, 0, 0),
            (.success, 2, 2), (.cancelled, 2, 2)
        ]
        for (status, group, awaitingGroup) in presentationGroups {
            let task = capsuleTask("group-\(status.rawValue)", status)
            expect(WorkCapsulePresentation.group(task, awaitingTaskIDs: ["unrelated"]) == group
                    && WorkCapsulePresentation.needsAttention(task, awaitingTaskIDs: []) == (group == 0),
                   "capsule presentation: \(status.rawValue) uses its attention/live/ended group")
            expect(WorkCapsulePresentation.group(task, awaitingTaskIDs: [task.id]) == awaitingGroup
                    && WorkCapsulePresentation.needsAttention(task, awaitingTaskIDs: [task.id])
                        == (awaitingGroup == 0),
                   "capsule presentation: \(status.rawValue) only honors a live explicit wait")
        }

        let snapshotCases: [(Bool, Bool, Bool)] = [
            (false, false, false), (true, false, false),
            (false, true, false), (true, true, true)
        ]
        for (baselineComplete, snapshotComplete, expected) in snapshotCases {
            var task = capsuleTask("snapshot", .success)
            task.changeBaselineComplete = baselineComplete
            task.changeSnapshotComplete = snapshotComplete
            expect(WorkCapsulePresentation.snapshotIsComplete(task) == expected,
                   "capsule presentation: snapshot completeness requires baseline=\(baselineComplete) and snapshot=\(snapshotComplete)")
        }

        var previewTask = capsuleTask("preview", .partial)
        previewTask.response = "  Response\n\twith   spacing  "
        expect(WorkCapsulePresentation.preview(previewTask) == "Response with spacing",
               "capsule presentation: response preview collapses whitespace")
        previewTask.error = "  Error\n\tneeds   attention  "
        expect(WorkCapsulePresentation.preview(previewTask) == "Error needs attention",
               "capsule presentation: nonempty errors take precedence over response text")
        previewTask.error = " \n\t "
        expect(WorkCapsulePresentation.preview(previewTask) == "Response with spacing",
               "capsule presentation: blank errors fall back to the response")
        previewTask.response = " \n\t "
        expect(WorkCapsulePresentation.preview(previewTask).isEmpty,
               "capsule presentation: whitespace-only content has an empty preview")
        previewTask.error = nil
        previewTask.response = String(repeating: "界", count: 180)
        expect(WorkCapsulePresentation.preview(previewTask) == previewTask.response,
               "capsule presentation: an exact-length preview is not truncated")
        previewTask.response = String(repeating: "👩🏽‍💻", count: 181)
        let truncatedPreview = WorkCapsulePresentation.preview(previewTask)
        expect(truncatedPreview == String(repeating: "👩🏽‍💻", count: 179) + "…"
                && truncatedPreview.count == 180,
               "capsule presentation: long previews are bounded without splitting grapheme clusters")

        let statusSummary = WorkCapsuleReducer.summarize(
            tasks: [capsuleTask("succeeded", .success), capsuleTask("cancelled", .cancelled),
                    capsuleTask("partial", .partial), capsuleTask("interrupted", .interrupted),
                    capsuleTask("paused", .paused), capsuleTask("running", .running),
                    capsuleTask("pending", .pending)],
            awaitingTaskIDs: ["succeeded", "cancelled", "partial", "interrupted", "paused", "running", "missing"],
            focusID: nil)
        expect(statusSummary.total == 7
                && statusSummary.running == 1 && statusSummary.queued == 1
                && statusSummary.paused == 1 && statusSummary.failed == 2
                && statusSummary.finished == 2 && statusSummary.awaitingUser == 2
                && statusSummary.focusTaskID == "partial"
                && statusSummary.orderedTaskIDs == ["partial", "interrupted", "paused", "running", "pending", "succeeded", "cancelled"],
               "capsule: summary counts each status once and ignores stale or missing waits")

        expect(AssistantPaneMetrics.clampRailWidth(
            500, windowWidth: 1440, inspectorWidth: 300, inspectorVisible: true) == 360
                && AssistantPaneMetrics.clampRailWidth(
                    500, windowWidth: 980, inspectorWidth: 300, inspectorVisible: true) == 260
                && AssistantPaneMetrics.clampRailWidth(
                    500, windowWidth: 980, inspectorWidth: 300, inspectorVisible: false) == 360
                && AssistantPaneMetrics.clampRailWidth(
                    50, windowWidth: 1440, inspectorWidth: 300, inspectorVisible: true) == 180,
               "panes: rail clamps to range and to the 420pt center reserve")

        expect(AssistantPaneMetrics.clampInspectorWidth(600, availableWidth: 1000) == 480
                && AssistantPaneMetrics.clampInspectorWidth(600, availableWidth: 748) == 327
                && AssistantPaneMetrics.clampInspectorWidth(100, availableWidth: 1000) == 260,
               "panes: inspector clamps to range and to the 420pt center reserve")

        func submit(_ store: AssistantWorkspaceStore, prompt: String,
                    projectID: String, workspaceID: String,
                    configuration: AssistantWorkConfiguration) throws -> String {
            guard let project = store.workspace(workspaceID)?.projects.first(where: { $0.id == projectID }),
                  !project.activeSessionID.isEmpty else {
                throw SmokeFailure(description: "fixture project has no active conversation: \(projectID)")
            }
            return try store.submitWork(prompt: prompt, conversationID: project.activeSessionID,
                                        projectID: projectID, workspaceID: workspaceID,
                                        attachments: [], configuration: configuration)
        }

        func drainRuntimes() async {
            for runtime in runtimeTracker.snapshot { await runtime.stopAndWait() }
        }

        do {
            let workspaceRoot = scratch.appendingPathComponent("workspace-store", isDirectory: true)
            let store = makeStore(root: workspaceRoot, model: gatedModel)
            stores.append(store)
            let workspace = store.createEmptyWorkspace(named: "Smoke workspace")
            let projectA = try store.openProject(at: projectAURL, named: "Project A", in: workspace.id)
            let projectB = try store.openProject(at: projectBURL, named: "Project B", in: workspace.id)
            let configurationA = AssistantWorkConfiguration(
                provider: .glm, baseURL: "", model: "offline-project-a", profileID: nil,
                depth: "low", sandboxMode: .workspaceWrite, approvalPolicy: .never, networkAccess: false)
            let configurationB = AssistantWorkConfiguration(
                provider: .glm, baseURL: "", model: "offline-project-b", profileID: nil,
                depth: "high", sandboxMode: .workspaceWrite, approvalPolicy: .never, networkAccess: false)
            try store.updateWorkConfiguration(configurationA, for: projectA.id)
            try store.updateWorkConfiguration(configurationB, for: projectB.id)

            let restoredConfigurationStore = AssistantWorkspaceStore(
                mode: .live, rootOverride: workspaceRoot,
                runtimeFactory: {
                    let runtime = WorkCodingRuntime(model: ScriptedModel(scripted: []), mcpEnabled: false)
                    runtimeTracker.append(runtime)
                    return runtime
                },
                settingsResolver: { configuration in
                    AISettings(vendor: configuration.provider, baseURL: "", model: configuration.model,
                               apiKey: "", activeProfileID: nil)
                })
            stores.append(restoredConfigurationStore)
            let restoredA = restoredConfigurationStore.workspace(workspace.id)?.projects.first { $0.id == projectA.id }
            let restoredB = restoredConfigurationStore.workspace(workspace.id)?.projects.first { $0.id == projectB.id }
            expect(restoredA?.modelConfiguration == configurationA
                && restoredB?.modelConfiguration == configurationB,
                   "separate project work configurations survive persistence and reload")

            do {
                let legacyRoot = scratch.appendingPathComponent("legacy-store", isDirectory: true)
                let legacyState: [String: Any] = [
                    "workspaces": [[
                        "id": "legacy-workspace",
                        "name": "Legacy workspace",
                        "activeProjectID": "legacy-project",
                        "projects": [[
                            "id": "legacy-project",
                            "name": "Legacy project",
                            "authorizedRoots": [projectAURL.path],
                            "grants": [projectAURL.path],
                            "activeSessionID": "legacy-conversation",
                            "demoGrant": false,
                            "conversations": [[
                                "id": "legacy-conversation",
                                "title": "Legacy conversation",
                                "messages": [[
                                    "id": "00000000-0000-0000-0000-000000000001",
                                    "role": "user",
                                    "text": "legacy message",
                                ]],
                            ]],
                        ]],
                    ]],
                    "activeWorkspaceID": "legacy-workspace",
                    "tasks": [[
                        "id": "legacy-task",
                        "title": "Legacy task",
                        "prompt": "legacy prompt",
                        "status": "success",
                        "response": "Legacy final answer.",
                        "steps": [["id": "legacy-step", "label": "Legacy", "detail": "Done"]],
                        "config": [
                            "sessionID": "legacy-conversation",
                            "projectID": "legacy-project",
                            "model": "legacy-model",
                            "depth": "low",
                            "workspaceName": "Legacy workspace",
                            "projectName": "Legacy project",
                            "rootCount": 1,
                        ],
                        "snapshotRoots": [projectAURL.path],
                    ], [
                        // 旧版本把最终答案抄进了步骤详情：载入时应当被清掉。
                        "id": "legacy-answer-task",
                        "title": "Legacy answer task",
                        "prompt": "legacy answer prompt",
                        "status": "success",
                        "response": "Legacy final answer.",
                        "steps": [["id": "execute", "label": "执行任务",
                                   "detail": "Legacy final answer.", "status": "success"]],
                        "config": [
                            "sessionID": "legacy-conversation",
                            "projectID": "legacy-project",
                            "model": "legacy-model",
                            "depth": "low",
                            "workspaceName": "Legacy workspace",
                            "projectName": "Legacy project",
                            "rootCount": 1,
                        ],
                        "snapshotRoots": [projectAURL.path],
                    ]],
                ]
                let data = try JSONSerialization.data(withJSONObject: legacyState, options: [.sortedKeys])
                let legacyURL = legacyRoot.appendingPathComponent("assistant-work.json")
                try fm.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
                try data.write(to: legacyURL)
                let legacyStore = makeStore(root: legacyRoot, model: ScriptedModel(scripted: []))
                stores.append(legacyStore)
                let legacyProject = legacyStore.workspace("legacy-workspace")?.projects.first
                let legacyConversation = legacyProject?.conversations.first
                let legacyTask = legacyStore.tasks.first { $0.id == "legacy-task" }
                expect(legacyProject?.rootBookmarks.isEmpty == true
                    && legacyProject?.modelConfiguration == nil,
                       "legacy projects load without bookmarks or a saved model configuration")
                expect(legacyConversation?.draft == "" && legacyConversation?.sendKind == "new"
                    && legacyConversation?.messages.first?.provenance == ""
                    && legacyConversation?.selectedTaskID == "" && legacyConversation?.planExpanded == false
                    && legacyConversation?.inspectorOpen == true
                    && legacyConversation?.capabilitySelection.skillID == ""
                    && legacyConversation?.capabilitySelection.toolKey == ""
                    && legacyConversation?.attachments.isEmpty == true
                    && legacyConversation?.workingDirectory == nil,
                       "legacy conversations load with current default selections and empty optional state")
                expect(legacyTask?.config.workConfiguration == AssistantWorkConfiguration(
                    provider: .glm, model: "legacy-model", depth: "low")
                    && legacyTask?.steps.first?.status == .pending
                    && !legacyStore.drawerOpen && !legacyStore.drawerAll,
                       "legacy task configuration and state metadata decode with compatible defaults")
                // 执行过程讲过程：旧记录里被抄进步骤详情的最终答案要清掉，
                // 真正的步骤说明不能被误伤。
                let legacyAnswerTask = legacyStore.tasks.first { $0.id == "legacy-answer-task" }
                expect(legacyAnswerTask?.steps.first?.detail == "",
                       "a legacy step that only repeated the final answer is cleared")
                expect(legacyTask?.steps.first?.detail == "Done",
                       "a genuine step detail survives the legacy repair")

                // 折叠态的「一句思考」：首行、去 markdown 记号、超长截断。
                expect(AssistantView.reasoningPreview(
                    ["", "```", "**先查表结构**，再算最近三天。\n第二行"]) == "先查表结构，再算最近三天。",
                       "the reasoning preview takes the first real line and strips markdown")
                expect(AssistantView.reasoningPreview(
                    [String(repeating: "很", count: 200)])?.hasSuffix("…") == true,
                       "an overlong reasoning preview is truncated")
                expect(AssistantView.reasoningPreview([]) == nil,
                       "no reasoning means no preview line")
            } catch {
                failures.append("legacy Assistant Work persistence fixture failed: \(error.localizedDescription)")
            }

            // Use the repository's ScriptedModel through the injected runtime
            // factory for a full successful store -> runtime -> persistence turn.
            let scriptedModel = ScriptedModel(scripted: [[
                .completed(finalMessage: "scripted offline completion", usage: nil),
            ]])
            let scriptedRoot = scratch.appendingPathComponent("scripted-store", isDirectory: true)
            let scriptedStore = makeStore(root: scriptedRoot, model: scriptedModel)
            stores.append(scriptedStore)
            let scriptedWorkspace = scriptedStore.createEmptyWorkspace(named: "Scripted workspace")
            let scriptedProject = try scriptedStore.openProject(
                at: projectAURL, named: "Scripted project", in: scriptedWorkspace.id)
            let scriptedTaskID = try submit(scriptedStore, prompt: "scripted offline turn",
                                            projectID: scriptedProject.id,
                                            workspaceID: scriptedWorkspace.id,
                                            configuration: configurationA)
            expect(await waitUntil {
                scriptedStore.tasks.first(where: { $0.id == scriptedTaskID })?.status == .success
            }, "injected ScriptedModel completes a Work-store task offline")
            expect(scriptedModel.receivedUserTexts.contains("scripted offline turn"),
                   "the scripted runtime receives only its submitted fixture prompt")

            // Tasks in one project are serialized. Cancelling a queued task
            // removes it without submitting it to the model.
            let firstID = try submit(store, prompt: "serial-first", projectID: projectA.id,
                                     workspaceID: workspace.id, configuration: configurationA)
            expect(await waitUntil { gatedModel.receivedPrompts.contains("serial-first") },
                   "the first same-project task reaches the gated offline model")
            let secondID = try submit(store, prompt: "serial-second", projectID: projectA.id,
                                      workspaceID: workspace.id, configuration: configurationA)
            let cancelledID = try submit(store, prompt: "serial-cancelled", projectID: projectA.id,
                                         workspaceID: workspace.id, configuration: configurationA)
            store.cancelTask(cancelledID)
            expect(store.tasks.first(where: { $0.id == secondID })?.status == .pending
                && store.tasks.first(where: { $0.id == cancelledID })?.status == .cancelled
                && gatedModel.receivedPrompts == ["serial-first"],
                   "same-project work queues serially and a pending task cancels without running")
            gatedModel.complete("serial-first")
            expect(await waitUntil { gatedModel.receivedPrompts.contains("serial-second") },
                   "the next same-project task starts only after the first finishes")
            gatedModel.complete("serial-second")
            expect(await waitUntil {
                [firstID, secondID, cancelledID].allSatisfy { id in
                    store.tasks.first(where: { $0.id == id })?.status.isTerminal == true
                }
            }, "same-project task outcomes settle")
            expect(!gatedModel.receivedPrompts.contains("serial-cancelled"),
                   "a cancelled pending task is never submitted")

            // A second project owns a separate drain and may run while the
            // first project's model turn remains gated.
            let parallelAID = try submit(store, prompt: "parallel-project-a", projectID: projectA.id,
                                         workspaceID: workspace.id, configuration: configurationA)
            expect(await waitUntil { gatedModel.receivedPrompts.contains("parallel-project-a") },
                   "project A starts its independent gated task")
            let parallelBID = try submit(store, prompt: "parallel-project-b", projectID: projectB.id,
                                         workspaceID: workspace.id, configuration: configurationB)
            expect(await waitUntil {
                gatedModel.receivedPrompts.contains("parallel-project-b")
            }, "project B runs independently while project A is still active")
            gatedModel.complete("parallel-project-a")
            gatedModel.complete("parallel-project-b")
            expect(await waitUntil {
                [parallelAID, parallelBID].allSatisfy { id in
                    store.tasks.first(where: { $0.id == id })?.status == .success
                }
            }, "independent project tasks complete")

            let drainJoinPathA = projectAURL.appendingPathComponent("drain-join-a.txt")
                .standardizedFileURL.resolvingSymlinksInPath()
            let drainJoinPathB = projectBURL.appendingPathComponent("drain-join-b.txt")
                .standardizedFileURL.resolvingSymlinksInPath()
            try "drain join baseline A\n".write(to: drainJoinPathA, atomically: true, encoding: .utf8)
            try "drain join baseline B\n".write(to: drainJoinPathB, atomically: true, encoding: .utf8)
            let drainJoinFinalA = "late drain join write A\n"
            let drainJoinFinalB = "late drain join write B\n"
            gatedModel.writeOnRelease(drainJoinFinalA, to: drainJoinPathA, for: "drain-join-a")
            gatedModel.writeOnRelease(drainJoinFinalB, to: drainJoinPathB, for: "drain-join-b")
            let drainJoinAID = try submit(store, prompt: "drain-join-a", projectID: projectA.id,
                                          workspaceID: workspace.id, configuration: configurationA)
            let drainJoinBID = try submit(store, prompt: "drain-join-b", projectID: projectB.id,
                                          workspaceID: workspace.id, configuration: configurationB)
            expect(await waitUntil { gatedModel.isHeld("drain-join-a") },
                   "runtime-drain join fixture holds project A")
            expect(await waitUntil { gatedModel.isHeld("drain-join-b") },
                   "runtime-drain join fixture holds independent project B")
            store.cancelTask(drainJoinAID)
            var drainJoinCompleted = false
            let drainJoin = Task { @MainActor in
                await store.awaitRuntimeDrain()
                drainJoinCompleted = true
            }
            await Task.yield()
            expect(await remainsTrue(timeout: 0.1) { !drainJoinCompleted },
                   "runtime-drain join waits while the first executor is still held")
            store.cancelTask(drainJoinBID)
            gatedModel.complete("drain-join-a")
            expect(await waitUntil {
                store.tasks.first(where: { $0.id == drainJoinAID })?.changedFiles.contains(where: {
                    $0.path == "drain-join-a.txt" && $0.after == drainJoinFinalA
                }) == true
            }, "first runtime drain records its late file write")
            expect(await remainsTrue(timeout: 0.1) {
                !drainJoinCompleted && gatedModel.isHeld("drain-join-b")
                    && !gatedModel.hasReturned("drain-join-b")
            }, "runtime-drain join stays pending for the later project drain")
            gatedModel.complete("drain-join-b")
            await drainJoin.value
            expect(drainJoinCompleted
                && [drainJoinAID, drainJoinBID].allSatisfy { id in
                    store.tasks.first(where: { $0.id == id })?.status == .cancelled
                }
                && store.tasks.first(where: { $0.id == drainJoinAID })?.changedFiles.contains(where: {
                    $0.path == "drain-join-a.txt" && $0.after == drainJoinFinalA
                }) == true
                && store.tasks.first(where: { $0.id == drainJoinBID })?.changedFiles.contains(where: {
                    $0.path == "drain-join-b.txt" && $0.after == drainJoinFinalB
                }) == true,
                   "runtime-drain join includes a second project drain scheduled while it waits")

            // The cancelled executor remains inside streamTurn until release.
            // B must advance during that drain; A's next baseline must not.
            let fixtureA = projectAURL.appendingPathComponent("fixture.txt")
                .standardizedFileURL.resolvingSymlinksInPath()
            let cancelledFinal = "final write from cancelled project A\n"
            gatedModel.writeOnRelease(cancelledFinal, to: fixtureA, for: "cancel-active-a")
            let cancelledActiveID = try submit(store, prompt: "cancel-active-a", projectID: projectA.id,
                                              workspaceID: workspace.id, configuration: configurationA)
            expect(await waitUntil { gatedModel.isHeld("cancel-active-a") },
                   "active cancellation fixture explicitly enters the suspended model call")
            let afterCancelID = try submit(store, prompt: "after-cancel-a", projectID: projectA.id,
                                          workspaceID: workspace.id, configuration: configurationA)
            let cancellationReason = "offline cancellation must survive late executor completion"
            store.cancelTask(cancelledActiveID, reason: cancellationReason)
            expect(store.tasks.first(where: { $0.id == cancelledActiveID })?.status == .cancelled
                && gatedModel.isHeld("cancel-active-a") && !gatedModel.hasReturned("cancel-active-a"),
                   "cancellation settles the UI while the checked-continuation executor is still held")
            let whileDrainingBID = try submit(store, prompt: "while-cancel-draining-b", projectID: projectB.id,
                                             workspaceID: workspace.id, configuration: configurationB)
            expect(await waitUntil { gatedModel.isHeld("while-cancel-draining-b") },
                   "independent project B enters its model while cancelled A is still draining")
            gatedModel.complete("while-cancel-draining-b")
            expect(await waitUntil {
                store.tasks.first(where: { $0.id == whileDrainingBID })?.status == .success
            }, "project B completes without releasing project A's cancelled executor")
            // 执行过程讲过程，不贴结论：任务落定后步骤详情既不该是运行中的
            // 占位说明，也不该等于最终答案。
            if let completedTask = store.tasks.first(where: { $0.id == whileDrainingBID }) {
                let answer = completedTask.response.trimmingCharacters(in: .whitespacesAndNewlines)
                expect(completedTask.steps.allSatisfy {
                    $0.detail != AssistantWorkspaceStore.workStepPlaceholder
                }, "a finished task drops the running-step placeholder")
                expect(completedTask.steps.allSatisfy {
                    $0.detail.trimmingCharacters(in: .whitespacesAndNewlines) != answer
                }, "a finished task never repeats its answer inside a step")
            }
            expect(await remainsTrue {
                gatedModel.isHeld("cancel-active-a") && !gatedModel.hasReturned("cancel-active-a")
                    && !gatedModel.receivedPrompts.contains("after-cancel-a")
                    && store.tasks.first(where: { $0.id == afterCancelID })?.status == .pending
                    && store.tasks.first(where: { $0.id == afterCancelID })?.changeBaselineComplete == false
                    && store.tasks.first(where: { $0.id == afterCancelID })?.changeBaseline.isEmpty == true
            }, "same-project work and baseline capture wait throughout the cancelled executor drain")
            gatedModel.complete("cancel-active-a")
            expect(await waitUntil { gatedModel.isHeld("after-cancel-a") },
                   "same-project queued work starts after the cancelled executor is explicitly released")
            expect(gatedModel.hasReturned("cancel-active-a")
                && gatedModel.returnedAfterCancellation("cancel-active-a"),
                   "the active executor really survived Task.cancel and returned only after release")
            let cancelledEvidence = store.tasks.first { $0.id == cancelledActiveID }
            expect(cancelledEvidence?.status == .cancelled
                && cancelledEvidence?.response == cancellationReason
                && cancelledEvidence?.error == cancellationReason
                && cancelledEvidence?.steps.allSatisfy { $0.status == .cancelled } == true
                && cancelledEvidence?.changeSnapshotComplete == true
                && cancelledEvidence?.changedFiles.contains(where: {
                    $0.path == "fixture.txt" && $0.before == "offline fixture\n" && $0.after == cancelledFinal
                }) == true,
                   "final cancelled evidence records the late write without replacing the cancellation outcome")
            expect(store.tasks.first(where: { $0.id == afterCancelID })?.changeBaseline[fixtureA.path] == cancelledFinal
                && store.tasks.first(where: { $0.id == afterCancelID })?.changeBaselineComplete == true,
                   "the next same-project baseline includes the cancelled executor's final write")
            gatedModel.complete("after-cancel-a")
            expect(await waitUntil {
                store.tasks.first(where: { $0.id == afterCancelID })?.status == .success
            }, "same-project successor completes after cancellation cleanup")
            expect(store.tasks.first(where: { $0.id == afterCancelID })?.changedFiles.isEmpty == true,
                   "the successor does not claim the cancelled predecessor's file change")

            // Reopen immediately, before releasing the old executor. New same-
            // project work must wait; the discarded old queue stays historical.
            let interruptedFinal = "final write from interrupted project A\n"
            gatedModel.writeOnRelease(interruptedFinal, to: fixtureA, for: "close-active")
            let closingActiveID = try submit(store, prompt: "close-active", projectID: projectA.id,
                                             workspaceID: workspace.id, configuration: configurationA)
            expect(await waitUntil { gatedModel.isHeld("close-active") },
                   "close/reopen fixture explicitly holds an unfinished executor")
            let closingPendingID = try submit(store, prompt: "close-pending", projectID: projectA.id,
                                              workspaceID: workspace.id, configuration: configurationA)
            expect(store.tasks.first(where: { $0.id == closingPendingID })?.status == .pending,
                   "close/reopen fixture includes queued unfinished work")
            store.closeWork()
            let interruptedResponse = store.tasks.first(where: { $0.id == closingActiveID })?.response
            let interruptedError = store.tasks.first(where: { $0.id == closingActiveID })?.error
            expect([closingActiveID, closingPendingID].allSatisfy { id in
                store.tasks.first(where: { $0.id == id })?.status == .interrupted
            } && gatedModel.isHeld("close-active"),
                   "closing Work interrupts active and queued history before the old executor drains")
            store.reopenWork()
            let reopenedTaskID = try submit(store, prompt: "close-reopened-a", projectID: projectA.id,
                                           workspaceID: workspace.id, configuration: configurationA)
            let reopenedBID = try submit(store, prompt: "close-reopened-b", projectID: projectB.id,
                                        workspaceID: workspace.id, configuration: configurationB)
            expect(await waitUntil { gatedModel.isHeld("close-reopened-b") },
                   "reopened independent project B advances while the old project A executor is held")
            gatedModel.complete("close-reopened-b")
            expect(await waitUntil {
                store.tasks.first(where: { $0.id == reopenedBID })?.status == .success
            }, "reopened project B completes independently of the old executor drain")
            expect(await remainsTrue {
                gatedModel.isHeld("close-active") && !gatedModel.hasReturned("close-active")
                    && !gatedModel.receivedPrompts.contains("close-reopened-a")
                    && !gatedModel.receivedPrompts.contains("close-pending")
                    && store.tasks.first(where: { $0.id == reopenedTaskID })?.status == .pending
                    && store.tasks.first(where: { $0.id == reopenedTaskID })?.changeBaselineComplete == false
                    && [closingActiveID, closingPendingID].allSatisfy { id in
                        store.tasks.first(where: { $0.id == id })?.status == .interrupted
                    }
            }, "immediate reopen holds new same-project work and never requeues interrupted history")
            gatedModel.complete("close-active")
            expect(await waitUntil { gatedModel.isHeld("close-reopened-a") },
                   "reopened same-project task starts only after the old executor drains")
            expect(gatedModel.returnedAfterCancellation("close-active")
                && store.tasks.first(where: { $0.id == reopenedTaskID })?.changeBaseline[fixtureA.path] == interruptedFinal,
                   "reopened same-project baseline includes the interrupted executor's final write")
            let interruptedEvidence = store.tasks.first { $0.id == closingActiveID }
            expect(interruptedEvidence?.status == .interrupted
                && interruptedEvidence?.response == interruptedResponse
                && interruptedEvidence?.error == interruptedError
                && interruptedEvidence?.steps.allSatisfy { $0.status == .cancelled } == true
                && interruptedEvidence?.changeSnapshotComplete == true
                && interruptedEvidence?.changedFiles.contains(where: {
                    $0.path == "fixture.txt" && $0.before == cancelledFinal && $0.after == interruptedFinal
                }) == true,
                   "late close-drain evidence preserves the original interrupted outcome and history")
            gatedModel.complete("close-reopened-a")
            expect(await waitUntil {
                store.tasks.first(where: { $0.id == reopenedTaskID })?.status == .success
            }, "new work completes after an immediate close/reopen drain")
            expect(store.tasks.first(where: { $0.id == reopenedTaskID })?.changedFiles.isEmpty == true
                && !gatedModel.receivedPrompts.contains("close-pending"),
                   "reopened work neither claims the old write nor resurrects the old queued task")

            // Revoke B while it has an executor and queued work. Finishing the
            // old executor must not dispatch any task with the revoked grant.
            let revokedActiveID = try submit(store, prompt: "revoke-active-b", projectID: projectB.id,
                                            workspaceID: workspace.id, configuration: configurationB)
            expect(await waitUntil { gatedModel.isHeld("revoke-active-b") },
                   "root revocation fixture explicitly enters its active executor")
            let revokedQueuedID = try submit(store, prompt: "revoke-queued-b", projectID: projectB.id,
                                            workspaceID: workspace.id, configuration: configurationB)
            store.removeRoot(projectBURL.path, from: projectB.id)
            expect([revokedActiveID, revokedQueuedID].allSatisfy { id in
                guard let task = store.tasks.first(where: { $0.id == id }) else { return false }
                return task.status == .cancelled && task.scopeRevoked
            }, "revoking a root cancels both active and queued captured authorizations")
            do {
                _ = try submit(store, prompt: "revoke-new-b", projectID: projectB.id,
                               workspaceID: workspace.id, configuration: configurationB)
                failures.append("new Work submission unexpectedly accepted a revoked project root")
            } catch let error as AssistantWorkStoreError {
                expect(error == .noAuthorizedRoots, "revoked root rejects new work with noAuthorizedRoots")
            }
            expect(await remainsTrue {
                gatedModel.isHeld("revoke-active-b") && !gatedModel.receivedPrompts.contains("revoke-queued-b")
            }, "revoked queued work stays undispatched while its predecessor drains")
            gatedModel.complete("revoke-active-b")
            expect(await waitUntil {
                gatedModel.returnedAfterCancellation("revoke-active-b")
                    && store.tasks.first(where: { $0.id == revokedActiveID })?.changeSnapshotComplete == true
            }, "the revoked active executor drains and its terminal evidence is merged")
            expect(await remainsTrue {
                !gatedModel.receivedPrompts.contains("revoke-queued-b")
                    && !gatedModel.receivedPrompts.contains("revoke-new-b")
                    && [revokedActiveID, revokedQueuedID].allSatisfy { id in
                        store.tasks.first(where: { $0.id == id })?.status == .cancelled
                    }
            }, "releasing a revoked executor never runs the old queue or a rejected new task")

            // Revoking only the selected conversation's root clears its cwd;
            // the next submission freezes to the project's remaining grant.
            let remainingRootID = try submit(store, prompt: "remaining-root-check", projectID: projectA.id,
                                             workspaceID: workspace.id, configuration: configurationA)
            expect(await waitUntil { gatedModel.isHeld("remaining-root-check") },
                   "working-directory revocation fixture holds its active executor")
            let remainingRootConversation = store.workspace(workspace.id)?.projects
                .first(where: { $0.id == projectA.id })?.activeSessionID ?? ""
            let remainingRootPath = projectBURL.standardizedFileURL.resolvingSymlinksInPath().path
            try store.addRoot(at: projectBURL, to: projectA.id)
            try store.setWorkingDirectory(projectAURL, conversationID: remainingRootConversation,
                                          projectID: projectA.id)
            store.removeRoot(projectAURL.path, from: projectA.id)
            let remainingRootsTaskID = try submit(store, prompt: "remaining-root-submit", projectID: projectA.id,
                                                  workspaceID: workspace.id, configuration: configurationA)
            let remainingTask = store.tasks.first { $0.id == remainingRootsTaskID }
            expect(remainingTask?.config.workingDirectory == remainingRootPath
                && remainingTask?.snapshotRoots == [remainingRootPath],
                   "revoking a cwd root clears it and falls back to the remaining authorized root")
            store.removeRoot(projectBURL.path, from: projectA.id)
            do {
                _ = try submit(store, prompt: "all-roots-revoked", projectID: projectA.id,
                               workspaceID: workspace.id, configuration: configurationA)
                failures.append("new Work submission unexpectedly accepted a project with all roots revoked")
            } catch let error as AssistantWorkStoreError {
                expect(error == .noAuthorizedRoots,
                       "new work rejects submission after the last remaining root is revoked")
            }
            expect(store.tasks.first(where: { $0.id == remainingRootID })?.scopeRevoked == true
                && store.tasks.first(where: { $0.id == remainingRootsTaskID })?.scopeRevoked == true,
                   "revoking both captured roots marks their work history as revoked")

            // stopAndWait must include the real executor, not just its already-
            // delivered stop callback, before persisted terminal evidence is read.
            // All lifecycle prompts are done; release unexpected late entrants as
            // well so a failed assertion cannot strand fixture cleanup.
            gatedModel.completeAll()
            await drainRuntimes()
            await store.awaitRuntimeDrain()
            expect(store.tasks.first(where: { $0.id == cancelledActiveID })?.changedFiles.contains(where: {
                $0.path == "fixture.txt" && $0.after == cancelledFinal
            }) == true, "stopAndWait retains the cancelled executor's final file evidence")

            let reopenedStore = makeStore(root: workspaceRoot, model: gatedModel)
            stores.append(reopenedStore)
            let persistedCancelled = reopenedStore.tasks.first { $0.id == cancelledActiveID }
            let persistedInterrupted = reopenedStore.tasks.first { $0.id == closingActiveID }
            expect(persistedCancelled?.status == .cancelled
                && persistedCancelled?.response == cancellationReason
                && persistedCancelled?.error == cancellationReason
                && persistedCancelled?.changeSnapshotComplete == true
                && persistedCancelled?.changedFiles.contains(where: { $0.after == cancelledFinal }) == true,
                   "final cancelled evidence and cancellation outcome survive persistence and reload")
            expect(persistedInterrupted?.status == .interrupted
                && persistedInterrupted?.response == interruptedResponse
                && persistedInterrupted?.error == interruptedError
                && persistedInterrupted?.changeSnapshotComplete == true
                && persistedInterrupted?.changedFiles.contains(where: { $0.after == interruptedFinal }) == true
                && reopenedStore.tasks.first(where: { $0.id == closingPendingID })?.status == .interrupted,
                   "final interrupted evidence and discarded queue history survive persistence and reload")
            let beforeReloadPromptCount = gatedModel.receivedPrompts.count
            expect(await remainsTrue {
                gatedModel.receivedPrompts.count == beforeReloadPromptCount
                    && !gatedModel.receivedPrompts.contains("close-pending")
                    && !gatedModel.receivedPrompts.contains("revoke-queued-b")
            }, "loading history never restarts interrupted or revoked tasks")
        } catch {
            failures.append("Assistant Work smoke failed: \(error.localizedDescription)")
        }

        do {
            // Work navigates by session: rename / delete / recency must all
            // behave at the conversation level, and deleting a session must
            // take its tasks with it instead of leaving orphaned rows.
            let sessionRoot = scratch.appendingPathComponent("session-project", isDirectory: true)
            try fm.createDirectory(at: sessionRoot, withIntermediateDirectories: true)
            let sessionPersistenceRoot = scratch.appendingPathComponent("session-store", isDirectory: true)
            let sessionStore = makeStore(root: sessionPersistenceRoot, model: gatedModel)
            stores.append(sessionStore)
            let sessionWorkspace = sessionStore.createEmptyWorkspace(named: "Session workspace")
            let sessionProject = try sessionStore.openProject(at: sessionRoot, named: "Session project",
                                                              in: sessionWorkspace.id)
            expect(sessionProject.conversations.count == 1,
                   "opening a project starts with exactly one session")
            expect(sessionStore.sessionPhase(for: sessionProject.activeSessionID,
                                             in: sessionProject.id) == .draft,
                   "an untouched session reports the draft phase")

            let second = sessionStore.newConversation(in: sessionProject, titled: "Session two")
            func session(_ id: String) -> AssistantWorkspaceStore.Conversation? {
                sessionStore.workspace(sessionWorkspace.id)?.projects
                    .first(where: { $0.id == sessionProject.id })?
                    .conversations.first(where: { $0.id == id })
            }
            expect(sessionStore.workspace(sessionWorkspace.id)?.projects
                    .first(where: { $0.id == sessionProject.id })?.conversations.first?.id == second.id,
                   "a new session lands at the top of the project's session list")

            sessionStore.renameConversation(second.id, in: sessionProject.id, title: "  Renamed session  ")
            expect(session(second.id)?.title == "Renamed session",
                   "renaming a session trims and stores the new title")
            sessionStore.renameConversation(second.id, in: sessionProject.id, title: "   ")
            expect(session(second.id)?.title == "Renamed session",
                   "a blank rename is ignored instead of clearing the title")

            let sessionReload = makeStore(root: sessionPersistenceRoot, model: gatedModel)
            stores.append(sessionReload)
            expect(sessionReload.workspace(sessionWorkspace.id)?.projects
                    .first(where: { $0.id == sessionProject.id })?
                    .conversations.first(where: { $0.id == second.id })?.title == "Renamed session",
                   "a session rename survives persistence and reload")

            let sessionConfiguration = AssistantWorkConfiguration(
                provider: .glm, baseURL: "", model: "offline-session", profileID: nil,
                depth: "low", sandboxMode: .workspaceWrite, approvalPolicy: .never, networkAccess: false)
            sessionStore.selectConversation(second.id)
            let doomedTaskID = try sessionStore.submitWork(
                prompt: "session-doomed", conversationID: second.id,
                projectID: sessionProject.id, workspaceID: sessionWorkspace.id,
                attachments: [], configuration: sessionConfiguration)
            expect(sessionStore.tasks.contains { $0.id == doomedTaskID },
                   "the fixture task is recorded inside its session")
            expect(sessionStore.sessionPhase(for: second.id, in: sessionProject.id) != .draft,
                   "a session with a task no longer reports the draft phase")
            expect(sessionStore.workspace(sessionWorkspace.id)?.projects
                    .first(where: { $0.id == sessionProject.id })?.conversations.first?.id == second.id,
                   "running a task promotes its session to the top of the list")

            sessionStore.deleteConversation(second.id, in: sessionProject.id)
            expect(!sessionStore.tasks.contains { $0.id == doomedTaskID },
                   "deleting a session removes the tasks it owns")
            expect(session(second.id) == nil,
                   "deleting a session removes the session row")
            expect(sessionStore.workspace(sessionWorkspace.id)?.projects
                    .first(where: { $0.id == sessionProject.id })?.conversations.count == 1,
                   "deleting the active session falls back to a remaining session")

            if let remaining = sessionStore.workspace(sessionWorkspace.id)?.projects
                .first(where: { $0.id == sessionProject.id })?.conversations.first {
                sessionStore.deleteConversation(remaining.id, in: sessionProject.id)
                expect(sessionStore.workspace(sessionWorkspace.id)?.projects
                        .first(where: { $0.id == sessionProject.id })?.conversations.count == 1,
                       "deleting the last session recreates one empty session for the composer")
            }
        } catch {
            failures.append("Assistant Work session smoke failed: \(error.localizedDescription)")
        }

        do {
            // Cwd is a per-conversation choice inside existing grants, not a
            // replacement authorization root. Isolate this fixture's snapshots.
            let cwdRoot = scratch.appendingPathComponent("cwd-project", isDirectory: true)
            let nested = cwdRoot.appendingPathComponent("nested", isDirectory: true)
            let alternate = cwdRoot.appendingPathComponent("alternate", isDirectory: true)
            let sibling = scratch.appendingPathComponent("cwd-project-sibling", isDirectory: true)
            let additional = scratch.appendingPathComponent("cwd-additional", isDirectory: true)
            for directory in [cwdRoot, nested, alternate, sibling, additional] {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try "nested relative fixture\n".write(to: nested.appendingPathComponent("relative.txt"),
                                                  atomically: true, encoding: .utf8)
            let parentFile = cwdRoot.appendingPathComponent("parent.txt")
            let additionalFile = additional.appendingPathComponent("additional.txt")
            try "authorized parent fixture\n".write(to: parentFile, atomically: true, encoding: .utf8)
            try "additional grant fixture\n".write(to: additionalFile, atomically: true, encoding: .utf8)
            func readCall(_ id: String, _ path: String) throws -> BrainStreamEvent {
                let data = try JSONSerialization.data(withJSONObject: ["path": path], options: [.sortedKeys])
                return .toolCall(BrainToolCall(callID: id, name: "read_file",
                                               argumentsJSON: String(decoding: data, as: UTF8.self)))
            }
            let cwdModel = ScriptedModel(scripted: [
                [try readCall("cwd-relative", "relative.txt"),
                 try readCall("cwd-parent", parentFile.path),
                 try readCall("cwd-additional", additionalFile.path),
                 .completed(finalMessage: nil, usage: nil)],
                [.completed(finalMessage: "cwd fixture complete", usage: nil)],
            ])
            var cwdRuntimeStarts = 0
            let cwdPersistenceRoot = scratch.appendingPathComponent("cwd-store", isDirectory: true)
            let cwdStore = AssistantWorkspaceStore(
                mode: .live, rootOverride: cwdPersistenceRoot,
                runtimeFactory: {
                    let model: BrainModel = cwdRuntimeStarts == 0 ? cwdGatedModel : cwdModel
                    cwdRuntimeStarts += 1
                    let runtime = WorkCodingRuntime(model: model, mcpEnabled: false)
                    runtimeTracker.append(runtime)
                    return runtime
                },
                settingsResolver: { configuration in
                    AISettings(vendor: configuration.provider, baseURL: "", model: configuration.model,
                               apiKey: "", activeProfileID: nil)
                })
            stores.append(cwdStore)
            let cwdWorkspace = cwdStore.createEmptyWorkspace(named: "Cwd workspace")
            let cwdProject = try cwdStore.openProject(at: cwdRoot, named: "Cwd project", in: cwdWorkspace.id)
            try cwdStore.addRoot(at: additional, to: cwdProject.id)
            try cwdStore.setWorkingDirectory(nested, conversationID: cwdProject.activeSessionID,
                                             projectID: cwdProject.id)
            let nestedPath = nested.standardizedFileURL.resolvingSymlinksInPath().path
            func selectedCwd(_ store: AssistantWorkspaceStore) -> String? {
                store.workspace(cwdWorkspace.id)?.projects.first(where: { $0.id == cwdProject.id })?
                    .conversations.first(where: { $0.id == cwdProject.activeSessionID })?.workingDirectory
            }
            expect(selectedCwd(cwdStore) == nestedPath,
                   "an existing nested directory inside an authorized root is accepted as cwd")
            let cwdReload = makeStore(root: cwdPersistenceRoot, model: gatedModel)
            stores.append(cwdReload)
            expect(selectedCwd(cwdReload) == nestedPath,
                   "conversation cwd survives persistence and reload")
            for outside in [sibling, scratch] {
                do {
                    try cwdStore.setWorkingDirectory(outside, conversationID: cwdProject.activeSessionID,
                                                     projectID: cwdProject.id)
                    failures.append("cwd selection unexpectedly accepted an outside or sibling fixture: \(outside.lastPathComponent)")
                } catch let error as AssistantWorkStoreError {
                    expect(error.kind == .invalidRoot && selectedCwd(cwdStore) == nestedPath,
                           "outside and prefix-sibling cwd choices are rejected without changing selection")
                }
            }
            let cwdConfiguration = AssistantWorkConfiguration(
                provider: .glm, baseURL: "", model: "offline-cwd", profileID: nil,
                depth: "low", sandboxMode: .workspaceWrite, approvalPolicy: .never, networkAccess: false)
            let cwdBlockerID = try submit(cwdStore, prompt: "cwd-blocker", projectID: cwdProject.id,
                                         workspaceID: cwdWorkspace.id, configuration: cwdConfiguration)
            expect(await waitUntil { cwdGatedModel.isHeld("cwd-blocker") },
                   "cwd freezing fixture holds the preceding same-project executor")
            let cwdTaskID = try submit(cwdStore, prompt: "cwd-frozen", projectID: cwdProject.id,
                                      workspaceID: cwdWorkspace.id, configuration: cwdConfiguration)
            try cwdStore.setWorkingDirectory(alternate, conversationID: cwdProject.activeSessionID,
                                             projectID: cwdProject.id)
            expect(cwdStore.tasks.first(where: { $0.id == cwdTaskID })?.status == .pending
                && cwdStore.tasks.first(where: { $0.id == cwdTaskID })?.config.workingDirectory == nestedPath
                && selectedCwd(cwdStore) == alternate.standardizedFileURL.resolvingSymlinksInPath().path,
                   "a queued task freezes cwd while later conversation cwd changes affect only future work")
            cwdGatedModel.complete("cwd-blocker")
            expect(await waitUntil {
                cwdStore.tasks.first(where: { $0.id == cwdBlockerID })?.status == .success
                    && cwdStore.tasks.first(where: { $0.id == cwdTaskID })?.status == .success
            }, "the queued frozen-cwd runtime completes its offline read checks")
            let cwdTask = cwdStore.tasks.first { $0.id == cwdTaskID }
            let expectedRoots = Set([cwdRoot, additional].map {
                $0.standardizedFileURL.resolvingSymlinksInPath().path
            })
            expect(cwdTask?.config.workingDirectory == nestedPath
                && cwdTask?.runtimeSessionID.flatMap { BrainRollout.load(sessionID: $0)?.lastTurnContext?.cwd } == nestedPath,
                   "the runtime uses the submitted cwd rather than the later conversation selection")
            expect(Set(cwdTask?.snapshotRoots ?? []) == expectedRoots
                && runtimeTracker.snapshot.last?.snapshot.map { Set($0.roots.map(\.path)) } == expectedRoots,
                   "choosing a nested cwd preserves all original authorized runtime roots")
            for (id, output) in [("cwd-relative", "nested relative fixture"),
                                 ("cwd-parent", "authorized parent fixture"),
                                 ("cwd-additional", "additional grant fixture")] {
                expect(cwdTask?.toolRecords.contains(where: {
                    $0.id == id && !$0.isError && $0.output.contains(output)
                }) == true, "frozen cwd resolves \(id) while retaining the full project grants")
            }
        } catch {
            failures.append("Assistant Work cwd smoke failed: \(error.localizedDescription)")
        }

        for store in stores { store.closeWork() }
        // closeWork cancels live runtimes synchronously; drain their executor
        // tasks before restoring process-wide overrides or deleting fixtures.
        gatedModel.completeAll()
        cwdGatedModel.completeAll()
        await drainRuntimes()
        for store in stores { await store.awaitRuntimeDrain() }
        AssistantWorkspaceStore.rootOverride = savedWorkspaceRoot
        BrainRollout.rootOverride = savedRolloutRoot
        HarnessStore.rootOverride = savedHarnessRoot
        GrowthPaths.rootOverride = savedGrowthRoot
        GrowthSettings.enabledOverride = savedGrowthEnabled
        GrowthSettings.evolveOverride = savedGrowthEvolve
        try? fm.removeItem(at: scratch)
        return failures
    }

    @MainActor
    private final class RuntimeTracker {
        private(set) var runtimes: [WorkCodingRuntime] = []
        var snapshot: [WorkCodingRuntime] { runtimes }
        func append(_ runtime: WorkCodingRuntime) { runtimes.append(runtime) }
    }

    private struct SmokeFailure: Error, LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }

    /// Hold streamTurn itself, not iteration of its returned stream: cancelling
    /// AsyncThrowingStream would otherwise finish immediately and never exercise
    /// the Store's executor drain. Only complete/completeAll resumes these checked
    /// continuations, including after Task.cancel(). All writes stay in fixtures.
    private final class GatedModel: BrainModel, @unchecked Sendable {
        private struct FinalWrite {
            let url: URL
            let text: String
        }

        private let lock = NSLock()
        private var prompts: [String] = []
        private var pending: [String: CheckedContinuation<Void, Never>] = [:]
        private var released = Set<String>()
        private var returned = Set<String>()
        private var cancelledOnReturn = Set<String>()
        private var finalWrites: [String: FinalWrite] = [:]
        private var finishingAll = false

        var receivedPrompts: [String] { lock.withLock { prompts } }
        func isHeld(_ prompt: String) -> Bool { lock.withLock { pending[prompt] != nil } }
        func hasReturned(_ prompt: String) -> Bool { lock.withLock { returned.contains(prompt) } }
        func returnedAfterCancellation(_ prompt: String) -> Bool {
            lock.withLock { cancelledOnReturn.contains(prompt) }
        }

        func writeOnRelease(_ text: String, to url: URL, for prompt: String) {
            lock.withLock { finalWrites[prompt] = FinalWrite(url: url, text: text) }
        }

        func streamTurn(system: String, developer: String,
                        history: [BrainResponseItem], specs: [BrainTools.Spec]) async throws
            -> AsyncThrowingStream<BrainStreamEvent, Error> {
            let prompt = history.reversed().compactMap { item -> String? in
                if case .message("user", let text) = item { return text }
                return nil
            }.first ?? "<missing prompt>"
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let releaseNow = lock.withLock {
                    prompts.append(prompt)
                    if finishingAll || released.contains(prompt) { return true }
                    pending[prompt] = continuation
                    return false
                }
                if releaseNow { continuation.resume() }
            }
            defer {
                let wasCancelled = Task.isCancelled
                lock.withLock {
                    returned.insert(prompt)
                    if wasCancelled { cancelledOnReturn.insert(prompt) }
                }
            }
            if let write = lock.withLock({ finalWrites[prompt] }) {
                // A final executor side effect must precede the Store's final
                // evidence and the next same-project task's baseline capture.
                try write.text.write(to: write.url, atomically: true, encoding: .utf8)
            }
            return AsyncThrowingStream { continuation in
                continuation.yield(.completed(finalMessage: "completed: \(prompt)", usage: nil))
                continuation.finish()
            }
        }

        func complete(_ prompt: String) {
            let continuation = lock.withLock {
                released.insert(prompt)
                return pending.removeValue(forKey: prompt)
            }
            continuation?.resume()
        }

        func completeAll() {
            let continuations = lock.withLock {
                // Also release a late entrant after an earlier assertion fails;
                // cleanup must never strand a checked continuation.
                finishingAll = true
                let values = Array(pending.values)
                pending.removeAll()
                return values
            }
            for continuation in continuations { continuation.resume() }
        }
    }
}

private extension AssistantWorkspaceStore.TaskStatus {
    var isTerminal: Bool {
        switch self {
        case .success, .partial, .cancelled, .interrupted: true
        case .pending, .running, .paused: false
        }
    }
}
