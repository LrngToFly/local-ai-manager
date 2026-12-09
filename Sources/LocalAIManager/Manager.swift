import Foundation
import UserNotifications

/// Something the manager is doing now. Only one at a time: Ollama answers one request at a time
/// on this Mac, so checks run one after another.
struct Job: Equatable {
    var title: String
    var detail: String = ""
    var fraction: Double?
    var output: String = ""
    var canCancel = false
}

/// An app's test status, worked out from the history.
enum TestStatus: Equatable {
    case never
    case running
    case done(HistoryEvent, staleBecause: String?)
}

@MainActor
final class Manager: ObservableObject {
    @Published private(set) var reachable = false
    @Published private(set) var ollamaVersion: String?
    @Published private(set) var latestOllama: String?
    @Published private(set) var models: [InstalledModel] = []
    @Published private(set) var loaded: [LoadedModel] = []
    @Published private(set) var apps: [RegisteredApp] = []
    @Published private(set) var registryError: String?
    @Published private(set) var history: [HistoryEvent] = []
    @Published private(set) var remote: [String: RemoteStatus] = [:]
    @Published private(set) var lastUpdateCheck: Date?
    @Published private(set) var checkingUpdates = false
    @Published private(set) var job: Job?
    @Published private(set) var runningAppId: String?
    @Published var message: String?
    /// Usage recording that's on, per app id, with the number of requests recorded so far.
    @Published private(set) var recordings: [String: (capture: Capture, count: Int)] = [:]
    @Published private(set) var usageSummaries: [UsageSummary] = []
    /// Tokens per day from recordings still running, per app id (they join the summaries when recording ends).
    @Published private(set) var liveDaily: [String: [DailyUsage]] = [:]
    @Published private(set) var memoryPressure = MemoryPressure.Level.normal
    @Published private(set) var swapUsed: Int64?

    private var runner: CheckRunner?
    private var cancelRequested = false
    private var started = false

    static let backupSuffix = "-prev"

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        Task { await refresh() }
        Task { await checkForUpdates(notify: true) }
        // Local status every 20 seconds (cheap: it only reads Ollama's lists).
        Task {
            while true {
                try? await Task.sleep(for: .seconds(20))
                await refresh()
            }
        }
        // ollama.com and Homebrew every 6 hours.
        Task {
            while true {
                try? await Task.sleep(for: .seconds(6 * 3600))
                await checkForUpdates(notify: true)
            }
        }
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    // MARK: Reading the state

    func refresh() async {
        let (registry, error) = Registry.load()
        apps = registry.apps
        registryError = error
        history = History.load()
        refreshUsage()
        memoryPressure = MemoryPressure.level()
        swapUsed = SystemStats.swapUsed()
        do {
            let version = try await Ollama.version()
            let tags = try await Ollama.tags()
            let ps = (try? await Ollama.ps()) ?? []
            reachable = true
            ollamaVersion = version
            models = tags
            loaded = ps
            // While the manager itself changes models, it logs the change itself.
            if job == nil { noticeChanges() }
        } catch {
            reachable = false
            loaded = []
        }
    }

    /// The model versions and Ollama version the log last recorded.
    private func knownState() -> (models: [String: String], ollama: String?) {
        var known: [String: String] = [:]
        var ollama: String?
        for e in history {
            switch e.kind {
            case .firstSeen, .modelAdded, .modelChanged, .rolledBack, .backupMade:
                if let m = e.model, let to = e.to { known[m] = to }
            case .modelRemoved, .backupRemoved:
                if let m = e.model { known[m] = nil }
            case .ollamaChanged:
                ollama = e.to
            case .updateFailed, .test, .modelChosen, .usageRecording:
                break
            }
        }
        return (known, ollama)
    }

    /// Logs anything that changed since the log last saw it, including changes made outside
    /// the manager (an `ollama pull` in Terminal, a `brew upgrade ollama`).
    private func noticeChanges() {
        let firstRun = history.isEmpty
        let (known, knownOllama) = knownState()
        var events: [HistoryEvent] = []
        if let v = ollamaVersion, v != knownOllama {
            events.append(HistoryEvent(kind: .ollamaChanged, from: knownOllama, to: v,
                                       by: knownOllama == nil ? "first seen" : "outside"))
        }
        for m in models {
            let short = m.shortDigest
            if let before = known[m.name] {
                if before != short {
                    events.append(HistoryEvent(kind: .modelChanged, model: m.name, from: before, to: short, by: "outside"))
                }
            } else {
                events.append(HistoryEvent(kind: firstRun ? .firstSeen : .modelAdded, model: m.name, to: short,
                                           by: firstRun ? "first seen" : "outside"))
            }
        }
        for name in known.keys.sorted() where !models.contains(where: { $0.name == name }) {
            events.append(HistoryEvent(kind: Self.isBackup(name) ? .backupRemoved : .modelRemoved,
                                       model: name, from: known[name], by: "outside"))
        }
        guard !events.isEmpty else { return }
        events.forEach(History.append)
        history = History.load()
    }

    // MARK: Usage recording

    /// Ends recordings whose time is up (summarizing them), and counts what the others have recorded so far.
    private func refreshUsage() {
        var now: [String: (capture: Capture, count: Int)] = [:]
        var live: [String: [DailyUsage]] = [:]
        for app in apps {
            let capture = Usage.capture(of: app.id)
            let hasLines = FileManager.default.fileExists(atPath: Usage.linesFile(app.id).path)
            if let capture, capture.until > Date() {
                now[app.id] = (capture, Usage.lineCount(of: app.id))
                live[app.id] = Usage.daily(Usage.lines(of: app.id))
            } else if capture != nil || hasLines {
                finishRecording(app, capture: capture)
            }
        }
        recordings = now
        liveDaily = live
        usageSummaries = Usage.summaries()
    }

    func startRecording(_ app: RegisteredApp, days: Int) {
        do {
            try Usage.start(app.id, days: days)
            History.append(HistoryEvent(kind: .usageRecording, by: "manager", app: app.id, appName: app.name,
                                        summary: "Started recording usage for \(days) days."))
            history = History.load()
            refreshUsage()
        } catch {
            message = "Couldn't start recording for \(app.name): \(error.localizedDescription)"
        }
    }

    /// Stops now, or when its time is up: keeps a summary per model and deletes the recorded lines.
    func finishRecording(_ app: RegisteredApp, capture: Capture? = nil) {
        let c = capture ?? Usage.capture(of: app.id)
        do {
            let made = try Usage.finish(app.id, appName: app.name, started: c?.started, ended: c?.until ?? Date())
            let n = made.reduce(0) { $0 + $1.requests }
            History.append(HistoryEvent(kind: .usageRecording, by: "manager", app: app.id, appName: app.name,
                                        summary: "Finished recording usage: \(n) request\(n == 1 ? "" : "s")"
                                            + (made.isEmpty ? "." : " (summary kept, details deleted).")))
            history = History.load()
        } catch {
            message = "Couldn't finish recording for \(app.name): \(error.localizedDescription)"
        }
        recordings[app.id] = nil
        liveDaily[app.id] = nil
        usageSummaries = Usage.summaries()
    }

    func deleteUsage(of app: RegisteredApp) {
        do { try Usage.deleteSummaries(of: app.id) } catch { message = "Couldn't delete: \(error.localizedDescription)" }
        usageSummaries = Usage.summaries()
    }

    func latestUsage(of app: RegisteredApp) -> [UsageSummary] {
        guard let last = usageSummaries.last(where: { $0.app == app.id }) else { return [] }
        return usageSummaries.filter { $0.app == app.id && $0.firstDay == last.firstDay && $0.lastDay == last.lastDay }
    }

    // MARK: Derived

    static func isBackup(_ name: String) -> Bool { name.hasSuffix(backupSuffix) }
    static func backupName(of name: String) -> String {
        (name.contains(":") ? name : name + ":latest") + backupSuffix
    }

    /// Installed models other than backups.
    var mainModels: [InstalledModel] { models.filter { !Self.isBackup($0.name) } }

    func backup(of model: InstalledModel) -> InstalledModel? {
        models.first { $0.name == Self.backupName(of: model.name) }
    }

    func apps(using model: String) -> [RegisteredApp] {
        apps.filter { $0.models.contains(model) }
    }

    /// Apps that name a model that isn't installed.
    var appsWithMissingModels: [(RegisteredApp, [String])] {
        apps.compactMap { app in
            let missing = app.models.filter { name in !models.contains { $0.name == name } }
            return missing.isEmpty ? nil : (app, missing)
        }
    }

    func loadedInfo(_ model: String) -> LoadedModel? { loaded.first { $0.name == model } }

    /// Apps whose chosen model is this one (what an app is using now, not everything it lists).
    func apps(usingNow model: String) -> [RegisteredApp] {
        apps.filter { $0.currentModel == model }
    }

    /// Models that Ollama holds twice: a backup tag loaded next to the model it was copied from.
    var duplicateLoaded: [(String, String)] {
        var out: [(String, String)] = []
        for a in loaded {
            for b in loaded where a.name < b.name && !a.digest.isEmpty && a.digest == b.digest { out.append((a.name, b.name)) }
        }
        return out
    }

    /// When the log first saw the model's current version.
    func installedSince(_ model: InstalledModel) -> Date? {
        history.last { e in
            e.model == model.name && e.to == model.shortDigest &&
            [.firstSeen, .modelAdded, .modelChanged, .rolledBack].contains(e.kind)
        }?.at ?? model.modifiedAt
    }

    func status(of app: RegisteredApp) -> TestStatus {
        if runningAppId == app.id { return .running }
        guard let last = lastTest(of: app) else { return .never }
        return .done(last, staleBecause: staleReason(app, last))
    }

    func lastTest(of app: RegisteredApp) -> HistoryEvent? {
        history.last { $0.kind == .test && $0.trial != true && $0.app == app.id && ["passed", "warnings", "failed"].contains($0.result ?? "") }
    }

    func previousTest(of app: RegisteredApp, before event: HistoryEvent) -> HistoryEvent? {
        history.last { $0.kind == .test && $0.trial != true && $0.app == app.id && $0.at < event.at && ($0.model == nil || $0.model == event.model) &&
            ["passed", "warnings"].contains($0.result ?? "") }
    }

    private func staleReason(_ app: RegisteredApp, _ test: HistoryEvent) -> String? {
        var reasons: [String] = []
        if let tested = test.model, let now = app.currentModel, tested != now {
            return "it now uses \(now), and this test was with \(tested)"
        }
        for name in app.models {
            guard let m = models.first(where: { $0.name == name }) else { continue }
            if let tested = test.digests?[name], tested != m.shortDigest { reasons.append("\(name) changed") }
        }
        if let v = ollamaVersion, let tested = test.ollama, tested != v { reasons.append("Ollama was updated") }
        return reasons.isEmpty ? nil : reasons.joined(separator: " and ") + " since this test"
    }

    /// The latest trial of each other installed model, newest first.
    func trials(of app: RegisteredApp) -> [HistoryEvent] {
        var seen = Set<String>()
        var out: [HistoryEvent] = []
        for e in history.reversed() where e.kind == .test && e.trial == true && e.app == app.id {
            guard let m = e.model, m != app.currentModel, !seen.contains(m),
                  models.contains(where: { $0.name == m }) else { continue }
            seen.insert(m)
            out.append(e)
        }
        return out
    }

    var updatesAvailable: [String] {
        remote.compactMap { name, status in
            if case .updateAvailable = status { return name } else { return nil }
        }.sorted()
    }

    var ollamaUpdate: String? {
        guard let latest = latestOllama, let current = ollamaVersion, versionIsNewer(latest, than: current) else { return nil }
        return latest
    }

    /// Things worth a look: updates, and apps that failed or weren't tested since a change.
    var attentionCount: Int {
        var n = updatesAvailable.count + (ollamaUpdate == nil ? 0 : 1)
        for app in apps where app.check != nil {
            switch status(of: app) {
            case .never: n += 1
            case .done(let e, let stale): if e.result == "failed" || stale != nil { n += 1 }
            case .running: break
            }
        }
        return n
    }

    // MARK: Update checks

    func checkForUpdates(notify: Bool = false) async {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        if models.isEmpty { await refresh() }
        var results: [String: RemoteStatus] = [:]
        for m in mainModels {
            results[m.name] = await Ollama.remoteStatus(of: m.name, localDigest: m.digest)
        }
        remote = results
        latestOllama = await Ollama.latestHomebrewVersion()
        lastUpdateCheck = Date()
        if notify { notifyAboutUpdates() }
    }

    /// One notification per new version, not one every six hours.
    private func notifyAboutUpdates() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let defaults = UserDefaults.standard
        var told = Set(defaults.stringArray(forKey: "notifiedUpdates") ?? [])
        var lines: [String] = []
        for (name, status) in remote {
            if case .updateAvailable(let id) = status, !told.contains("\(name)@\(id)") {
                told.insert("\(name)@\(id)")
                lines.append("A new version of \(name) is available.")
            }
        }
        if let v = ollamaUpdate, !told.contains("ollama@\(v)") {
            told.insert("ollama@\(v)")
            lines.append("Ollama \(v) is available.")
        }
        guard !lines.isEmpty else { return }
        defaults.set(Array(told), forKey: "notifiedUpdates")
        let content = UNMutableNotificationContent()
        content.title = "Local AI update available"
        content.body = lines.joined(separator: " ") + " Open Local AI Manager to update and test your apps."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Tests

    func test(_ apps: [RegisteredApp], title: String, trialModel: String? = nil) {
        guard job == nil else { return }
        Task {
            job = Job(title: title, canCancel: true)
            cancelRequested = false
            await performTests(apps, trialModel: trialModel)
            job = nil
            await refresh()
        }
    }

    func cancelJob() {
        cancelRequested = true
        runner?.cancel()
        job?.detail = "Stopping…"
    }

    /// Runs the app's check with another installed model, without changing what the app uses.
    func tryModel(_ model: String, for app: RegisteredApp) {
        test([app], title: "Trying \(model) with \(app.name)", trialModel: model)
    }

    /// Switches the app to another model: apps read their entry in apps.json before their work.
    /// Keeps `models` in step, and logs the change. Returns false if apps.json couldn't be changed.
    @discardableResult
    func useModel(_ model: String, for app: RegisteredApp) -> Bool {
        var (registry, error) = Registry.load()
        guard error == nil, let i = registry.apps.firstIndex(where: { $0.id == app.id }) else {
            message = "Couldn't switch \(app.name): " + (error ?? "it isn't in apps.json any more.")
            return false
        }
        let before = registry.apps[i].currentModel
        guard before != model else { return true }
        var list = registry.apps[i].models
        if let before, let j = list.firstIndex(of: before) { list[j] = model } else { list.insert(model, at: 0) }
        var seen = Set<String>()
        registry.apps[i].models = list.filter { seen.insert($0).inserted }
        registry.apps[i].model = model
        registry.save()
        History.append(HistoryEvent(kind: .modelChosen, model: model, from: before, to: model, by: "manager",
                                    app: app.id, appName: app.name))
        apps = registry.apps
        history = History.load()
        return true
    }

    /// Runs each app's check, one after another, and logs every result. Each check gets the model to use
    /// in LOCAL_AI_MODEL: the app's chosen model, or `trialModel` to try another one.
    private func performTests(_ list: [RegisteredApp], trialModel: String? = nil) async {
        if MemoryPressure.level() == .critical {
            message = "The Mac is short of memory right now, so the checks didn't start. Close something heavy and try again."
            return
        }
        var summary: [String] = []
        for (i, app) in list.enumerated() {
            if cancelRequested { break }
            job?.detail = "Checking \(app.name) (\(i + 1) of \(list.count))"
            job?.output = ""
            job?.fraction = Double(i) / Double(max(list.count, 1))
            let model = trialModel ?? app.currentModel
            let tested = trialModel.map { [$0] } ?? app.models
            let digests = Dictionary(uniqueKeysWithValues: tested.compactMap { name in
                models.first { $0.name == name }.map { (name, $0.shortDigest) }
            })
            var event = HistoryEvent(kind: .test, model: model, app: app.id, appName: app.name, digests: digests,
                                     ollama: ollamaVersion, trial: trialModel == nil ? nil : true)

            guard let command = app.check, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                event.result = "skipped"; event.summary = "No check command is registered for this app."
                History.append(event); summary.append("\(app.name): skipped"); continue
            }
            guard app.folderExists else {
                event.result = "skipped"; event.summary = "Its folder wasn't found (\(app.folder)). Is its drive connected?"
                History.append(event); summary.append("\(app.name): skipped"); continue
            }

            let stamp = Self.fileStamp.string(from: Date())
            let file = Paths.testOutput.appendingPathComponent("\(app.id)-\(stamp).txt")
            let r = CheckRunner()
            runner = r
            runningAppId = app.id
            let sampler = MetricsSampler()
            sampler.start()
            let outcome = await r.run(command, in: app.folderURL, outputFile: file,
                                      environment: model.map { ["LOCAL_AI_MODEL": $0] } ?? [:]) { text in
                Task { @MainActor in self.job?.output = text }
            }
            runner = nil
            runningAppId = nil
            event.metrics = await sampler.stop()

            event.seconds = outcome.seconds
            event.outputFile = file.path
            if outcome.cancelled {
                event.result = "cancelled"; event.summary = "Stopped before it finished."
            } else if outcome.timedOut {
                event.result = "failed"; event.summary = "Gave up after \(Int(CheckRunner.timeout / 60)) minutes."
            } else if outcome.exitCode == 0 {
                event.result = Self.hasWarnings(outcome.output) ? "warnings" : "passed"
                event.summary = Self.summaryLine(outcome.output)
            } else {
                event.result = "failed"
                event.summary = Self.summaryLine(outcome.output) ?? "The check exited with code \(outcome.exitCode)."
            }
            History.append(event)
            history = History.load()
            summary.append("\(app.name)\(trialModel.map { " with \($0)" } ?? ""): \(event.result ?? "?")")
        }
        job?.fraction = 1
        if !summary.isEmpty { message = "Checks finished. " + summary.joined(separator: "; ") + "." }
    }

    static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()

    static func hasWarnings(_ output: String) -> Bool {
        output.range(of: #"(?im)^\s*(warn|warning)\b|\b[1-9]\d* warnings?\b"#, options: .regularExpression) != nil
    }

    /// The line that best sums up a check: the last one that talks about passing or failing.
    static func summaryLine(_ output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let pattern = #"(?i)\b(passed|all good|failed|fail|warnings?)\b"#
        let best = lines.last { $0.range(of: pattern, options: .regularExpression) != nil } ?? lines.last
        return best.map { String($0.prefix(200)) }
    }

    // MARK: Update and roll back

    /// Keeps the current version as a backup, downloads the new one, then checks every app that uses it.
    func update(_ model: InstalledModel) {
        guard job == nil else { return }
        Task {
            cancelRequested = false
            job = Job(title: "Updating \(model.name)")
            let backup = Self.backupName(of: model.name)
            do {
                job?.detail = "Keeping the current version as \(backup)"
                try await Ollama.copy(from: model.name, to: backup)
                History.append(HistoryEvent(kind: .backupMade, model: backup, to: model.shortDigest, by: "manager",
                                            summary: "Kept the version of \(model.name) before the update."))

                job?.detail = "Downloading"
                try await Ollama.pull(model.name) { status, fraction in
                    Task { @MainActor in
                        self.job?.detail = status.capitalizedFirst
                        self.job?.fraction = fraction
                    }
                }
                let after = try await Ollama.tags().first { $0.name == model.name }
                let newDigest = after?.shortDigest ?? "?"
                if newDigest == model.shortDigest {
                    message = "\(model.name) was already the newest version."
                    job = nil
                    await refresh()
                    remote[model.name] = .upToDate
                    return
                }
                History.append(HistoryEvent(kind: .modelChanged, model: model.name, from: model.shortDigest, to: newDigest,
                                            by: "manager", ollama: ollamaVersion))
                remote[model.name] = .upToDate
                await refresh()
                job?.title = "Checking apps after updating \(model.name)"
                job?.canCancel = true
                await performTests(apps(using: model.name))
            } catch {
                History.append(HistoryEvent(kind: .updateFailed, model: model.name, from: model.shortDigest, by: "manager",
                                            summary: error.localizedDescription))
                message = "The update of \(model.name) didn't finish: \(error.localizedDescription)"
            }
            job = nil
            await refresh()
        }
    }

    /// Puts the backup back under the model's own name, then checks every app that uses it.
    func rollBack(_ model: InstalledModel) {
        guard job == nil, let backup = backup(of: model) else { return }
        Task {
            cancelRequested = false
            job = Job(title: "Going back to the previous \(model.name)")
            do {
                try await Ollama.copy(from: backup.name, to: model.name)
                History.append(HistoryEvent(kind: .rolledBack, model: model.name, from: model.shortDigest, to: backup.shortDigest,
                                            by: "manager", summary: "Restored from \(backup.name)."))
                await refresh()
                job?.title = "Checking apps after going back"
                job?.canCancel = true
                await performTests(apps(using: model.name))
            } catch {
                message = "Going back didn't work: \(error.localizedDescription)"
            }
            job = nil
            await refresh()
        }
    }

    /// `brew upgrade ollama`, then restarts the shared server so the new version runs, then checks every app.
    /// Homebrew can't easily go back to an older Ollama, so the confirmation says so.
    func updateOllama() {
        guard job == nil else { return }
        Task {
            cancelRequested = false
            let before = ollamaVersion
            job = Job(title: "Updating Ollama")
            job?.detail = "brew upgrade ollama, then brew services restart ollama"
            let file = Paths.testOutput.appendingPathComponent("ollama-upgrade-\(Self.fileStamp.string(from: Date())).txt")
            let r = CheckRunner()
            let outcome = await r.run("brew upgrade ollama && brew services restart ollama",
                                      in: FileManager.default.homeDirectoryForCurrentUser, outputFile: file) { text in
                Task { @MainActor in self.job?.output = text }
            }
            // Wait for the restarted server to answer.
            var after: String?
            for _ in 0..<30 {
                if let v = try? await Ollama.version() { after = v; break }
                try? await Task.sleep(for: .seconds(2))
            }
            if outcome.exitCode != 0 || after == nil {
                History.append(HistoryEvent(kind: .updateFailed, from: before, by: "manager",
                                            summary: "Ollama upgrade: " + (Self.summaryLine(outcome.output) ?? "exit code \(outcome.exitCode)"),
                                            outputFile: file.path))
                message = after == nil ? "Ollama didn't come back after the upgrade. Try: brew services restart ollama"
                                       : "The Ollama upgrade didn't finish. See the log for its output."
            } else if after != before {
                History.append(HistoryEvent(kind: .ollamaChanged, from: before, to: after, by: "manager", outputFile: file.path))
                await refresh()
                job?.title = "Checking apps after updating Ollama"
                job?.canCancel = true
                await performTests(apps)
            } else {
                message = "Ollama \(after ?? "") was already the newest version."
            }
            job = nil
            await refresh()
            await checkForUpdates()
        }
    }

    func removeBackup(_ backup: InstalledModel) {
        guard job == nil else { return }
        Task {
            job = Job(title: "Removing \(backup.name)")
            do {
                try await Ollama.delete(backup.name)
                History.append(HistoryEvent(kind: .backupRemoved, model: backup.name, from: backup.shortDigest, by: "manager"))
            } catch {
                message = "Couldn't remove \(backup.name): \(error.localizedDescription)"
            }
            job = nil
            await refresh()
        }
    }
}

enum MemoryPressure {
    enum Level { case normal, warning, critical }

    static func level() -> Level {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return .normal }
        switch value {
        case 4: return .critical
        case 2: return .warning
        default: return .normal
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
