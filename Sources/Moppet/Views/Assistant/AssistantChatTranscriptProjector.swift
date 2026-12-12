import Foundation

/// Chat keeps results and required interactions without changing the stored transcript.
enum AssistantChatTranscriptProjector {
    static func rows(from rows: [AssistantTranscriptRow], items: [BrainResponseItem],
                     isWorking: Bool) -> [AssistantTranscriptRow] {
        let visibleMessages = messageVisibility(in: items, isWorking: isWorking).visible
        return rows.filter { row in
            guard case .item(let index, let item) = row.content else { return false }
            switch item {
            case .message:
                return visibleMessages.contains(index)
            case .imageItem, .taskResult:
                return true
            case .plan, .reasoning, .functionCall, .functionCallOutput:
                return false
            }
        }
    }

    static func cardOnlyMessageIndices(in items: [BrainResponseItem], isWorking: Bool) -> Set<Int> {
        messageVisibility(in: items, isWorking: isWorking).cardsOnly
    }

    private static func messageVisibility(in items: [BrainResponseItem], isWorking: Bool)
        -> (visible: Set<Int>, cardsOnly: Set<Int>) {
        var visible: Set<Int> = []
        var cardsOnly: Set<Int> = []
        var precedesToolCall = false
        var isActiveTurn = isWorking

        // Model rounds persist their prose immediately before their tool calls.
        // Walk the original items so hidden rows never renumber card callbacks.
        for index in items.indices.reversed() {
            switch items[index] {
            case .functionCall:
                precedesToolCall = true
            case .message(let role, let content):
                if role == "user" {
                    visible.insert(index)
                    isActiveTurn = false
                } else if role != "assistant" || (!precedesToolCall && !isActiveTurn) {
                    visible.insert(index)
                } else if A2UICardState.renderingMarkdown(content) != content {
                    visible.insert(index)
                    cardsOnly.insert(index)
                }
                precedesToolCall = false
            default:
                break
            }
        }
        return (visible, cardsOnly)
    }
}
