import Foundation
import AppKit
import SwiftUI
import MarkdownUI
import Observation

/// Spotlight-style quick chat: single-click the pet pops an input-only bar
/// centered on screen. The bar STAYS after submitting — follow-up questions
/// type straight in while the answer streams into the pet's speech bubble;
/// it closes ONLY on a blank-space click (bare desktop), Esc, or clicking
/// the pet again — clicks into any app's window leave it up. Runs on its own
/// BrainAgent — the rollout lands in the same session directory, so quick
/// chats show up in the chat window's session list and keep full context.
@MainActor
@Observable
final class QuickChat {
    static let shared = QuickChat()

    private(set) var brain = BrainAgent()
    /// A quick-chat turn is streaming/running.
    private(set) var active = false
    /// Whether the centered input bar is shown.
    private(set) var panelVisible = false
    /// Accumulated answer for the pet-bubble tail.
    private(set) var answerText = ""

    private let panelController = QuickChatPanelController()

    private init() {
        brain.onEvent = { [weak self] event in
            // Brain events can arrive from background executors.
            Task { @MainActor in
                self?.handle(event)
            }
        }
    }

    /// Toggle the input bar: click the pet again to dismiss.
    func toggleInput() {
        panelVisible ? hideInput() : showInput()
    }

    func showInput() {
        // Order matters for IME: activate + makeKey FIRST, then flip
        // panelVisible so the TextField's focus request flows through
        // onChange while the panel is already key and the app active.
        // The old order (focus flag first, onAppear focus during
        // buildPanel) asked IMK for a keyboard channel from a background
        // app — "error messaging the mach port for IMKCFRunLoopWakeUpReliable"
        // in the log, and dropped Chinese composition on first open.
        panelController.show()
        panelVisible = true
    }

    func hideInput() {
        panelVisible = false
        panelController.hide()
    }

    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Pre-flight: the old path submitted unconfigured requests and let the
        // SDK surface a raw error 8s later, with no path to fix it.
        if !AISettings.load().isConfigured {
            PetBus.shared.say(L("No AI provider configured yet — open Settings to add an API key or sign in."),
                              state: .talking, hideAfter: 0)
            WindowRouter.shared.showMain()
            NotificationCenter.default.post(name: .moppetNavigateSettings, object: nil)
            return
        }
        // Slash commands run locally (codex TUI parity) — output goes to the
        // pet bubble; UI-only ones point at the chat window. The bar stays:
        // only a blank-space click / Esc / pet-reclick close it.
        // slash 在 active 门之前：本地命令任何时刻都可用（原实现在门后，
        // 流式期间被静默吞掉）。
        if trimmed.hasPrefix("/") {
            let command = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
            Task { @MainActor in
                let result = await BrainSlash.run(trimmed, brain: brain)
                    ?? String(format: L("%@ is chat-window only — double-click the pet to open it"), command)
                PetBus.shared.say(result, state: .talking, hideAfter: 0)
            }
            return
        }
        // §并行入口：弹框空闲 → 本地流式问答（既有 UX）；弹框忙 → 不再静默
        // 丢弃，转投共享调度器的任务车道并行执行（结果落聊天窗任务行 +
        // PetBus 聚合公告）——两个入口的问题从此默认并行处理。
        if active {
            ChatSessionStore.shared.scheduler.submitTask(trimmed, images: [])
            PetBus.shared.say(L("Busy — routed to a parallel task; result lands in the chat window."),
                              state: .scanning, hideAfter: 4)
            return
        }
        // Pick up provider/model changes made anywhere (chat window, Settings)
        // since this agent was created.
        brain.refreshModel()
        // Bar stays open — the follow-up can be typed while this turn streams
        // (send() gates on `active`, so Return during a stream keeps the draft).
        answerText = ""
        active = true
        streamingTurnOpen = false
        // Pet poses busy, but the bubble stays silent until the answer: the
        // bubble shows RESULTS only, never tool calls or progress text.
        PetBus.shared.setState(.thinking)
        Task {
            await brain.submit(trimmed)
            active = false
        }
    }

    func stop() {
        guard active else { return }
        brain.cancel()
    }

    /// True from the first delta of a turn until the turn ends — brackets
    /// beginStreamingTurn/endStreamingTurn so the pet can keep a dismissed
    /// bubble closed for the whole turn (deltas AND final result).
    private var streamingTurnOpen = false

    private func handle(_ event: BrainEvent) {
        switch event {
        case .assistantMessageDelta(let delta):
            answerText += delta
            if !streamingTurnOpen {
                streamingTurnOpen = true
                PetBus.shared.beginStreamingTurn()
            }
            // Full text, never a tail slice — the bubble scrolls. Streaming
            // path: text-only update, a dismissed bubble stays dismissed.
            PetBus.shared.sayStreaming(answerText)
        case .toolStarted:
            // Result-only bubble: no "🔧 tool…" text. The pet still shows a
            // working pose so the turn doesn't look dead during long tool runs.
            PetBus.shared.setState(.cleaning)
        case .toolFinished:
            break
        case .turnCompleted(let output, let usage):
            let final = output ?? answerText
            answerText = final
            let tk = usage.map { " · \($0.totalTokens) tk" } ?? ""
            // Tokens are not an answer: appending the counter to an empty
            // turn left a bubble reading "· 812 tk" (or nothing at all).
            // Blank stays blank so the bus can show its hint instead.
            let empty = final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let body = empty ? "" : final + tk
            if streamingTurnOpen {
                streamingTurnOpen = false
                PetBus.shared.endStreamingTurn(final: body)
            } else {
                // Tools-only turn (no streamed text): present like before.
                PetBus.shared.say(body, state: empty ? .idle : .celebrating, hideAfter: 0)
            }
        case .error(let message):
            // An error with an empty description used to render a bare "✗"
            // bubble — useless. Fall back to an explicit hint.
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L("The model returned an error with no details.") : message
            answerText = "✗ \(detail)"
            if streamingTurnOpen {
                streamingTurnOpen = false
                // Errors break through a dismissed bubble: the user must
                // learn the turn failed even if they closed the stream.
                PetBus.shared.endStreamingTurn(final: "✗ \(detail)",
                                               finalState: .sad, breakThrough: true)
            } else {
                // Errors persist as well: the bubble is the only place the
                // quick bar reports failures, and it is replaced by the next
                // answer.
                PetBus.shared.say("✗ \(detail)", state: .sad, hideAfter: 0)
            }
        default:
            break
        }
    }

    /// The bubble is a small overlay — show only the tail of long answers
    /// (the full text stays in the chat window's rollout). Markdown markers
    /// are kept: the pet bubble renders them (MarkdownUI).
}

// MARK: - Centered input bar (AppKit host)

/// Borderless panel that can take keyboard focus without activating the app
/// (`canBecomeKey` is false by default for borderless panels — without the
/// override the TextField never receives keystrokes).
final class QuickChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    func centerOnScreen() {
        // Appear on the pet's display (the thing the user just clicked) —
        // NSScreen.main multi-screen resolves to the key window's screen,
        // which can be a different monitor from the pet.
        guard let screen = PetPanelController.shared.panelScreen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = frame.size
        setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY + visible.height * 0.18
        ))
    }
}

@MainActor
final class QuickChatPanelController {
    private var panel: QuickChatPanel?
    /// Blank-space-click dismissal: only a click on empty desktop (no
    /// on-screen content window under the cursor) closes the bar. Clicks
    /// inside any app's window — ours or others' — leave it up so the user
    /// can keep working with the bar docked. Esc / pet-reclick still close.
    private var globalMonitor: Any?

    func show() {
        if panel == nil { buildPanel() }
        guard let panel else { return }
        panel.centerOnScreen()
        installDismissMonitors()
        // Key events — and crucially the input-method server (IME): a key
        // window's text field that reaches IMK from a background app logs
        // "mach port for IMKCFRunLoopWakeUpReliable" errors and can drop
        // composition (Chinese input) — only reliably reach our windows when
        // Moppet is the ACTIVE app. No-op when we're already front.
        NSApp.activate(ignoringOtherApps: true)
        // Nonactivating + key: takes keystrokes without stealing app focus.
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        removeDismissMonitors()
        panel?.orderOut(nil)
    }

    private func buildPanel() {
        let panel = QuickChatPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above every normal/floating window of any app (the bar pops over
        // whatever the user is working in), below menus and popovers.
        panel.level = .statusBar
        // fullScreenAuxiliary: also show over OTHER apps' fullscreen spaces
        // (canJoinAllSpaces alone doesn't cross fullscreen boundaries).
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                     .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.contentView = NSHostingView(rootView: QuickChatInputView())
        self.panel = panel
    }

    private func removeDismissMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }

    private func installDismissMonitors() {
        guard globalMonitor == nil else { return }
        // Global monitor only: blank space lives on the desktop, which is
        // never our own window, so local events (our windows, the bar, the
        // pet) can't be blank-space clicks — they must not dismiss.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self else { return }
            if !Self.contentWindowUnderMouse() { self.hide() }
        }
    }

    /// True when an on-screen, normal-layer content window (any app) sits
    /// under the mouse — i.e. the user is about to click CONTENT, not the
    /// bare desktop. The desktop itself is excluded by `.excludeDesktopElements`,
    /// and the Dock / menu bar / our status-bar-level panel are filtered by
    /// the layer-0 check, so those all read as "blank" and dismiss.
    private static func contentWindowUnderMouse() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let primary = NSScreen.screens.first else { return true }
        // Cocoa (bottom-left origin, y up) → CoreGraphics (top-left, y down).
        let point = CGPoint(x: mouse.x, y: primary.frame.height - mouse.y)
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return true }   // unknown → keep the bar up
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0,
                               width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if frame.contains(point) { return true }
        }
        return false
    }
}

// MARK: - Input bar UI

struct QuickChatInputView: View {
    @State private var quick = QuickChat.shared
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            PetStickerAvatar(size: 26)
            // Single line on purpose: the host panel is a fixed 560×64 bar, so
            // a growing (axis: .vertical) field would wrap into clipped space
            // — long input scrolls horizontally, Spotlight-style.
            TextField(L("Ask me anything…"), text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Airi.neutral900)
                .focused($focused)
                .onSubmit { send() }
            CircleIconButton(icon: quick.active && draft.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
                ? "stop.fill" : "arrow.up.circle.fill",
                label: quick.active && draft.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty ? L("Stop") : L("Send")) {
                if quick.active && draft.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty {
                    quick.stop()
                } else {
                    send()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 560)
        // Same card recipe as SettingsCard — dynamic cardBackground adapts to
        // the system appearance (light frosted / dark translucent) and the
        // adaptive TextField text stays readable in both.
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(Airi.cardBackground)
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .strokeBorder(Airi.neutral200.opacity(0.6), lineWidth: 1)
        )
        .onExitCommand { quick.hideInput() }
        .onChange(of: quick.panelVisible) { _, visible in
            guard visible else { return }
            // Same rule as the chat composer: the field may only take focus
            // after the app is active and THIS panel is key, otherwise the
            // IME session starts in a background context (IMK/TSM log noise,
            // dropped first keystroke).
            TextFocus.whenReady({
                NSApp.isActive && NSApp.keyWindow is QuickChatPanel
            }) {
                focused = true
            }
        }
        // No onAppear focus: the panel is built BEFORE show() activates the
        // app — focusing here hits IMK from a background app (see showInput).
    }

    private func send() {
        // Busy no longer blocks sending: QuickChat.submit routes a draft typed
        // during a streaming turn to the parallel task lane. Only an empty
        // draft turns the trailing button into Stop.
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft = ""
        quick.submit(trimmed)
    }
}
