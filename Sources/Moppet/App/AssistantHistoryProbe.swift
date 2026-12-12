#if DEBUG
import AppKit
import SwiftUI

/// Mounted, offline verification of the same scroll host used by Chat and Work.
@MainActor
enum AssistantHistoryProbe {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    static func run(outputPath: String) async -> Never {
        var report: [String] = []
        var succeeded = false
        do {
            let failures = AssistantHistoryNavigationSmoke.run()
            guard failures.isEmpty else { throw Failure(description: failures.joined(separator: "; ")) }
            report.append("PASS: history projection and navigation state checks")
            try await exercise(outputPath: outputPath, report: &report)
            report.append("ASSISTANT HISTORY PASS")
            succeeded = true
        } catch {
            report.append("FAIL: \(error)")
            report.append("ASSISTANT HISTORY FAIL")
        }
        let text = report.joined(separator: "\n") + "\n"
        print(text, terminator: "")
        do { try text.write(toFile: outputPath, atomically: true, encoding: .utf8) }
        catch { print("history probe report write failed: \(error)"); exit(1) }
        exit(succeeded ? 0 : 1)
    }

    static func renderPage(_ root: AnyView, outputPath: String, appearance: String,
                           width: CGFloat, height: CGFloat) async -> Never {
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: root)
        host.appearance = window.appearance
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        do {
            // Yield the main actor so the production scroll host's tasks can position the page.
            try await Task.sleep(nanoseconds: 2_400_000_000)
            var report: [String] = []
            try await requireEventually("production history opens at native bottom", report: &report) {
                atBottom(host)
            }
            host.layoutSubtreeIfNeeded()
            // The last lazy row can appear during this layout pass; allow its entrance to settle.
            try await Task.sleep(nanoseconds: 600_000_000)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw Failure(description: "missing production bitmap")
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw Failure(description: "missing production PNG")
            }
            try data.write(to: URL(fileURLWithPath: outputPath))
            print(report.joined(separator: "\n"))
            print("SCREENSHOT: \(outputPath)")
            exit(0)
        } catch {
            print("FAIL: production history render: \(error)")
            exit(1)
        }
    }

    private static func exercise(outputPath: String, report: inout [String]) async throws {
        let navigation = AssistantTranscriptNavigationStore()
        let fixture = FixtureState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: Fixture(state: fixture, navigation: navigation))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await requireEventually("long history opens at bottom", report: &report) {
            navigation.request == nil && navigation.isAtBottom && atBottom(host)
        }
        do {
            try await requireEventually("last timeline tick selected", report: &report) {
                navigation.activeEntryID == "entry-23"
            }
        } catch {
            report.append("STATE: initial active=\(navigation.activeEntryID ?? "nil") native=\(String(describing: transcriptScroll(host)?.contentView.bounds)) document=\(String(describing: transcriptScroll(host)?.documentView?.bounds))")
            try await capture(host, path: outputPath, suffix: "failed-initial", report: &report)
            throw error
        }
        navigation.jump(to: "entry-3", sessionID: fixture.sessionID)
        do {
            try await requireEventually("timeline navigation reaches historical content", report: &report) {
                navigation.request == nil && !navigation.isAtBottom && navigation.activeEntryID == "entry-3"
            }
        } catch {
            report.append("STATE: active=\(navigation.activeEntryID ?? "nil") bottom=\(navigation.isAtBottom) following=\(navigation.followsLatest) pending=\(navigation.request != nil) native=\(String(describing: transcriptScroll(host)?.contentView.bounds)) document=\(String(describing: transcriptScroll(host)?.documentView?.bounds))")
            try await capture(host, path: outputPath, suffix: "failed-jump", report: &report)
            throw error
        }
        try require(!atBottom(host), "native scroll position leaves bottom", report: &report)
        try await capture(host, path: outputPath, suffix: "history-light", report: &report)
        navigation.jumpToLatest()
        do {
            try await requireEventually("jump to latest reaches native bottom", report: &report) {
                navigation.request == nil && navigation.isAtBottom && atBottom(host)
            }
        } catch {
            report.append("STATE: jump latest bottom=\(navigation.isAtBottom) pending=\(navigation.request != nil) follow=\(navigation.followsLatest) native=\(String(describing: transcriptScroll(host)?.contentView.bounds)) document=\(String(describing: transcriptScroll(host)?.documentView?.bounds))")
            try await capture(host, path: outputPath, suffix: "failed-jump-latest", report: &report)
            throw error
        }
        // A second session has the same row count and must still reset its position.
        navigation.jump(to: "entry-2", sessionID: fixture.sessionID)
        try await requireEventually("second historical jump settles", report: &report) {
            navigation.request == nil && !navigation.isAtBottom
        }
        fixture.sessionID = "history-session-b"
        try await requireEventually("same-count session switch opens at bottom", report: &report) {
            navigation.sessionID == fixture.sessionID && navigation.request == nil && atBottom(host)
        }
        navigation.jump(to: "entry-4", sessionID: fixture.sessionID)
        try await requireEventually("manual reading target settles", report: &report) {
            navigation.request == nil && !navigation.isAtBottom
        }
        // The animated jump may still be settling when the request completes;
        // wait for the native offset to stop before measuring append stability.
        await waitForStableScroll(host)
        let oldY = transcriptScroll(host)?.contentView.bounds.minY ?? -1
        fixture.count += 1
        try await Task.sleep(nanoseconds: 600_000_000)
        let newY = transcriptScroll(host)?.contentView.bounds.minY ?? -2
        try require(!navigation.followsLatest && abs(newY - oldY) < 24,
                    "appended content preserves historical reading position", report: &report)
        navigation.jumpToLatest()
        try await requireEventually("latest restored after append", report: &report) {
            navigation.request == nil && atBottom(host)
        }
        fixture.count += 1
        try await requireEventually("new content follows while at bottom", report: &report) {
            navigation.request == nil && atBottom(host) && navigation.activeEntryID == "entry-25"
        }
        window.appearance = NSAppearance(named: .darkAqua)
        host.appearance = window.appearance
        host.setFrameSize(NSSize(width: 640, height: 620))
        window.setContentSize(NSSize(width: 640, height: 620))
        try await capture(host, path: outputPath, suffix: "latest-dark-narrow", report: &report)

        // Verify the eager Work-style content as well as Chat's lazy content.
        fixture.lazy = false
        fixture.sessionID = "history-work"
        try await requireEventually("Work-style history opens at bottom", report: &report) {
            navigation.sessionID == fixture.sessionID && navigation.request == nil && atBottom(host)
        }
        navigation.jump(to: "entry-6", sessionID: fixture.sessionID)
        try await requireEventually("Work-style timeline navigates history", report: &report) {
            navigation.request == nil && navigation.activeEntryID == "entry-6" && !atBottom(host)
        }
        try await capture(host, path: outputPath, suffix: "work-history-dark", report: &report)
    }

    private static func transcriptScroll(_ view: NSView) -> NSScrollView? {
        var scrolls: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView { scrolls.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(view)
        return scrolls.max { $0.bounds.width < $1.bounds.width }
    }

    private static func atBottom(_ view: NSView) -> Bool {
        guard let scroll = transcriptScroll(view), let document = scroll.documentView else { return false }
        return document.bounds.height - scroll.contentView.bounds.maxY < 40
    }

    private static func waitForStableScroll(_ view: NSView) async {
        guard let scroll = transcriptScroll(view) else { return }
        var last = scroll.contentView.bounds.minY
        var stable = 0
        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let y = scroll.contentView.bounds.minY
            if abs(y - last) < 0.5 { stable += 1 } else { stable = 0 }
            last = y
            if stable >= 4 { return }
        }
    }

    private static func requireEventually(_ name: String, report: inout [String],
                                          condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        try require(condition(), name, report: &report)
    }

    private static func require(_ value: Bool, _ name: String, report: inout [String]) throws {
        guard value else { throw Failure(description: name) }
        report.append("PASS: \(name)")
    }

    private static func capture(_ host: NSView, path: String, suffix: String,
                                report: inout [String]) async throws {
        try await Task.sleep(nanoseconds: 200_000_000)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw Failure(description: "missing bitmap")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure(description: "missing PNG")
        }
        let target = URL(fileURLWithPath: path).deletingPathExtension().path + "-\(suffix).png"
        try data.write(to: URL(fileURLWithPath: target))
        report.append("SCREENSHOT: \(target)")
    }

    @Observable final class FixtureState {
        var sessionID = "history-session-a"
        var count = 24
        var lazy = true
    }

    private struct Fixture: View {
        let state: FixtureState
        let navigation: AssistantTranscriptNavigationStore
        private var entries: [AssistantHistoryEntry] {
            (0..<state.count).map { .init(id: "entry-\($0)", title: "历史任务 \($0 + 1)：检查项目与验证结果") }
        }

        var body: some View {
            AssistantHistoryScrollView(sessionID: state.sessionID, coordinateSpace: "history-probe",
                bottomID: "history-bottom", entries: entries, navigation: navigation) { height in
                Group {
                    if state.lazy { LazyVStack(spacing: 16) { rows } }
                    else { VStack(spacing: 16) { rows } }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: max(0, height - 40), alignment: .top)
                .padding(20)
            }
            .background(PrototypeShell.canvas)
        }

        private var rows: some View {
            Group {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(entry.title).font(.headline)
                        Text("已完成检查，保留验证结果与后续任务。\n" + String(repeating: "这是一段用于验证长历史阅读位置的回复。", count: index % 3 + 1))
                            .font(.body)
                        if navigation.highlightedID == entry.id { Text("当前定位").foregroundStyle(Airi.primary) }
                    }
                    .frame(maxWidth: .infinity, minHeight: CGFloat(110 + (index % 4) * 40), alignment: .topLeading)
                    .padding(16)
                    .background(Airi.cardBackground, in: RoundedRectangle(cornerRadius: 12))
                    .id(entry.id)
                    .modifier(AssistantHistoryRowMarker(id: entry.id, entryID: entry.id,
                        coordinateSpace: "history-probe"))
                }
                Color.clear.frame(height: 1).id("history-bottom")
            }
        }
    }
}
#endif
