import Foundation
import Darwin

/// Resumable exec sessions — Swift port of codex `unified_exec`
/// (`exec_command` + `write_stdin`): start a command, yield after a grace
/// period while it keeps running, then poll or feed stdin by session id.
/// Unlike codex there is no PTY (this is a chat-UI agent, not a terminal):
/// stdout and stderr are interleaved into one buffer, and `chars` written
/// via write_stdin go to the process stdin verbatim (send "\n" for Enter).
///
/// Process/output state is lock-guarded. Stdin has its own serialization
/// lock so a backpressured write cannot delay termination.
final class BrainExecSession: @unchecked Sendable {

    struct Snapshot: Equatable {
        let id: String
        let command: String
        let running: Bool
        let exitCode: Int32?
        /// Total output bytes produced so far (across reads).
        let totalBytes: Int
    }

    let id: String
    let command: String
    private let process: Process
    private let stdinHandle: FileHandle
    private let stdinWriteLock = NSLock()
    private let lock = NSLock()
    private var stdinClosing = false
    private let outputEOFGroup = DispatchGroup()
    private var outputEOF = false
    private var terminationStatus: Int32?
    private var terminationWaiters: [CheckedContinuation<Int32, Never>] = []
    private var pendingOutput = ""
    private var totalBytes = 0
    /// Soft cap on retained-but-unread output — a chatty process must not
    /// grow the buffer without bound between polls.
    private static let bufferCap = 1 << 20

    /// Buffered-UTF8 safety: stdout arrives in arbitrary byte chunks; hold
    /// back trailing partial sequences so multi-byte characters never split.
    private var carry = Data()

    init?(id: String, command: String, cwd: String, mode: BrainSandboxMode,
          workspaceRoot: String, networkAccess: Bool, writableRoots: [String]) {
        self.id = id
        self.command = command
        process = BrainSandbox.makeProcess(
            command: command, cwd: cwd, mode: mode, workspaceRoot: workspaceRoot,
            networkAccess: networkAccess, writableRoots: writableRoots)
        let stdinPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = outPipe
        process.standardError = outPipe   // merged stream (no PTY)
        stdinHandle = stdinPipe.fileHandleForWriting
        outputEOFGroup.enter()
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                self?.markOutputEOF()
                return
            }
            self?.append(chunk)
        }
        // Install before run: Process may exit immediately. If the handler runs
        // before the first waiter arrives, the locked terminal status below
        // still makes the async wait return without a lost wakeup.
        process.terminationHandler = { [weak self] process in
            self?.markTerminated(process.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            markOutputEOF()
            return nil
        }
    }

    /// Waits for direct-process termination without observing Swift task
    /// cancellation, then waits briefly for buffered output to reach EOF.
    /// The EOF grace is only an output-capture bound: a descendant may inherit
    /// the pipe, so EOF is not evidence that the process tree has terminated.
    func waitForTerminationAndOutput() async {
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            lock.lock()
            if let terminationStatus {
                lock.unlock()
                continuation.resume(returning: terminationStatus)
                return
            }
            if !process.isRunning {
                let status = process.terminationStatus
                terminationStatus = status
                let waiters = terminationWaiters
                terminationWaiters.removeAll()
                lock.unlock()
                continuation.resume(returning: status)
                waiters.forEach { $0.resume(returning: status) }
                return
            }
            terminationWaiters.append(continuation)
            lock.unlock()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async { [outputEOFGroup] in
                _ = outputEOFGroup.wait(timeout: .now() + 0.5)
                continuation.resume()
            }
        }
    }

    private func markTerminated(_ status: Int32) {
        lock.lock()
        guard terminationStatus == nil else {
            lock.unlock()
            return
        }
        terminationStatus = status
        stdinClosing = true
        let waiters = terminationWaiters
        terminationWaiters.removeAll()
        lock.unlock()
        closeStdin()
        waiters.forEach { $0.resume(returning: status) }
    }

    private func markOutputEOF() {
        lock.lock()
        guard !outputEOF else {
            lock.unlock()
            return
        }
        outputEOF = true
        lock.unlock()
        outputEOFGroup.leave()
    }

    private func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        var data = carry + chunk
        carry = Data()
        // Hold back at most a 3-byte trailing partial UTF-8 sequence. If the
        // data still doesn't decode, a genuinely invalid byte (binary output,
        // progress bars) sits in the middle — buffer it used to wedge the
        // stream forever (every later chunk re-failed); replace instead.
        var heldBack = 0
        while !data.isEmpty, String(data: data, encoding: .utf8) == nil, heldBack < 3 {
            carry = Data(data.suffix(1)) + carry
            data = Data(data.dropLast(1))
            heldBack += 1
        }
        if String(data: data, encoding: .utf8) != nil {
            pendingOutput += String(data: data, encoding: .utf8) ?? ""
        } else {
            pendingOutput += String(decoding: data, as: UTF8.self)
            carry = Data()   // the held-back bytes were part of the junk run
        }
        totalBytes += chunk.count
        if pendingOutput.utf8.count > Self.bufferCap {
            // Byte-budget trim — same unit as the check above: keep the last
            // ≤ bufferCap UTF-8 bytes, walking the cut forward to the next
            // scalar boundary so the tail stays valid UTF-8.
            let view = pendingOutput.utf8
            var cut = view.index(view.endIndex, offsetBy: -Self.bufferCap)
            while cut < view.endIndex, view[cut] & 0xC0 == 0x80 {
                cut = view.index(after: cut)
            }
            pendingOutput = String(decoding: view[cut...], as: UTF8.self)
        }
    }

    /// Waits up to `seconds` for the process to exit. Returns the exit code,
    /// or nil if it is still running. Cancellation-aware: a cancelled turn
    /// stops polling instead of spinning to the deadline.
    func wait(seconds: TimeInterval) async -> Int32? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if Task.isCancelled { break }
            if let code = exitCodeNow() { return code }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return exitCodeNow()
    }

    private func exitCodeNow() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return process.isRunning ? nil : process.terminationStatus
    }

    /// Consumes and returns output produced since the last drain.
    func drainOutput() -> String {
        lock.lock()
        defer { lock.unlock() }
        let out = pendingOutput
        pendingOutput = ""
        return out
    }

    /// Writes `chars` to the process stdin (empty = poll only).
    func write(_ chars: String) {
        guard !chars.isEmpty else { return }
        stdinWriteLock.lock()
        defer { stdinWriteLock.unlock() }
        guard lock.withLock({ !stdinClosing && process.isRunning }) else { return }
        let fd = stdinHandle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return }
        // Serialize writers without holding the lifecycle lock. Nonblocking
        // writes plus bounded polling also let closure interrupt a full pipe
        // even if another process inherited the child's read end.
        Data(chars.utf8).withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                guard lock.withLock({ !stdinClosing && process.isRunning }) else { return }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return
                }
                guard descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0 else { return }
                let count = Darwin.write(fd, base.advanced(by: offset), min(16 * 1024, bytes.count - offset))
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EAGAIN || errno == EINTR {
                    continue
                } else {
                    return   // Includes the dead-child race; SIGPIPE is ignored by the app.
                }
            }
        }
    }

    private func closeStdin() {
        stdinWriteLock.withLock { try? stdinHandle.close() }
    }

    func terminate() {
        let (running, pid) = lock.withLock {
            stdinClosing = true
            return (process.isRunning, process.processIdentifier)
        }
        // Never wait for a writer here. It observes stdinClosing within one
        // poll round; closing under its own lock prevents descriptor reuse.
        DispatchQueue.global(qos: .utility).async { self.closeStdin() }
        guard running else { return }
        process.terminate()
        // SIGTERM-ignoring direct children must not outlive the session limit.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.process.isRunning else { return }
            kill(pid, SIGKILL)
        }
    }

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(id: id, command: command,
                        running: process.isRunning,
                        exitCode: process.isRunning ? nil : process.terminationStatus,
                        totalBytes: totalBytes)
    }
}

/// Per-agent registry of live exec sessions — the counterpart of codex's
/// exec session map. Sessions survive across turns (background terminals),
/// die with the agent, and are listable/stoppable (/ps, /stop).
final class BrainExecSessionRegistry: @unchecked Sendable {

    private let lock = NSLock()
    private var sessions: [String: BrainExecSession] = [:]
    private var shutdownStarted = false
    private var inFlightStarts = 0
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    /// Hard lifetime cap per session, mirroring codex
    /// background_terminal_max_timeout (default 300s).
    static let maxLifetime: TimeInterval = 300

    @discardableResult
    func start(command: String, cwd: String, mode: BrainSandboxMode,
               workspaceRoot: String, networkAccess: Bool,
               writableRoots: [String]) -> BrainExecSession? {
        lock.lock()
        guard !shutdownStarted else {
            lock.unlock()
            return nil
        }
        inFlightStarts += 1
        lock.unlock()

        let id = UUID().uuidString.prefix(8).lowercased().description
        let session = BrainExecSession(
            id: id, command: command, cwd: cwd, mode: mode,
            workspaceRoot: workspaceRoot, networkAccess: networkAccess,
            writableRoots: writableRoots)

        lock.lock()
        if let session { sessions[id] = session }
        inFlightStarts -= 1
        let waiters = inFlightStarts == 0 ? startWaiters : []
        if inFlightStarts == 0 { startWaiters.removeAll() }
        let shouldStop = session != nil && shutdownStarted
        lock.unlock()
        waiters.forEach { $0.resume() }

        guard let session else { return nil }
        if shouldStop { session.terminate() }
        // Lifetime cap: reap quietly when the budget runs out.
        Task.detached { [weak session] in
            try? await Task.sleep(nanoseconds: UInt64(Self.maxLifetime * 1_000_000_000))
            session?.terminate()
        }
        return session
    }

    /// Prevents any new starts while preserving legacy synchronous stop
    /// behavior for non-Work callers. Starts reserved before this gate closes
    /// still register, are terminated if necessary, and remain drainable.
    func beginShutdown() {
        lock.lock()
        shutdownStarted = true
        let targets = Array(sessions.values)
        lock.unlock()
        targets.forEach { $0.terminate() }
    }

    /// Seals this registry, terminates every registered direct child, and waits
    /// for all starts reserved before the seal before draining the final set.
    /// A launch whose Process.run completes after the seal is registered, killed
    /// and included in this wait. This does not signal descendants as a tree.
    func stopExecSessionsAndWait() async {
        beginShutdown()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if inFlightStarts == 0 {
                lock.unlock()
                continuation.resume()
            } else {
                startWaiters.append(continuation)
                lock.unlock()
            }
        }
        let targets = lock.withLock { Array(sessions.values) }
        targets.forEach { $0.terminate() }
        await withTaskGroup(of: Void.self) { group in
            for session in targets {
                group.addTask { await session.waitForTerminationAndOutput() }
            }
        }
    }

    func session(id: String) -> BrainExecSession? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    func list() -> [BrainExecSession.Snapshot] {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values.map(\.snapshot).sorted { $0.id < $1.id }
    }

    /// Stops sessions by id, or every running one when id is nil.
    /// Returns the ids actually terminated.
    @discardableResult
    func stop(id: String? = nil) -> [String] {
        lock.lock()
        let targets = id.map { [$0] } ?? sessions.keys.sorted()
        let stopped = sessions.filter { targets.contains($0.key) }.map(\.value)
        lock.unlock()
        stopped.forEach { $0.terminate() }
        return stopped.map(\.id)
    }

    func stopAll() {
        stop(id: nil)
    }
}
