import AppKit
import Pet

/// Mate-Engine-style desktop locomotion. The avatar animation lives in the
/// MatePet module; moving the NSPanel is a host concern, so this controller
/// stays in the app target.
///
/// The pet walks for a few seconds every 20–45 s while it is idle. Walking
/// stops on any pointer interaction, when the panel is hidden, or when the
/// user turns Wander off. Speed is deliberately slow (≈42 pt/s): a desktop pet
/// crossing the screen while the user works is a nuisance, not a feature.
///
/// PERF: the old implementation kept a 30 Hz Timer running forever just to
/// compare `now >= nextWalkAt` (a 20–44 s deadline). That woke the main run
/// loop 30 times a second even when the pet never moved — including while
/// the chat page was streaming. Now the next walk is a one-shot scheduled
/// task, and the 30 Hz ticker exists only during the 2.6–5.2 s walk itself.
@MainActor
final class MatePetWander {

    static let shared = MatePetWander()

    private var ticker: Timer?
    private var nextWalkWork: DispatchWorkItem?
    private var walking = false
    private var direction: CGFloat = 1
    private var walkEndsAt = Date.distantPast
    private var nextWalkAt = Date().addingTimeInterval(24)
    private var lastInteraction = Date.distantPast
    private var lastTick = Date()
    private let speed: CGFloat = 42

    private init() {}

    /// Starts or stops the schedule according to the persisted preference.
    /// Safe to call repeatedly (panel show, settings toggle, page ready).
    func refresh() {
        guard MatePetSettings.wander else { disable(); return }
        if nextWalkWork == nil, !walking { scheduleNext() }
    }

    func noteInteraction() {
        lastInteraction = Date()
        stopWalking()
        scheduleNext()
    }

    /// Panel hidden: stop moving and cancel both timers entirely.
    func suspend() {
        disable()
    }

    private func disable() {
        stopWalking()
        ticker?.invalidate()
        ticker = nil
        nextWalkWork?.cancel()
        nextWalkWork = nil
    }

    func stopWalking() {
        guard walking else { return }
        walking = false
        walkEndsAt = .distantPast
        stopTicker()
        PetPanelController.shared.setPetWalking(0)
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func scheduleNext(delay: TimeInterval? = nil) {
        nextWalkWork?.cancel()
        let wait = delay ?? TimeInterval.random(in: 20...44)
        nextWalkAt = Date().addingTimeInterval(wait)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.walkTimerFired() }
        }
        nextWalkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// One-shot deadline reached: begin a walk if the user is idle, otherwise
    /// try again shortly. No polling in between.
    private func walkTimerFired() {
        nextWalkWork = nil
        guard MatePetSettings.wander else { return }
        guard let panel = PetPanelController.shared.petPanel, panel.isVisible else {
            scheduleNext(delay: 5)
            return
        }
        // Do not start walking while the user is actively interacting, or
        // within 8 seconds of any click; the pet must never fight the hand.
        guard NSEvent.pressedMouseButtons == 0,
              Date().timeIntervalSince(lastInteraction) > 8,
              PetBus.shared.state == .idle,
              !QuickChat.shared.panelVisible else {
            scheduleNext(delay: 5)
            return
        }
        guard let screen = panel.screen ?? NSScreen.main else {
            scheduleNext(delay: 5)
            return
        }
        let visible = screen.visibleFrame
        var frame = panel.frame
        // Prefer a direction with room; reverse at the edge instead of
        // pressing into it.
        direction = Bool.random() ? 1 : -1
        if direction < 0 && frame.minX < visible.minX + 70 { direction = 1 }
        if direction > 0 && frame.maxX > visible.maxX - 70 { direction = -1 }

        frame.origin.y = min(max(frame.origin.y, visible.minY + 6),
                             visible.maxY - frame.height - 6)
        panel.setFrameOrigin(frame.origin)

        walking = true
        walkEndsAt = Date().addingTimeInterval(TimeInterval.random(in: 2.6...5.2))
        lastTick = Date()
        PetPanelController.shared.setPetWalking(direction > 0 ? 1 : -1)
        startTicker()
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// Runs only while walking; moves the panel by the elapsed time.
    private func tick() {
        guard MatePetSettings.wander else { disable(); return }
        guard walking else { stopTicker(); return }
        guard let panel = PetPanelController.shared.petPanel, panel.isVisible else {
            stopWalking()
            scheduleNext(delay: 5)
            return
        }

        let now = Date()
        if now >= walkEndsAt {
            stopWalking()
            scheduleNext()
            return
        }
        let dt = min(0.12, max(0.001, now.timeIntervalSince(lastTick)))
        lastTick = now
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = panel.frame
        let nextX = frame.origin.x + direction * speed * CGFloat(dt)
        let minX = visible.minX + 6
        let maxX = visible.maxX - frame.width - 6
        if nextX < minX || nextX > maxX {
            stopWalking()
            scheduleNext()
            return
        }
        frame.origin.x = min(max(nextX, minX), maxX)
        panel.setFrameOrigin(frame.origin)
    }
}
