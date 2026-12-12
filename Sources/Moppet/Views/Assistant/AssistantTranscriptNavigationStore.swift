import Foundation
import Observation

struct AssistantHistoryEntry: Identifiable, Equatable {
    let id: String
    let title: String
    /// Short excerpt of the answer shown by the timeline hover preview.
    var detail: String?

    init(id: String, title: String, detail: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

struct AssistantHistoryProjection {
    let entries: [AssistantHistoryEntry]
    let rowEntries: [String: String]

    static func chat(rows: [AssistantTranscriptRow]) -> Self {
        var entries: [AssistantHistoryEntry] = []
        var rowEntries: [String: String] = [:]
        var current: String?
        var currentDetail: String?
        func finishCurrent() {
            guard let current, let last = entries.indices.last,
                  entries[last].id == current else { return }
            entries[last].detail = preview(currentDetail ?? "")
        }
        for row in rows {
            if case .item(_, .message("user", let text)) = row.content {
                finishCurrent()
                entries.append(.init(id: row.id, title: title(text, fallback: "…")))
                current = row.id
                currentDetail = nil
            } else if case .item(_, .message("assistant", let text)) = row.content,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // The final answer of the turn is the most useful preview.
                currentDetail = text
            }
            if let current { rowEntries[row.id] = current }
        }
        finishCurrent()
        return Self(entries: entries, rowEntries: rowEntries)
    }

    static func work(messages: [AssistantWorkspaceStore.Message],
                     tasks: [AssistantWorkspaceStore.WorkTask]) -> Self {
        let titles = Dictionary(tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let responses = Dictionary(tasks.map { ($0.id, $0.response) },
                                   uniquingKeysWith: { first, _ in first })
        var entries: [AssistantHistoryEntry] = []
        var rowEntries: [String: String] = [:]
        var details: [String: String] = [:]
        var taskAnchors: [String: String] = [:]
        var current: String?
        for (index, message) in messages.enumerated() {
            let anchor = workAnchor(message.id)
            if let taskID = message.taskID {
                if let existing = taskAnchors[taskID] {
                    current = existing
                } else {
                    let precedingUser = index > 0 && messages[index - 1].role == "user"
                        ? workAnchor(messages[index - 1].id) : nil
                    let target = precedingUser ?? anchor
                    let label = title(titles[taskID] ?? message.text, fallback: "…")
                    if let last = entries.last, last.id == target {
                        entries[entries.count - 1] = .init(id: target, title: label)
                    } else {
                        entries.append(.init(id: target, title: label))
                    }
                    taskAnchors[taskID] = target
                    current = target
                }
                // The task card's message text becomes the final response after
                // completion; prefer the task record when it is still available.
                let response = responses[taskID]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let fallback = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let current, let excerpt = preview(response.isEmpty ? fallback : response) {
                    details[current] = excerpt
                }
            } else if message.role == "user" {
                // A repeated task card is a follow-up to the same task.
                let nextTaskID = index + 1 < messages.count ? messages[index + 1].taskID : nil
                if let nextTaskID, let existing = taskAnchors[nextTaskID] {
                    current = existing
                } else {
                    entries.append(.init(id: anchor, title: title(message.text, fallback: "…")))
                    current = anchor
                }
            } else if message.role == "assistant", let current,
                      !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let excerpt = preview(message.text) { details[current] = excerpt }
            }
            if let current { rowEntries[anchor] = current }
        }
        let enriched = entries.map {
            AssistantHistoryEntry(id: $0.id, title: $0.title, detail: details[$0.id])
        }
        return Self(entries: enriched, rowEntries: rowEntries)
    }

    static func workAnchor(_ id: UUID) -> String { "work-message-\(id.uuidString)" }

    private static func title(_ text: String, fallback: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? fallback : String(line.prefix(100))
    }

    /// One-line preview: drop fences, collapse line breaks, and cap the length
    /// so a hover card never turns into a second transcript.
    private static func preview(_ text: String, limit: Int = 160) -> String? {
        let collapsed = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }
}

/// Presentation only: transcript, tasks, and session selection remain in their owning stores.
@MainActor @Observable
final class AssistantTranscriptNavigationStore {
    struct Request: Equatable {
        let id = UUID()
        let sessionID: String
        let anchor: String?
        let animated: Bool
    }

    private(set) var sessionID = ""
    private(set) var followsLatest = true
    private(set) var isAtBottom = true
    private(set) var activeEntryID: String?
    private(set) var highlightedID: String?
    private(set) var request: Request?
    @ObservationIgnored private var lastFrame: CGRect = .zero
    @ObservationIgnored private var viewportHeight: CGFloat = 0

    func open(_ sessionID: String) {
        // Explicit navigation may be requested before the destination view appears.
        if self.sessionID == sessionID, request?.anchor != nil { return }
        if self.sessionID != sessionID {
            self.sessionID = sessionID
            lastFrame = .zero
            viewportHeight = 0
            activeEntryID = nil
        }
        highlightedID = nil
        jumpToLatest(animated: false)
    }

    func jumpToLatest(animated: Bool = true) {
        followsLatest = true
        highlightedID = nil
        request = Request(sessionID: sessionID, anchor: nil, animated: animated)
    }

    func jump(to anchor: String, sessionID: String) {
        if self.sessionID != sessionID {
            lastFrame = .zero
            viewportHeight = 0
        }
        self.sessionID = sessionID
        followsLatest = false
        activeEntryID = anchor
        highlightedID = anchor
        request = Request(sessionID: sessionID, anchor: anchor, animated: true)
    }

    func userDidScroll() {
        request = nil
        followsLatest = false
        highlightedID = nil
    }

    func contentChanged() {
        guard followsLatest, request == nil else { return }
        request = Request(sessionID: sessionID, anchor: nil, animated: false)
    }

    func update(frame: CGRect, viewport: CGFloat) {
        guard viewport > 0 else { return }
        let viewportChanged = abs(viewport - viewportHeight) > 0.5
        viewportHeight = viewport
        guard frame != .zero else { return }
        let contentChanged = abs(frame.height - lastFrame.height) > 0.5 || viewportChanged
        let movedUp = frame.minY > lastFrame.minY + 1 && !contentChanged
        let hadFrame = lastFrame != .zero
        lastFrame = frame
        isAtBottom = frame.maxY <= viewport + 32
        guard request == nil else { return }
        if isAtBottom {
            followsLatest = true
        } else if hadFrame && movedUp {
            followsLatest = false
        }
        if contentChanged { self.contentChanged() }
    }

    func updateVisibleRows(_ rows: [String: AssistantHistoryRowFrame], entries: [AssistantHistoryEntry]) {
        guard !entries.isEmpty else { activeEntryID = nil; return }
        guard request?.anchor == nil, viewportHeight > 0 else { return }
        if isAtBottom && followsLatest {
            activeEntryID = rows.values.max { $0.frame.maxY < $1.frame.maxY }?.entryID ?? entries.last?.id
            return
        }
        let readingLine = min(60, viewportHeight / 4)
        let ordered = rows.values.filter { $0.frame.maxY > readingLine && $0.frame.minY < viewportHeight }
            .sorted { $0.frame.minY < $1.frame.minY }
        if let first = ordered.first { activeEntryID = first.entryID }
    }

    func complete(_ request: Request) {
        guard self.request?.id == request.id, request.sessionID == sessionID else { return }
        self.request = nil
    }

    func clearHighlight(_ id: String) {
        if highlightedID == id { highlightedID = nil }
    }
}

struct AssistantHistoryRowFrame: Equatable {
    let entryID: String
    let frame: CGRect
}
