import Foundation

/// Pure, offline history projection and navigation regressions. The caller owns invocation/reporting.
/// Fixtures never construct workspace/session stores, providers, credentials, or persistence.
enum AssistantHistoryNavigationSmoke {
    @MainActor
    static func run() -> [String] {
        var failures: [String] = []
        func expect(_ value: Bool, _ name: String, _ detail: String = "") {
            if !value {
                failures.append("history-navigation: \(name)\(detail.isEmpty ? "" : " — " + detail)")
            }
        }
        func finish(_ store: AssistantTranscriptNavigationStore) {
            if let request = store.request { store.complete(request) }
        }
        func frame(_ y: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: 0, y: y, width: 600, height: height)
        }
        func workID(_ message: AssistantWorkspaceStore.Message) -> String {
            "work-message-\(message.id.uuidString)"
        }

        // Exercise the real Chat display projection: only user rows create history nodes;
        // duplicate prose must not merge turns or regenerate their original row identities.
        do {
            let empty = AssistantHistoryProjection.chat(rows: [])
            expect(empty.entries.isEmpty && empty.rowEntries.isEmpty, "empty Chat projection")
            let items: [BrainResponseItem] = [
                .message(role: "assistant", content: "Restored introduction"),
                .message(role: "user", content: "Same request\nMore detail"),
                .message(role: "assistant", content: "Inspecting"),
                .reasoning(summary: "Offline thought"),
                .functionCall(callID: "history-tool", name: "read_file", arguments: "{}"),
                .functionCallOutput(callID: "history-tool", output: "Offline result"),
                .message(role: "assistant", content: "Same answer"),
                .message(role: "user", content: "Same request\nMore detail"),
                .message(role: "assistant", content: "Same answer"),
                .imageItem(callID: "history-image", dataURL: "data:image/png;base64,c21va2U="),
                .taskResult(taskID: "history-result", title: "Task result", status: "success",
                            summary: "Offline", usageTokens: 0),
            ]
            let full = AssistantTranscriptProjector.rows(from: items)
            let visible = AssistantChatTranscriptProjector.rows(from: full, items: items, isWorking: false)
            let projection = AssistantHistoryProjection.chat(rows: visible)
            let userIDs = full.compactMap { row -> String? in
                if case .item(_, .message("user", _)) = row.content { return row.id }
                return nil
            }
            expect(userIDs.count == 2 && Set(userIDs).count == 2,
                   "duplicate Chat text has distinct row IDs")
            expect(projection.entries.map(\.id) == userIDs,
                   "Chat history contains only original user nodes")
            expect(projection.entries.map(\.title) == ["Same request", "Same request"],
                   "Chat history uses first-line titles without deduplicating text")
            expect(projection.entries.map(\.detail) == ["Same answer", "Same answer"],
                   "Chat history preview uses the final assistant answer")
            let visibleIndices = visible.compactMap { row -> Int? in
                if case .item(let index, _) = row.content { return index }
                return nil
            }
            expect(visibleIndices == [0, 1, 6, 7, 8, 9, 10] && visibleIndices.count == visible.count,
                   "Chat history input excludes tools, reasoning, and process prose")
            expect(Set(projection.rowEntries.keys).isSubset(of: Set(visible.map(\.id))),
                   "hidden Chat tool rows have no history mapping")
            if userIDs.count == 2, let first = userIDs.first, let second = userIDs.last {
                let expected = Dictionary(uniqueKeysWithValues: visible.compactMap { row -> (String, String)? in
                    guard case .item(let index, _) = row.content, index > 0 else { return nil }
                    return (row.id, index < 7 ? first : second)
                })
                expect(projection.rowEntries == expected,
                       "Chat answer/image/task rows map to their own user turn",
                       "orphan introduction must remain unmapped; equal answers belong to different turns")
            } else {
                expect(false, "Chat row mapping fixture has two user turns")
            }
            let appendedItems = items + [
                .message(role: "assistant", content: "Additional result"),
                .message(role: "user", content: "Same request\nMore detail"),
            ]
            let appendedFull = AssistantTranscriptProjector.rows(from: appendedItems)
            let appendedRows = AssistantChatTranscriptProjector.rows(
                from: appendedFull, items: appendedItems, isWorking: false)
            let appended = AssistantHistoryProjection.chat(rows: appendedRows)
            expect(Array(appendedRows.prefix(visible.count)).map(\.id) == visible.map(\.id),
                   "appending duplicate Chat text preserves existing row IDs")
            let appendedPrefix = appended.entries.prefix(projection.entries.count)
            expect(appendedPrefix.map(\.id) == projection.entries.map(\.id)
                    && appendedPrefix.map(\.title) == projection.entries.map(\.title)
                    && appended.entries.count == 3 && Set(appended.entries.map(\.id)).count == 3,
                   "appending duplicate Chat text preserves history anchors")
            expect(appended.entries.map(\.detail) == ["Same answer", "Additional result", nil],
                   "appending Chat content refreshes the latest turn preview")
            expect(projection.rowEntries.allSatisfy { appended.rowEntries[$0.key] == $0.value },
                   "appending Chat content preserves existing turn mappings")

            let labels = AssistantHistoryProjection.chat(rows: [
                .item(id: "empty-user", index: 0, .message(role: "user", content: "")),
                .item(id: "long-user", index: 1,
                      .message(role: "user", content: String(repeating: "界", count: 120) + "\nTail")),
            ])
            expect(labels.entries.map(\.title) == ["…", String(repeating: "界", count: 100)],
                   "Chat titles have an empty fallback and a 100-character limit")
        }

        // No WorkTask/runtime is needed: missing task metadata uses the card's text.
        // Repeat task A after task B so deduplication cannot depend on adjacency alone.
        do {
            typealias Message = AssistantWorkspaceStore.Message
            let messages: [Message] = [
                Message(role: "assistant", text: "Restored introduction"),
                Message(role: "user", text: "First request"),
                Message(role: "assistant", text: "Task A fallback\nDetails", taskID: "task-a"),
                Message(role: "assistant", text: "Task A answer"),
                Message(role: "assistant", text: "Updated A", taskID: "task-a"),
                Message(role: "user", text: "Second request"),
                Message(role: "assistant", text: "Task B fallback", taskID: "task-b"),
                Message(role: "user", text: "Follow up on A"),
                Message(role: "assistant", text: "Follow-up A", taskID: "task-a"),
                Message(role: "assistant", text: "Follow-up answer"),
                Message(role: "user", text: "Standalone request"),
                Message(role: "assistant", text: "Standalone answer"),
            ]
            let projection = AssistantHistoryProjection.work(messages: messages, tasks: [])
            let a = workID(messages[1]), b = workID(messages[5]), standalone = workID(messages[10])
            expect(AssistantHistoryProjection.workAnchor(messages[1].id) == a,
                   "Work anchors retain the message UUID protocol")
            expect(projection.entries == [
                AssistantHistoryEntry(id: a, title: "Task A fallback", detail: "Follow-up answer"),
                AssistantHistoryEntry(id: b, title: "Task B fallback", detail: "Task B fallback"),
                AssistantHistoryEntry(id: standalone, title: "Standalone request", detail: "Standalone answer"),
            ], "Work task nodes deduplicate with message-text title fallback",
                   "first cards replace their preceding user node; repeated cards do not create new nodes")
            let expectedGroups = [1: a, 2: a, 3: a, 4: a, 5: b, 6: b, 7: a, 8: a, 9: a,
                                  10: standalone, 11: standalone]
            let expectedRows = Dictionary(uniqueKeysWithValues: expectedGroups.map {
                (workID(messages[$0.key]), $0.value)
            })
            expect(projection.rowEntries == expectedRows,
                   "Work repeated task and follow-up rows map to the original task anchor",
                   "the nonadjacent follow-up user and answer belong to A, not B")
            let repeatProjection = AssistantHistoryProjection.work(messages: messages, tasks: [])
            expect(repeatProjection.entries == projection.entries
                    && repeatProjection.rowEntries == projection.rowEntries,
                   "reprojecting Work preserves anchors and mappings")
            let orphanTask = Message(role: "assistant", taskID: "orphan-task")
            let orphan = AssistantHistoryProjection.work(messages: [orphanTask], tasks: [])
            expect(orphan.entries == [AssistantHistoryEntry(id: workID(orphanTask), title: "…")]
                    && orphan.rowEntries == [workID(orphanTask): workID(orphanTask)],
                   "Work task without a preceding user or metadata anchors itself")
            let duplicateUsers = [Message(role: "user", text: "Same"), Message(role: "user", text: "Same")]
            let duplicateProjection = AssistantHistoryProjection.work(messages: duplicateUsers, tasks: [])
            expect(duplicateProjection.entries.map(\.id) == duplicateUsers.map(workID)
                    && Set(duplicateProjection.entries.map(\.id)).count == 2,
                   "Work standalone duplicate text remains distinct by UUID")
            let empty = AssistantHistoryProjection.work(messages: [], tasks: [])
            expect(empty.entries.isEmpty && empty.rowEntries.isEmpty, "empty Work projection")
        }

        do {
            let store = AssistantTranscriptNavigationStore()
            store.open("chat-a")
            expect(store.sessionID == "chat-a" && store.followsLatest && store.isAtBottom
                    && store.request?.sessionID == "chat-a" && store.request?.anchor == nil
                    && store.request?.animated == false,
                   "opening a session requests a nonanimated initial bottom")
            expect(store.activeEntryID == nil && store.highlightedID == nil,
                   "initial open has no stale selection or highlight")
            let initial = store.request
            store.contentChanged()
            expect(store.request == initial, "content changes preserve an in-flight initial request")
            finish(store)
            expect(store.request == nil, "matching completion consumes a request")
            store.contentChanged()
            expect(store.request != nil && store.request?.anchor == nil
                    && store.request?.animated == false && store.request?.id != initial?.id,
                   "new content while following requests bottom with a fresh identity")
        }

        do {
            let store = AssistantTranscriptNavigationStore()
            store.jump(to: "early-user", sessionID: "chat-a")
            let explicit = store.request
            store.open("chat-a")
            store.contentChanged()
            expect(explicit != nil && store.request == explicit && !store.followsLatest
                    && store.activeEntryID == "early-user" && store.highlightedID == "early-user",
                   "explicit anchor before appearance takes priority over initial bottom")
            store.open("work-b")
            let replacement = store.request
            expect(replacement != nil && replacement?.id != explicit?.id
                    && replacement?.sessionID == "work-b" && replacement?.anchor == nil
                    && store.followsLatest && store.activeEntryID == nil && store.highlightedID == nil,
                   "session switch replaces the old anchor request and selection")
            if let explicit { store.complete(explicit) }
            expect(store.request == replacement, "prior-session completion cannot consume current request")
            finish(store)
            store.jump(to: "work-user", sessionID: "work-b")
            let superseded = store.request
            store.jump(to: "work-user-2", sessionID: "work-b")
            let latest = store.request
            if let superseded { store.complete(superseded) }
            expect(latest != nil && store.request == latest && latest?.id != superseded?.id,
                   "superseded same-session completion cannot consume a newer request")
            store.clearHighlight("work-user")
            expect(store.highlightedID == "work-user-2", "old highlight expiry cannot clear a newer target")
            store.clearHighlight("work-user-2")
            expect(store.highlightedID == nil && store.request == latest,
                   "matching highlight expiry leaves navigation intact")
        }

        do {
            let store = AssistantTranscriptNavigationStore()
            store.open("chat-a")
            finish(store)
            store.jump(to: "older-user", sessionID: "chat-a")
            finish(store)
            store.open("chat-a")
            expect(store.followsLatest && store.request != nil && store.request?.anchor == nil
                    && store.request?.animated == false && store.highlightedID == nil,
                   "reopening the same identity after completed navigation requests bottom")
            let cancelled = store.request
            store.userDidScroll()
            expect(store.request == nil && !store.followsLatest && store.highlightedID == nil,
                   "user scrolling cancels a pending bottom request")
            if let cancelled { store.complete(cancelled) }
            store.contentChanged()
            expect(store.request == nil && !store.followsLatest,
                   "cancelled completion and new content respect manual reading")
            store.jump(to: "older-user", sessionID: "chat-a")
            let anchorRequest = store.request
            store.userDidScroll()
            if let anchorRequest { store.complete(anchorRequest) }
            expect(store.request == nil && !store.followsLatest && store.highlightedID == nil,
                   "user scrolling cancels explicit navigation and its highlight")
        }

        do {
            let store = AssistantTranscriptNavigationStore()
            store.open("chat-a")
            store.update(frame: frame(-400, 1_000), viewport: 600)
            finish(store)
            expect(store.isAtBottom && store.followsLatest, "settled initial geometry follows bottom")
            // A taller content frame also moves its origin upward on screen. That layout
            // change is not proof of user input and must continue following streamed text.
            store.update(frame: frame(-300, 1_200), viewport: 600)
            expect(!store.isAtBottom && store.followsLatest && store.request != nil
                    && store.request?.anchor == nil && store.request?.animated == false,
                   "content growth with a larger minY follows rather than simulating user scroll")
            store.update(frame: frame(-600, 1_200), viewport: 600)
            finish(store)
            store.update(frame: frame(-400, 1_200), viewport: 600)
            expect(!store.isAtBottom && !store.followsLatest && store.request == nil,
                   "moving toward older content at fixed height disables following")
            store.contentChanged()
            store.update(frame: frame(-400, 1_400), viewport: 600)
            expect(!store.followsLatest && store.request == nil,
                   "streaming and geometry growth preserve manual reading")
            store.jumpToLatest()
            expect(store.followsLatest && store.request != nil && store.request?.anchor == nil
                    && store.request?.animated == true && store.highlightedID == nil,
                   "return-to-bottom requests animated navigation and restores follow")
            store.update(frame: frame(-800, 1_400), viewport: 600)
            finish(store)
            store.contentChanged()
            expect(store.isAtBottom && store.followsLatest && store.request != nil
                    && store.request?.animated == false,
                   "content after return-to-bottom follows again")
            finish(store)
            store.userDidScroll()
            store.update(frame: frame(-800, 1_400), viewport: 600)
            expect(store.isAtBottom && store.followsLatest,
                   "manually reaching bottom also restores follow")
            store.update(frame: .zero, viewport: 600)
            store.update(frame: frame(0, 1_400), viewport: 0)
            expect(store.isAtBottom && store.followsLatest && store.request == nil,
                   "unmeasured geometry cannot overwrite settled navigation")
        }

        do {
            let entries = [AssistantHistoryEntry(id: "first", title: "First"),
                           AssistantHistoryEntry(id: "second", title: "Second"),
                           AssistantHistoryEntry(id: "third", title: "Third")]
            let store = AssistantTranscriptNavigationStore()
            store.open("chat-a")
            store.update(frame: .zero, viewport: 600)
            finish(store)
            store.userDidScroll()
            store.updateVisibleRows([
                "measured-row": AssistantHistoryRowFrame(entryID: "second", frame: frame(0, 300)),
            ], entries: entries)
            expect(store.activeEntryID == "second", "viewport measurement survives an unmeasured content frame")
            store.jumpToLatest(animated: false)
            store.update(frame: frame(-400, 1_000), viewport: 600)
            finish(store)
            store.updateVisibleRows([:], entries: entries)
            expect(store.activeEntryID == "third", "bottom selects the final history entry")
            store.updateVisibleRows([
                "earlier-task": AssistantHistoryRowFrame(entryID: "third", frame: frame(-200, 300)),
                "repeated-task": AssistantHistoryRowFrame(entryID: "first", frame: frame(100, 480)),
            ], entries: entries)
            expect(store.activeEntryID == "first", "bottom selects the final mapped row for repeated tasks")
            store.jump(to: "second", sessionID: "chat-a")
            store.updateVisibleRows([
                "old-bottom": AssistantHistoryRowFrame(entryID: "third", frame: frame(100, 480)),
            ], entries: entries)
            expect(store.activeEntryID == "second", "explicit anchor wins over old bottom geometry")
            finish(store)
            store.userDidScroll()
            store.update(frame: frame(-200, 1_000), viewport: 600)
            // The tall answer belongs to the second node even though that user's own
            // anchor is offscreen. Deliberately shuffle keys and use unequal row heights.
            store.updateVisibleRows([
                "a-later-user": AssistantHistoryRowFrame(entryID: "third", frame: frame(310, 80)),
                "z-tall-answer": AssistantHistoryRowFrame(entryID: "second", frame: frame(-120, 420)),
                "old-row": AssistantHistoryRowFrame(entryID: "first", frame: frame(-250, 290)),
                "below-viewport": AssistantHistoryRowFrame(entryID: "first", frame: frame(610, 100)),
            ], entries: entries)
            expect(store.activeEntryID == "second",
                   "actual visible answer frames choose selection rather than entry index or scroll fraction")
            store.updateVisibleRows([
                "ends-at-reading-line": AssistantHistoryRowFrame(entryID: "second", frame: frame(-100, 160)),
                "crosses-reading-line": AssistantHistoryRowFrame(entryID: "third", frame: frame(60, 250)),
            ], entries: entries)
            expect(store.activeEntryID == "third",
                   "rows ending at the reading line yield to the next visible row")
            store.jump(to: "first", sessionID: "chat-a")
            store.updateVisibleRows([
                "unsettled-row": AssistantHistoryRowFrame(entryID: "third", frame: frame(0, 300)),
            ], entries: entries)
            expect(store.activeEntryID == "first", "pending explicit anchor wins over unsettled row geometry")
            finish(store)
            store.updateVisibleRows([
                "settled-answer": AssistantHistoryRowFrame(entryID: "second", frame: frame(0, 300)),
            ], entries: entries)
            expect(store.activeEntryID == "second", "settled navigation resumes visible-row selection")
            store.updateVisibleRows([:], entries: [])
            expect(store.activeEntryID == nil, "empty history clears active selection")
            store.open("work-b")
            finish(store)
            store.userDidScroll()
            store.updateVisibleRows([
                "stale-row": AssistantHistoryRowFrame(entryID: "first", frame: frame(0, 300)),
            ], entries: entries)
            expect(store.activeEntryID == nil, "session switch invalidates prior viewport geometry")
        }

        return failures
    }
}
