import AppKit

/// Text fields may only take focus once the app is ACTIVE and the window that
/// hosts them is KEY.
///
/// Focusing earlier makes AppKit open an input-method session from a
/// background context. macOS then logs, on behalf of this process:
///
///   error messaging the mach port for IMKCFRunLoopWakeUpReliable
///   TSM AdjustCapsLockLEDForKeyTransitionHandling - _ISSetPhysicalKeyboardCapsLockLED Inhibit
///
/// Both lines are diagnostics (nothing crashes), but they are also a reliable
/// signal that we focused too early — and in that state the first keystroke of
/// a Chinese composition can be swallowed, because the IME session was created
/// before the app owned the keyboard.
///
/// The old code used a fixed `DispatchQueue.main.async` hop, which is one run
/// loop too early whenever the window was opened while Moppet was in the
/// background (`openWindow` is asynchronous and activation lands after it).
/// This helper polls the real conditions instead of guessing a delay.
@MainActor
enum TextFocus {

    /// Requests that were dropped because foreground/key status changed
    /// between scheduling and delivery. Useful for the `--probe-imk` check.
    private(set) static var deferredCount = 0

    /// Latest request wins. Without this, a slow 3 s poll from an earlier
    /// `onAppear` could still fire long after a newer focus target appeared
    /// (or after the user switched apps), opening an IMK session in the
    /// background — exactly the two diagnostics above.
    private static var token: UInt64 = 0

    /// Calls `focus` as soon as `isReady()` is true, polling every 50ms for
    /// ~3s. Gives up silently after that: a user who switched away mid-open
    /// will click the field themselves, and stealing focus later would be
    /// worse than not focusing at all.
    ///
    /// Returns a cancellation closure so callers can retire a pending request
    /// when their window closes.
    @discardableResult
    static func whenReady(_ isReady: @escaping () -> Bool,
                          attempts: Int = 60,
                          _ focus: @escaping () -> Void) -> () -> Void {
        token &+= 1
        let mine = token
        let center = NotificationCenter.default
        var cancelled = false
        var observer: NSObjectProtocol?

        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            if let observer { center.removeObserver(observer) }
        }

        // Losing foreground invalidates every pending focus request: firing
        // after that point is what produces the IMK mach-port error.
        observer = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in cancel() }
        }

        func deliver() {
            guard !cancelled, mine == token, isReady() else {
                deferredCount += 1
                cancel()
                return
            }
            cancel()
            focus()
        }

        func attempt(_ remaining: Int) {
            guard !cancelled, mine == token else { cancel(); return }
            if isReady() {
                // One extra turn: AppKit installs the key window's responder
                // chain in the transaction that makes it key. Focusing in
                // that same transaction is "too early" for IMK even though
                // `isActive` and `isKeyWindow` already read true.
                DispatchQueue.main.async {
                    deliver()
                }
                return
            }
            guard remaining > 0 else { cancel(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                attempt(remaining - 1)
            }
        }

        attempt(attempts)
        return cancel
    }
}
