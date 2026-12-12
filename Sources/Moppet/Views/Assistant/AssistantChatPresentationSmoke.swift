import Foundation

/// Pure, offline Chat presentation regressions. The caller owns reporting and invocation.
enum AssistantChatPresentationSmoke {
    static func run(_ expect: (String, Bool, String) -> Void) {
        /// Assert the visible sequence separately from identity and payload preservation:
        /// recomputing rows after filtering would silently change duplicate IDs/card indices.
        @discardableResult
        func check(_ name: String, _ items: [BrainResponseItem], working: Bool = false,
                   visible expectedIndices: [Int]) -> [AssistantTranscriptRow] {
            let full = AssistantTranscriptProjector.rows(from: items)
            let visible = AssistantChatTranscriptProjector.rows(
                from: full, items: items, isWorking: working)
            let actualIndices = visible.compactMap { row -> Int? in
                guard case .item(let index, _) = row.content else { return nil }
                return index
            }
            expect("chat-presentation: \(name) visible rows",
                   actualIndices == expectedIndices && actualIndices.count == visible.count,
                   "expected item indices \(expectedIndices), got \(actualIndices) across \(visible.count) rows")
            let originals = full.filter { row in
                guard case .item(let index, _) = row.content else { return false }
                return expectedIndices.contains(index)
            }
            expect("chat-presentation: \(name) original IDs",
                   visible.map(\.id) == originals.map(\.id),
                   "filtering must preserve original row IDs, including duplicate occurrence suffixes")
            let payloadsIntact = visible.count == expectedIndices.count
                && zip(visible, expectedIndices).allSatisfy { row, expectedIndex in
                    guard case .item(let index, let item) = row.content,
                          index == expectedIndex, items.indices.contains(index) else { return false }
                    return item == items[index]
                }
            expect("chat-presentation: \(name) original payloads", payloadsIntact,
                   "every retained row must keep its original index and exact BrainResponseItem")
            return visible
        }

        func checkCardOnly(_ name: String, _ items: [BrainResponseItem], working: Bool = false,
                           expected: Set<Int>) {
            let actual = AssistantChatTranscriptProjector.cardOnlyMessageIndices(
                in: items, isWorking: working)
            expect("chat-presentation: \(name) card-only indices", actual == expected,
                   "expected \(expected.sorted()), got \(actual.sorted()); final-answer context must survive")
        }

        /// Read helper-emitted variable-backtick fences after production rendering
        /// supplies the block ordinals. Raw nested examples are never passed here.
        func renderedCardSources(_ extracted: String) -> [String] {
            let rendered = A2UICardState.renderingMarkdown(extracted)
            let pattern = #"(?m)^(`{3,})a2ui\n([\s\S]*?)^\1[ \t]*(?:\n|$)"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let text = rendered as NSString
            return regex.matches(in: rendered, range: NSRange(location: 0, length: text.length))
                .map { text.substring(with: $0.range(at: 2)) }
        }

        func withoutOrdinal(_ source: String) -> String {
            guard A2UICardState.blockIndex(in: source) != nil,
                  let newline = source.firstIndex(of: "\n") else { return source }
            return String(source[source.index(after: newline)...])
        }

        let plan: BrainResponseItem = .plan(steps: [
            BrainPlanStep(step: "Inspect fixture", status: "in_progress"),
        ])
        let image: BrainResponseItem = .imageItem(
            callID: "image-fixture", dataURL: "data:image/png;base64,c21va2U=")
        let task: BrainResponseItem = .taskResult(
            taskID: "task-fixture", title: "Fixture result", status: "success",
            summary: "Finished offline", usageTokens: 23)

        check("empty idle", [], visible: [])
        check("empty working", [], working: true, visible: [])

        let noTools: [BrainResponseItem] = [
            .message(role: "user", content: "Hello"),
            .reasoning(summary: "Consider the greeting"),
            plan,
            .message(role: "assistant", content: "Hello back"),
        ]
        check("no-tools answer", noTools, visible: [0, 3])
        check("no-tools active prose", noTools, working: true, visible: [0])

        let completed: [BrainResponseItem] = [
            .message(role: "user", content: "Inspect the fixture"),
            .message(role: "assistant", content: "I will inspect it now"),
            .functionCall(callID: "completed", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "completed", output: "fixture content"),
            .message(role: "assistant", content: "The fixture is valid"),
        ]
        check("completed tool round", completed, visible: [0, 4])

        let multipleRounds: [BrainResponseItem] = [
            .message(role: "user", content: "Inspect and verify"),
            .message(role: "assistant", content: "Inspecting"),
            .functionCall(callID: "round-1", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "round-1", output: "content"),
            .message(role: "assistant", content: "Verifying"),
            .reasoning(summary: "Need another tool"),
            plan,
            .functionCall(callID: "round-2", name: "verify", arguments: "{}"),
            .functionCallOutput(callID: "round-2", output: "verified"),
            .message(role: "assistant", content: "Both checks passed"),
        ]
        check("multiple tool rounds", multipleRounds, visible: [0, 9])

        let historicAndActive = completed + [
            BrainResponseItem.message(role: "user", content: "Next request"),
            .message(role: "assistant", content: "Current draft"),
            .functionCall(callID: "active", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "active", output: "current content"),
            .message(role: "assistant", content: "Current unfinished answer"),
        ]
        check("historic result during new active turn", historicAndActive,
              working: true, visible: [0, 4, 5])
        check("new turn completed", historicAndActive, visible: [0, 4, 5, 9])

        let repeated: [BrainResponseItem] = [
            .message(role: "user", content: "Same request"),
            .message(role: "assistant", content: "Same answer"),
            .functionCall(callID: "repeated", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "repeated", output: "done"),
            .message(role: "assistant", content: "Same answer"),
            .message(role: "user", content: "Same request"),
            .message(role: "assistant", content: "Same answer"),
        ]
        check("identical text is filtered by position", repeated, visible: [0, 4, 5, 6])
        check("identical active text keeps historic result", repeated,
              working: true, visible: [0, 4, 5])

        let incomplete: [BrainResponseItem] = [
            .message(role: "user", content: "Read an unavailable fixture"),
            .message(role: "assistant", content: "Reading now"),
            .reasoning(summary: "Waiting for tool"),
            .functionCall(callID: "incomplete", name: "read_file", arguments: "{}"),
        ]
        check("incomplete tool round while idle", incomplete, visible: [0])
        check("incomplete tool round while active", incomplete, working: true, visible: [0])
        let errored = incomplete + [
            BrainResponseItem.functionCallOutput(callID: "incomplete", output: "error: unavailable"),
        ]
        check("error tool round without final answer", errored, visible: [0])
        check("error tool round with final answer", errored + [
            .message(role: "assistant", content: "The fixture could not be read"),
        ], visible: [0, 5])
        check("interrupted historical round stays hidden", incomplete + [
            .message(role: "user", content: "Try another request"),
            .message(role: "assistant", content: "Working on the new request"),
        ], working: true, visible: [0, 4])

        let gaps: [BrainResponseItem] = [
            .message(role: "user", content: "Inspect attachments"),
            .message(role: "assistant", content: "About to inspect"),
            .reasoning(summary: "Choose a tool"),
            plan,
            image,
            task,
            .functionCall(callID: "gaps", name: "inspect", arguments: "{}"),
            .functionCallOutput(callID: "gaps", output: "done"),
            .message(role: "assistant", content: "Inspection result"),
        ]
        check("tool lookahead crosses nonmessage artifacts", gaps, visible: [0, 4, 5, 8])
        check("active turn preserves image and task results", gaps,
              working: true, visible: [0, 4, 5])

        let cardSource = "card \"Choose\"\n  button primary \"Continue\" -> proceed"
        let card = "Choose an action:\n```a2ui\n\(cardSource)\n```\nKeep this trailing text."
        let cardRounds: [BrainResponseItem] = [
            .message(role: "user", content: "Offer a choice"),
            .message(role: "assistant", content: card),
            .functionCall(callID: "card-1", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "card-1", output: "first result"),
            .message(role: "assistant", content: "Checking another detail"),
            .functionCall(callID: "card-2", name: "verify", arguments: "{}"),
            .functionCallOutput(callID: "card-2", output: "second result"),
            .message(role: "assistant", content: "Final result"),
        ]
        check("real fenced card in intermediate tool round", cardRounds, visible: [0, 1, 7])
        check("real fenced card during active turn", cardRounds, working: true, visible: [0, 1])

        let duplicateCards: [BrainResponseItem] = [
            .message(role: "user", content: "Offer repeated choices"),
            .message(role: "assistant", content: card),
            .functionCall(callID: "duplicate-card-1", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "duplicate-card-1", output: "first"),
            .message(role: "assistant", content: card),
            .functionCall(callID: "duplicate-card-2", name: "verify", arguments: "{}"),
            .functionCallOutput(callID: "duplicate-card-2", output: "second"),
            .message(role: "assistant", content: "Done"),
        ]
        check("identical cards in multiple active rounds", duplicateCards,
              working: true, visible: [0, 1, 4])

        let nestedExample = "````markdown\n```a2ui\n\(cardSource)\n```\n````"
        let exampleRound: [BrainResponseItem] = [
            .message(role: "user", content: "Explain card syntax"),
            .message(role: "assistant", content: nestedExample),
            .functionCall(callID: "example", name: "read_file", arguments: "{}"),
            .functionCallOutput(callID: "example", output: "docs"),
            .message(role: "assistant", content: "Syntax explained"),
        ]
        check("nested fenced example is not an interactive exception", exampleRound, visible: [0, 4])
        check("nested fenced example hidden during active turn", [
            .message(role: "user", content: "Explain card syntax"),
            .message(role: "assistant", content: nestedExample),
        ], working: true, visible: [0])
        check("nested example remains a completed no-tools answer", [
            .message(role: "user", content: "Explain card syntax"),
            .message(role: "assistant", content: nestedExample),
        ], visible: [0, 1])

        checkCardOnly("empty", [], expected: [])
        checkCardOnly("plain no-tools answer", noTools, expected: [])
        checkCardOnly("plain working answer", noTools, working: true, expected: [])
        checkCardOnly("intermediate mixed card idle", cardRounds, expected: [1])
        checkCardOnly("intermediate mixed card working", cardRounds, working: true, expected: [1])
        checkCardOnly("duplicate mixed cards working", duplicateCards, working: true, expected: [1, 4])
        checkCardOnly("nested example", exampleRound, working: true, expected: [])

        let finalCardItems: [BrainResponseItem] = [
            .message(role: "user", content: "Return the result with a choice"),
            .message(role: "assistant", content: card),
        ]
        check("completed no-tools mixed card", finalCardItems, visible: [0, 1])
        checkCardOnly("completed no-tools card retains context", finalCardItems, expected: [])
        checkCardOnly("active no-tools card hides process prose", finalCardItems,
                      working: true, expected: [1])
        checkCardOnly("historic final card retains context while new turn works", finalCardItems + [
            .message(role: "user", content: "New request"),
            .message(role: "assistant", content: "Current process prose"),
        ], working: true, expected: [])
        checkCardOnly("final card after tools retains context", Array(completed.dropLast()) + [
            .message(role: "assistant", content: card),
        ], expected: [])

        let extractedSingle = A2UICardState.cardsOnlyMarkdown(card)
        let singleSources = renderedCardSources(extractedSingle)
        expect("chat-presentation: card-only display removes outside prose",
               !extractedSingle.contains("Choose an action:")
                && !extractedSingle.contains("Keep this trailing text."),
               "intermediate card rendering must omit both leading and trailing process prose")
        expect("chat-presentation: single extracted card source unchanged",
               singleSources.map(withoutOrdinal) == [cardSource + "\n"]
                && singleSources.compactMap { A2UICardState.blockIndex(in: $0) } == [0],
               "display extraction must retain one real card with its exact DSL source and ordinal")
        expect("chat-presentation: nested example extracts no cards",
               A2UICardState.cardsOnlyMarkdown(nestedExample).isEmpty,
               "a card fence inside an outer Markdown fence is an example, not an interaction")
        expect("chat-presentation: plain prose extracts no cards",
               A2UICardState.cardsOnlyMarkdown("Working without a card").isEmpty,
               "process prose alone must never become extracted card content")
        expect("chat-presentation: empty card extraction", A2UICardState.cardsOnlyMarkdown("").isEmpty,
               "empty input must have no display cards")

        // A real card may contain backtick-only lines when its original fence uses
        // tildes. A hard-coded triple-backtick wrapper would truncate this source.
        let backtickSource = "card \"Backticks\"\n```\n````\n  button \"Next\" -> next"
        let fencedBackticks = "~~~a2ui\n\(backtickSource)\n~~~"
        let extractionInput = "Leading process prose\n" + nestedExample
            + "\n```swift\nlet ordinary = true\n```\n" + card
            + "\nBetween-card process prose\n" + fencedBackticks + "\nTrailing process prose"
        let extractedMultiple = A2UICardState.cardsOnlyMarkdown(extractionInput)
        let multipleSources = renderedCardSources(extractedMultiple)
        let originalMultipleSources = [
            "# moppet-card-index: 0\n" + cardSource + "\n",
            "# moppet-card-index: 1\n" + backtickSource + "\n",
        ]
        expect("chat-presentation: extraction keeps real block count and order",
               originalMultipleSources.count == 2 && multipleSources.count == 2
                && multipleSources.map(withoutOrdinal) == [cardSource + "\n", backtickSource + "\n"],
               "nested examples and ordinary code must be excluded; real cards retain order and exact inner sources")
        expect("chat-presentation: extraction keeps original real-card ordinals",
               multipleSources.compactMap { A2UICardState.blockIndex(in: $0) } == [0, 1]
                && multipleSources == originalMultipleSources,
               "the renderer must see the same card source/ordinal pairs after extraction")
        expect("chat-presentation: extraction removes all noncard context",
               !extractedMultiple.contains("process prose") && !extractedMultiple.contains("let ordinary")
                && !extractedMultiple.contains("````markdown") && !extractedMultiple.contains("Choose an action:")
                && !extractedMultiple.contains("Keep this trailing text."),
               "only real fenced cards belong in an intermediate mixed-message display")

        // Use the source actually emitted from extracted rendering, but target the
        // original full content. This mirrors the durable callback's source guard.
        let unselectedSecondSource = multipleSources.count == 2 ? multipleSources[1] : ""
        let callbackChoice = A2UICardSelection(action: "next", label: "Next")
        let callbackSelected = A2UICardState.selecting(
            in: extractionInput, blockIndex: 1, expectedSource: unselectedSecondSource,
            selection: callbackChoice)
        expect("chat-presentation: extracted block 1 can select original full message",
               callbackSelected != nil,
               "source from the extracted rendered second card must pass original-message block 1 validation")
        let callbackSources = callbackSelected.map {
            renderedCardSources(A2UICardState.cardsOnlyMarkdown($0))
        } ?? []
        expect("chat-presentation: extracted callback selects only original block 1",
               callbackSources.count == 2
                && A2UICardState.selection(in: callbackSources[0]) == nil
                && A2UICardState.selection(in: callbackSources[1]) == callbackChoice,
               "the original first card stays unselected and the original second card records the choice")
        expect("chat-presentation: callback retains full original context",
               callbackSelected?.contains("Leading process prose") == true
                && callbackSelected?.contains(nestedExample) == true
                && callbackSelected?.contains("Trailing process prose") == true,
               "display extraction must not replace the stored full message used for durable selection")

        // Select block 1 of two identical cards, then retain the exact stored message.
        // Presentation must never substitute renderingMarkdown's injected block indices.
        let choice = A2UICardSelection(action: "proceed", label: "Continue")
        let doubled = card + "\n" + card
        let selected = A2UICardState.selecting(
            in: doubled, blockIndex: 1, expectedSource: cardSource, selection: choice)
        expect("chat-presentation: selected fixture is valid", selected != nil,
               "the second real card must accept a durable selection marker")
        if let selected {
            let selectedItems: [BrainResponseItem] = [
                .message(role: "user", content: "Keep my choice"),
                .message(role: "assistant", content: "Hidden preamble"),
                .functionCall(callID: "selected-before", name: "read_file", arguments: "{}"),
                .functionCallOutput(callID: "selected-before", output: "first"),
                .message(role: "assistant", content: selected),
                .functionCall(callID: "selected-after", name: "verify", arguments: "{}"),
            ]
            checkCardOnly("selected mixed card working", selectedItems, working: true, expected: [4])
            let extractedSelected = renderedCardSources(A2UICardState.cardsOnlyMarkdown(selected))
            expect("chat-presentation: selected extraction preserves exact sources and ordinals",
                   extractedSelected.count == 2 && extractedSelected == renderedCardSources(selected)
                    && extractedSelected.compactMap { A2UICardState.blockIndex(in: $0) } == [0, 1]
                    && A2UICardState.selection(in: extractedSelected[0]) == nil
                    && A2UICardState.selection(in: extractedSelected[1]) == choice,
                   "card extraction must retain every source byte, including only block 1's saved selection")
            let selectedRows = check("selected card callback source", selectedItems,
                                     working: true, visible: [0, 4])
            let retainedContent = selectedRows.compactMap { row -> String? in
                guard case .item(4, .message("assistant", let content)) = row.content else { return nil }
                return content
            }.first
            expect("chat-presentation: selected card metadata intact",
                   retainedContent == selected
                    && retainedContent.flatMap { A2UICardState.selection(in: $0) } == choice,
                   "the callback must receive item 4 with its exact selected source and block order")
        } else {
            // Keep the assertion count fixed even if fixture construction regresses.
            expect("chat-presentation: selected mixed card working card-only indices", false, "invalid selected fixture")
            expect("chat-presentation: selected extraction preserves exact sources and ordinals", false, "invalid selected fixture")
            expect("chat-presentation: selected card callback source visible rows", false, "invalid selected fixture")
            expect("chat-presentation: selected card callback source original IDs", false, "invalid selected fixture")
            expect("chat-presentation: selected card callback source original payloads", false, "invalid selected fixture")
            expect("chat-presentation: selected card metadata intact", false, "invalid selected fixture")
        }

        // Chat filtering must not change the shared full projection used by Work.
        let fullBefore = AssistantTranscriptProjector.rows(from: gaps)
        _ = AssistantChatTranscriptProjector.rows(from: fullBefore, items: gaps, isWorking: true)
        let fullAfter = AssistantTranscriptProjector.rows(from: gaps)
        expect("chat-presentation: Work retains activity", fullAfter.contains { row in
            if case .activity = row.content { return true }
            return false
        }, "the shared projector must still produce activity groups")
        expect("chat-presentation: Work retains plan and intermediate prose", [1, 3].allSatisfy { expectedIndex in
            fullAfter.contains { row in
                guard case .item(let index, let item) = row.content else { return false }
                return index == expectedIndex && item == gaps[expectedIndex]
            }
        }, "Work must retain the original preamble and plan omitted by Chat")
        expect("chat-presentation: full projection IDs unchanged",
               fullBefore.map(\.id) == fullAfter.map(\.id),
               "projecting Chat must not affect subsequent full projection identities")
    }
}
