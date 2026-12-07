import Foundation

/// Runs one app's AI check as a separate process, the way you would in Terminal.
final class CheckRunner: @unchecked Sendable {
    struct Outcome {
        var exitCode: Int32
        var output: String
        var seconds: Double
        var cancelled: Bool
        var timedOut: Bool
    }

    /// A check runs the app's real prompts, one request at a time behind other apps' requests:
    /// allow a long time before giving up.
    static let timeout: TimeInterval = 45 * 60

    private let lock = NSLock()
    private var process: Process?
    private var wasCancelled = false

    func cancel() {
        lock.lock(); wasCancelled = true; let p = process; lock.unlock()
        p?.terminate()
    }

    /// `onOutput` gets the output so far, at most a few times a second.
    func run(_ command: String, in folder: URL, outputFile: URL, environment: [String: String] = [:],
             onOutput: @escaping @Sendable (String) -> Void) async -> Outcome {
        let p = Process()
        // A login shell, so Homebrew's node, pnpm and python are on the PATH as in Terminal.
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", command]
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["NO_COLOR"] = "1"
        env["FORCE_COLOR"] = "0"
        env.merge(environment) { $1 }
        p.environment = env
        p.qualityOfService = .utility
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice

        FileManager.default.createFile(atPath: outputFile.path, contents: nil)
        let file = try? FileHandle(forWritingTo: outputFile)
        let buffer = OutputBuffer(onOutput: onOutput)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            file?.write(data)
            buffer.append(data)
        }

        let start = Date()
        let cancelledEarly = lock.withLock { process = p; return wasCancelled }
        if cancelledEarly {
            return Outcome(exitCode: -1, output: "", seconds: 0, cancelled: true, timedOut: false)
        }

        let timedOut = TimeoutFlag()
        let code: Int32 = await withCheckedContinuation { cont in
            p.terminationHandler = { proc in cont.resume(returning: proc.terminationStatus) }
            do {
                try p.run()
            } catch {
                buffer.append(Data("Couldn't start the check: \(error.localizedDescription)\n".utf8))
                p.terminationHandler = nil
                cont.resume(returning: -1)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout) {
                if p.isRunning { timedOut.set(); p.terminate() }
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty {
            file?.write(rest)
            buffer.append(rest)
        }
        try? file?.close()
        buffer.flush()

        let cancelled = lock.withLock { process = nil; return wasCancelled }
        return Outcome(exitCode: code, output: buffer.text, seconds: Date().timeIntervalSince(start),
                       cancelled: cancelled, timedOut: timedOut.value)
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// Collects output and passes it on, throttled.
private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var lastSent = Date.distantPast
    private let onOutput: @Sendable (String) -> Void

    init(onOutput: @escaping @Sendable (String) -> Void) { self.onOutput = onOutput }

    var text: String { lock.lock(); defer { lock.unlock() }; return Self.clean(data) }

    func append(_ d: Data) {
        lock.lock()
        data.append(d)
        let due = Date().timeIntervalSince(lastSent) > 0.25
        if due { lastSent = Date() }
        let snapshot = due ? Self.clean(data) : nil
        lock.unlock()
        if let snapshot { onOutput(snapshot) }
    }

    func flush() { onOutput(text) }

    /// Drops terminal colour codes some tools print anyway.
    static func clean(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }
}
