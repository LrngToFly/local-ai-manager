import Darwin
import Foundation

/// Runs one app's AI check as a separate process, the way you would in Terminal.
///
/// The check runs in its own process group, so Stop and the time limit reach everything it started
/// (`pnpm` starts `node`, which may start more), not only the shell. Stopping only the shell would leave
/// the real check running, still using Ollama and holding the output pipe open.
final class CheckRunner: @unchecked Sendable {
    struct Outcome {
        var exitCode: Int32
        var output: String
        var seconds: Double
        var cancelled: Bool
        var timedOut: Bool
        /// The check exited but left processes running; they were stopped.
        var leftovers = false
    }

    /// A check runs the app's real prompts, one request at a time behind other apps' requests:
    /// allow a long time before giving up.
    static let timeout: TimeInterval = 45 * 60
    /// How long a stopped check gets to finish up before it is killed.
    static let grace: TimeInterval = 5

    private let lock = NSLock()
    private var pid: pid_t = 0
    private var exited = false
    private var wasCancelled = false

    func cancel() {
        lock.lock(); wasCancelled = true; lock.unlock()
        stopGroup()
    }

    /// SIGTERM to the whole group, then SIGKILL if anything is still there after a few seconds.
    private func stopGroup() {
        lock.lock(); let p = pid; lock.unlock()
        guard p > 0 else { return }
        kill(-p, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.grace) {
            if kill(-p, 0) == 0 { kill(-p, SIGKILL) }
        }
    }

    /// `onOutput` gets the output so far (its end, at most a few times a second).
    func run(_ command: String, in folder: URL, outputFile: URL, environment: [String: String] = [:],
             background: Bool = false, onOutput: @escaping @Sendable (String) -> Void) async -> Outcome {
        if lock.withLock({ wasCancelled }) {
            return Outcome(exitCode: -1, output: "", seconds: 0, cancelled: true, timedOut: false)
        }
        FileManager.default.createFile(atPath: outputFile.path, contents: nil)
        let file = try? FileHandle(forWritingTo: outputFile)
        let buffer = OutputBuffer(onOutput: onOutput)

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else {
            return Outcome(exitCode: -1, output: "Couldn't start the check: no pipe.", seconds: 0, cancelled: false, timedOut: false)
        }
        let (readFD, writeFD) = (fds[0], fds[1])

        // A login shell, so Homebrew's node, pnpm and python are on the PATH as in Terminal.
        var env = ProcessInfo.processInfo.environment
        env["NO_COLOR"] = "1"
        env["FORCE_COLOR"] = "0"
        env.merge(environment) { $1 }
        let start = Date()
        let spawned = Self.spawn(["/bin/zsh", "-l", "-c", command], env: env, folder: folder.path,
                                 output: writeFD, background: background)
        close(writeFD)
        guard case .success(let child) = spawned else {
            close(readFD)
            if case .failure(let why) = spawned { buffer.append(Data("Couldn't start the check: \(why)\n".utf8)) }
            try? file?.close()
            return Outcome(exitCode: -1, output: buffer.text, seconds: 0, cancelled: false, timedOut: false)
        }
        lock.withLock { pid = child }
        if lock.withLock({ wasCancelled }) { stopGroup() }

        // Read until the pipe closes (everything in the group has let go of it).
        let reader = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
        let eof = DispatchSemaphore(value: 0)
        reader.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; eof.signal(); return }
            file?.write(data)
            buffer.append(data)
        }

        let timedOut = TimeoutFlag()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, !self.lock.withLock({ self.exited }) else { return }
            timedOut.set()
            self.stopGroup()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout, execute: timer)

        let status: Int32 = await withCheckedContinuation { cont in
            Thread.detachNewThread {
                var s: Int32 = 0
                while waitpid(child, &s, 0) == -1 && errno == EINTR {}
                cont.resume(returning: s)
            }
        }
        timer.cancel()
        lock.withLock { exited = true }

        // Something the check started may still hold the pipe. Give it a moment, then stop it.
        let leftovers: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                if eof.wait(timeout: .now() + 2) == .success { cont.resume(returning: false); return }
                kill(-child, SIGTERM)
                if eof.wait(timeout: .now() + Self.grace) == .timedOut {
                    kill(-child, SIGKILL)
                    _ = eof.wait(timeout: .now() + 2)
                }
                cont.resume(returning: true)
            }
        }
        reader.readabilityHandler = nil
        if leftovers {
            let note = Data("\n[Local AI Manager] The check left processes running; they were stopped.\n".utf8)
            file?.write(note)
            buffer.append(note)
        }
        try? file?.close()
        buffer.flush()

        let cancelled = lock.withLock { pid = 0; return wasCancelled }
        return Outcome(exitCode: Self.exitCode(status), output: buffer.text, seconds: Date().timeIntervalSince(start),
                       cancelled: cancelled, timedOut: timedOut.value, leftovers: leftovers)
    }

    /// The exit code from a `waitpid` status; 128 + the signal for a process that was killed, as shells report it.
    static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    private static func spawn(_ argv: [String], env: [String: String], folder: String, output: Int32,
                              background: Bool) -> Result<pid_t, SpawnError> {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Its own process group (pgid = its pid), and no file descriptors of ours but the three below.
        // Signals as a fresh process has them: the thread this runs on may block some (SIGTERM included),
        // and a check that inherited that couldn't be stopped politely.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                              POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attr, 0)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        posix_spawnattr_set_qos_class_np(&attr, background ? QOS_CLASS_BACKGROUND : QOS_CLASS_UTILITY)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        posix_spawn_file_actions_adddup2(&actions, output, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, argv[0], &actions, &attr, cArgs, cEnv)
        return rc == 0 ? .success(child) : .failure(SpawnError(String(cString: strerror(rc))))
    }

    struct SpawnError: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.withLock { flag = true } }
    var value: Bool { lock.withLock { flag } }
}

/// Collects output and passes it on, throttled. Complete lines are cleaned once, as they arrive,
/// so a long check doesn't get slower as its output grows.
final class OutputBuffer: @unchecked Sendable {
    /// How much of the end of the output is passed on while the check runs (the panel shows less).
    static let liveTail = 16_000

    private let lock = NSLock()
    private var pending = Data()
    private var cleaned = ""
    private var lastSent = Date.distantPast
    private let onOutput: @Sendable (String) -> Void

    init(onOutput: @escaping @Sendable (String) -> Void) { self.onOutput = onOutput }

    var text: String { lock.withLock { cleaned + Self.clean(pending) } }

    func append(_ d: Data) {
        lock.lock()
        pending.append(d)
        // Clean up to the last newline: a colour code or a UTF-8 character never spans lines.
        if let nl = pending.lastIndex(of: 0x0A) {
            let complete = pending[pending.startIndex...nl]
            cleaned += Self.clean(Data(complete))
            pending = Data(pending[pending.index(after: nl)...])
        }
        let due = Date().timeIntervalSince(lastSent) > 0.25
        if due { lastSent = Date() }
        let snapshot = due ? String((cleaned + Self.clean(pending)).suffix(Self.liveTail)) : nil
        lock.unlock()
        if let snapshot { onOutput(snapshot) }
    }

    func flush() { onOutput(String(text.suffix(Self.liveTail))) }

    /// Drops terminal colour codes some tools print anyway.
    static func clean(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }
}
