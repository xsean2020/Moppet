import SwiftUI
import AppKit

struct AssistantHistoryTimeline: View {
    let entries: [AssistantHistoryEntry]
    let selection: String?
    let onSelect: (AssistantHistoryEntry) -> Void
    @State private var hoveredID: String?
    @State private var tickFrames: [String: CGRect] = [:]

    /// The tick painted as current: the hovered entry while the pointer is on
    /// the rail, otherwise the scroll-derived reading position. Hovering walks
    /// the dark tick with the mouse; leaving the rail restores the selection.
    private var activeID: String? {
        if let hoveredID, entries.contains(where: { $0.id == hoveredID }) { return hoveredID }
        return selection
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    ticks
                        // Center the strip when the history is shorter than the
                        // rail; longer histories still scroll from the top.
                        .frame(minHeight: geometry.size.height, alignment: .center)
                }
                .coordinateSpace(name: "history-timeline-rail")
                .onPreferenceChange(AssistantTimelineTickFrameKey.self) { tickFrames = $0 }
                .scrollIndicators(.hidden)
                .onChange(of: selection, initial: true) { _, value in
                    if let value { reader.scrollTo("history-tick-\(value)", anchor: .center) }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let entry = entries.first(where: { $0.id == hoveredID }),
               let frame = tickFrames[entry.id] {
                AssistantHistoryPreview(entry: entry)
                    .offset(x: 28, y: frame.minY - 6)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredID)
        .zIndex(1)
        .frame(width: 26)
        // The rail must not drive the HStack height from its tick count;
        // otherwise appending history changes the transcript viewport.
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(PrototypeShell.text("Conversation timeline", "会话时间轴")))
    }

    private var ticks: some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                Button {
                    hoveredID = nil
                    onSelect(entry)
                } label: {
                    Capsule()
                        .fill(entry.id == activeID
                              ? PrototypeShell.ink : Airi.neutral400.opacity(0.55))
                        .frame(width: tickWidth(for: index),
                               height: entry.id == activeID ? 3 : 2)
                        .frame(width: 24, height: 9)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id("history-tick-\(entry.id)")
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: AssistantTimelineTickFrameKey.self,
                            value: [entry.id: geometry.frame(in: .named("history-timeline-rail"))])
                    }
                }
                .onHover { hovering in
                    if hovering { hoveredID = entry.id }
                    else if hoveredID == entry.id { hoveredID = nil }
                }
                .accessibilityLabel(Text(helpText(for: entry, index: index)))
                .accessibilityAddTraits(entry.id == selection ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        // Selection changes keep the slow crest wave; the hover walk from tick
        // to tick is quicker so the dark mark tracks the pointer.
        .animation(.easeInOut(duration: 0.28), value: selection)
        .animation(.easeOut(duration: 0.12), value: hoveredID)
        .padding(.vertical, 4)
    }

    /// The help tag mirrors the visual preview for screen readers.
    private func helpText(for entry: AssistantHistoryEntry, index: Int) -> String {
        var text = "\(index + 1). \(entry.title)"
        if let detail = entry.detail, !detail.isEmpty {
            text += "\n\n\(detail)"
        }
        return text
    }

    /// Sine crest centered on the active entry: nearby ticks fall away in a
    /// wave, and the whole profile animates when the reading position (or the
    /// hovered tick) changes. Dense rows keep the rail compact; the crest is
    /// only a few points wide.
    private func tickWidth(for index: Int) -> CGFloat {
        guard let active = entries.firstIndex(where: { $0.id == activeID }) else { return 7 }
        let distance = Double(index - active)
        let envelope = max(0, cos(min(1, abs(distance) / 5) * .pi / 2))
        let wave = 0.5 + 0.5 * cos(distance * .pi / 2)
        return max(6, 7 + 5 * envelope * wave)
    }
}

private struct AssistantTimelineTickFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

/// Hover card for a timeline tick: the request and the answer excerpt.
private struct AssistantHistoryPreview: View {
    let entry: AssistantHistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.title)
                .font(Airi.captionFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(width: 280, alignment: .leading)
        .background(PrototypeShell.chrome,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Airi.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

struct AssistantJumpToLatestButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Airi.primary)
                .frame(width: 34, height: 34)
                .background(Airi.cardBackground, in: Circle())
                .overlay(Circle().strokeBorder(Airi.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .help(L("Back to bottom"))
        .accessibilityLabel(Text(L("Back to bottom")))
    }
}

struct AssistantHistoryScrollView<Content: View>: View {
    let sessionID: String
    let coordinateSpace: String
    let bottomID: String
    let entries: [AssistantHistoryEntry]
    let navigation: AssistantTranscriptNavigationStore
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var viewportHeight: CGFloat = 0
    @State private var contentFrame: CGRect = .zero
    @State private var visibleRows: [String: AssistantHistoryRowFrame] = [:]

    var body: some View {
        HStack(spacing: 0) {
            if !entries.isEmpty {
                AssistantHistoryTimeline(entries: entries, selection: navigation.activeEntryID) { entry in
                    navigation.jump(to: entry.id, sessionID: sessionID)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    content(viewportHeight)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(coordinateSpace))
                        } action: { frame in
                            contentFrame = frame
                            navigation.update(frame: frame, viewport: viewportHeight)
                            navigation.updateVisibleRows(visibleRows, entries: entries)
                        }
                        .background(AssistantScrollInteractionObserver {
                            guard navigation.sessionID == sessionID else { return }
                            navigation.userDidScroll()
                        })
                }
                .coordinateSpace(name: coordinateSpace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    viewportHeight = height
                    navigation.update(frame: contentFrame, viewport: height)
                    navigation.updateVisibleRows(visibleRows, entries: entries)
                }
                .onPreferenceChange(AssistantHistoryRowPreferenceKey.self) { rows in
                    visibleRows = rows
                    navigation.updateVisibleRows(rows, entries: entries)
                }
                .overlay(alignment: .bottom) {
                    if !navigation.isAtBottom {
                        AssistantJumpToLatestButton { navigation.jumpToLatest() }
                            .padding(.bottom, 12)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .onAppear {
                    navigation.open(sessionID)
                    navigation.update(frame: contentFrame, viewport: viewportHeight)
                }
                .onChange(of: sessionID) { _, value in
                    visibleRows = [:]
                    navigation.open(value)
                    navigation.update(frame: contentFrame, viewport: viewportHeight)
                }
                .onChange(of: entries) { _, _ in navigation.contentChanged() }
                .task(id: navigation.request?.id) {
                    guard let request = navigation.request, request.sessionID == sessionID else { return }
                    // Layout and restored LazyVStack rows settle over several passes.
                    for delay in [30, 100, 220, 450, 800] as [UInt64] {
                        do { try await Task.sleep(nanoseconds: delay * 1_000_000) }
                        catch { return }
                        guard navigation.request?.id == request.id,
                              navigation.sessionID == sessionID else { return }
                        let anchor: UnitPoint = request.anchor == nil ? .bottom : .top
                        if request.animated {
                            withAnimation(Airi.controlAnimation) {
                                proxy.scrollTo(request.anchor ?? bottomID, anchor: anchor)
                            }
                        } else {
                            proxy.scrollTo(request.anchor ?? bottomID, anchor: anchor)
                        }
                    }
                    navigation.complete(request)
                    // Lazy rows can realize after the last retry and grow the
                    // content below the viewport; re-evaluate the settled frame
                    // so a follow-up request can close the remaining gap.
                    navigation.update(frame: contentFrame, viewport: viewportHeight)
                    navigation.updateVisibleRows(visibleRows, entries: entries)
                }
                .task(id: navigation.highlightedID) {
                    guard let id = navigation.highlightedID else { return }
                    do { try await Task.sleep(nanoseconds: 1_800_000_000) }
                    catch { return }
                    withAnimation(.easeOut(duration: 0.3)) { navigation.clearHighlight(id) }
                }
            }
        }
    }
}

struct AssistantHistoryRowMarker: ViewModifier {
    let id: String
    let entryID: String?
    let coordinateSpace: String

    func body(content: Content) -> some View {
        content.background {
            if let entryID {
                GeometryReader { geometry in
                    Color.clear.preference(key: AssistantHistoryRowPreferenceKey.self,
                        value: [id: AssistantHistoryRowFrame(entryID: entryID,
                            frame: geometry.frame(in: .named(coordinateSpace)))])
                }
            }
        }
    }
}

private struct AssistantHistoryRowPreferenceKey: PreferenceKey {
    static var defaultValue: [String: AssistantHistoryRowFrame] = [:]
    static func reduce(value: inout [String: AssistantHistoryRowFrame],
                       nextValue: () -> [String: AssistantHistoryRowFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

/// Observe real user input without treating programmatic scrollTo calls as manual navigation.
private struct AssistantScrollInteractionObserver: NSViewRepresentable {
    let onInteraction: () -> Void

    func makeNSView(context: Context) -> InteractionView {
        let view = InteractionView()
        view.onInteraction = onInteraction
        return view
    }

    func updateNSView(_ nsView: InteractionView, context: Context) {
        nsView.onInteraction = onInteraction
    }

    final class InteractionView: NSView {
        var onInteraction: (() -> Void)?
        private var eventMonitor: Any?
        private var scrollObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.installObservers() }
        }

        private func installObservers() {
            guard eventMonitor == nil, let scrollView = enclosingScrollView else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .keyDown]) {
                [weak self, weak scrollView] event in
                guard let self, let scrollView, event.window === scrollView.window else { return event }
                if event.type == .keyDown {
                    // Page up/down, home/end and arrows can scroll a focused transcript.
                    guard [UInt16(115), 116, 119, 121, 123, 124, 125, 126].contains(event.keyCode),
                          let responder = scrollView.window?.firstResponder as? NSView,
                          responder.isDescendant(of: scrollView) else { return event }
                } else {
                    let point = scrollView.convert(event.locationInWindow, from: nil)
                    guard scrollView.bounds.contains(point) else { return event }
                }
                self.onInteraction?()
                return event
            }
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main
            ) { [weak self] _ in self?.onInteraction?() }
        }

        private func removeObservers() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            eventMonitor = nil
            scrollObserver = nil
        }

        deinit { removeObservers() }
    }
}
