import AppKit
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

/// Usage recording that's on for an app.
struct Recording {
    var capture: Capture
    var count: Int
}

@MainActor
final class Manager: ObservableObject {
    @Published private(set) var reachable = false
    @Published private(set) var ollamaVersion: String?
    @Published private(set) var latestOllama: String?
    @Published private(set) var models: [InstalledModel] = []
    @Published private(set) var loaded: [LoadedModel] = []
    @Published private(set) var apps: [RegisteredApp] = []
    /// Why apps.json can't be read at all (the window then shows the last list it could read).
    @Published private(set) var registryError: String?
    /// Entries of apps.json that were left out, and why.
    @Published private(set) var registrySkipped: [String] = []
    @Published private(set) var history: [HistoryEvent] = []
    @Published private(set) var remote: [String: RemoteStatus] = [:]
    @Published private(set) var lastUpdateCheck: Date?
    @Published private(set) var checkingUpdates = false
    @Published private(set) var job: Job?
    @Published private(set) var runningAppId: String?
    @Published var message: String?
    /// Usage recording that's on, per app id.
    @Published private(set) var recordings: [String: Recording] = [:]
    @Published private(set) var usageSummaries: [UsageSummary] = []
    /// Tokens per day from recordings still running, per app id (they join the summaries when recording ends).
    @Published private(set) var liveDaily: [String: [DailyUsage]] = [:]
    /// Recorded lines that hold something they shouldn't, per app id.
    @Published private(set) var usageProblems: [String: [String]] = [:]
    @Published private(set) var memoryPressure = MemoryPressure.Level.normal
    @Published private(set) var swapUsed: Int64?
    @Published private(set) var outputsSize: (files: Int, bytes: Int64) = (0, 0)
    /// Model families you watch (watch.json), what's known and new in each, and ollama.com's library.
    @Published private(set) var families: [ModelFamily] = []
    @Published private(set) var familiesError: String?
    @Published private(set) var familyState: [String: FamilyState] = Families.loadState()
    @Published private(set) var library: [LibraryModel] = []
    @Published private(set) var libraryError: String?
    /// Parts of ollama.com's page that couldn't be read, though its models were.
    @Published private(set) var libraryWarnings: [String] = []
    @Published private(set) var libraryChecked: Date?
    /// Re-test apps whose model or Ollama changed, by itself, while you're away from the Mac.
    @Published var autoRetest = UserDefaults.standard.bool(forKey: "autoRetest") {
        didSet { UserDefaults.standard.set(autoRetest, forKey: "autoRetest") }
    }

    private var runner: CheckRunner?
    private var cancelRequested = false
    private var started = false
    private var historyStamp: String?
    private var usageCache: [String: (stamp: String, count: Int, daily: [DailyUsage], problems: [String])] = [:]
    private var notifiedUsageProblems: Set<String> = []
    /// When each app was last re-tested by itself, so a check that can't run isn't retried all night.
    private var autoTried: [String: Date] = [:]

    static let backupSuffix = "-prev"
    /// The current version is held under this name while a new one downloads.
    static let holdingSuffix = "-updating"

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        Outputs.prune()
        Task { await refresh() }
        Task { await checkForUpdates(notify: true) }
        // Local status every 20 seconds (cheap: it only reads Ollama's lists and files that changed).
        Task {
            while true {
                try? await Task.sleep(for: .seconds(20))
                await refresh()
                retestWhileAwayIfDue()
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
        let read = Registry.load()
        if let list = read.apps { apps = list }
        registryError = read.fileError
        registrySkipped = read.skipped
        reloadFamilies()
        reloadHistory()
        refreshUsage()
        memoryPressure = MemoryPressure.level()
        swapUsed = SystemStats.swapUsed()
        outputsSize = Outputs.size()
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

    /// Reads the log again, only if it changed.
    private func reloadHistory(force: Bool = false) {
        let stamp = Paths.stamp(Paths.history)
        guard force || stamp != historyStamp || stamp == nil else { return }
        historyStamp = stamp
        history = History.load()
    }

    private func log(_ event: HistoryEvent) {
        History.append(event)
        reloadHistory(force: true)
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
        reloadHistory(force: true)
    }

    // MARK: Usage recording

    /// Ends recordings whose time is up (summarizing them), counts what the others have recorded so far,
    /// and checks that recorded lines hold numbers only. Reads a lines file again only if it changed.
    private func refreshUsage() {
        var now: [String: Recording] = [:]
        var live: [String: [DailyUsage]] = [:]
        var problems: [String: [String]] = [:]
        let fm = FileManager.default
        for app in apps {
            let capture = Usage.capture(of: app.id)
            let linesStamp = Paths.stamp(Usage.linesFile(app.id))
            let ending = fm.fileExists(atPath: Usage.endingFile(app.id).path)
            if let capture, capture.until > Date() {
                var cached = usageCache[app.id]
                if cached?.stamp != (linesStamp ?? "none") {
                    let text = (try? String(contentsOf: Usage.linesFile(app.id), encoding: .utf8)) ?? ""
                    cached = (linesStamp ?? "none", Usage.lineCount(in: text), Usage.daily(Usage.lines(in: text)),
                              Usage.problems(in: text))
                    usageCache[app.id] = cached
                }
                now[app.id] = Recording(capture: capture, count: cached?.count ?? 0)
                live[app.id] = cached?.daily ?? []
                if let p = cached?.problems, !p.isEmpty { problems[app.id] = p }
            } else if capture == nil && !ending && linesStamp != nil && recentlyFinished(app) {
                // Lines an app added just after recording ended: recording is off, so they aren't kept.
                Usage.deleteLines(of: app.id)
            } else if capture != nil || linesStamp != nil || ending {
                finishRecording(app, capture: capture)
            }
        }
        recordings = now
        liveDaily = live
        usageProblems = problems
        usageSummaries = Usage.summaries()
        for (id, p) in problems where !notifiedUsageProblems.contains(id) {
            notifiedUsageProblems.insert(id)
            let name = apps.first { $0.id == id }?.name ?? id
            notify("\(name) recorded more than numbers",
                   "Its usage lines hold something they shouldn't: \(p[0]) Open Local AI Manager to delete them.")
        }
    }

    /// Recording ended for the app within the last hour.
    private func recentlyFinished(_ app: RegisteredApp) -> Bool {
        guard let e = history.last(where: { $0.kind == .usageRecording && $0.app == app.id }) else { return false }
        return (e.summary ?? "").hasPrefix("Finished") && Date().timeIntervalSince(e.at) < 3600
    }

    func startRecording(_ app: RegisteredApp, days: Int) {
        do {
            try Usage.start(app.id, days: days)
            log(HistoryEvent(kind: .usageRecording, by: "manager", app: app.id, appName: app.name,
                             summary: "Started recording usage for \(days) day\(days == 1 ? "" : "s")."))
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
            log(HistoryEvent(kind: .usageRecording, by: "manager", app: app.id, appName: app.name,
                             summary: "Finished recording usage: \(n) request\(n == 1 ? "" : "s")"
                                 + (made.isEmpty ? ". If the app was in use, it may not support recording yet."
                                                 : " (summary kept, details deleted).")))
        } catch {
            message = "Couldn't finish recording for \(app.name): \(error.localizedDescription)"
        }
        recordings[app.id] = nil
        liveDaily[app.id] = nil
        usageCache[app.id] = nil
        usageSummaries = Usage.summaries()
    }

    /// Deletes recorded lines without keeping a summary, and stops recording.
    func discardRecording(_ app: RegisteredApp) {
        try? FileManager.default.removeItem(at: Usage.captureFile(app.id))
        Usage.deleteLines(of: app.id)
        log(HistoryEvent(kind: .usageRecording, by: "manager", app: app.id, appName: app.name,
                         summary: "Finished recording usage: the recorded lines were deleted without a summary."))
        recordings[app.id] = nil
        liveDaily[app.id] = nil
        usageCache[app.id] = nil
        usageProblems[app.id] = nil
        notifiedUsageProblems.remove(app.id)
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

    static func isBackup(_ name: String) -> Bool { name.hasSuffix(backupSuffix) || name.hasSuffix(holdingSuffix) }
    static func backupName(of name: String) -> String {
        (name.contains(":") ? name : name + ":latest") + backupSuffix
    }
    static func holdingName(of name: String) -> String {
        (name.contains(":") ? name : name + ":latest") + holdingSuffix
    }

    /// Installed models other than backups.
    var mainModels: [InstalledModel] { models.filter { !Self.isBackup($0.name) } }

    func backup(of model: InstalledModel) -> InstalledModel? {
        models.first { $0.name == Self.backupName(of: model.name) }
    }

    func app(_ id: String) -> RegisteredApp? { apps.first { $0.id == id } }

    func apps(using model: String) -> [RegisteredApp] {
        apps.filter { $0.models.contains(model) || $0.model == model }
    }

    /// Things in an app's entry that need a look.
    func problems(of app: RegisteredApp) -> [String] {
        Registry.problems(of: app, installed: reachable ? models.map(\.name) : nil, folderExists: app.folderExists)
    }

    /// Apps that name a model that isn't installed.
    var appsWithMissingModels: [(RegisteredApp, [String])] {
        guard reachable else { return [] }
        return apps.compactMap { app in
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
        history.last { $0.kind == .test && $0.trial != true && $0.app == app.id && $0.at < event.at && $0.testedModel == event.testedModel &&
            ["passed", "warnings"].contains($0.result ?? "") }
    }

    /// Every finished check of the app that took a known time, oldest first (trials included).
    func checkTimes(of app: RegisteredApp) -> [HistoryEvent] {
        history.filter { $0.kind == .test && $0.app == app.id && $0.seconds != nil && ["passed", "warnings"].contains($0.result ?? "") }
    }

    /// Every check of the app, newest first.
    func tests(of app: RegisteredApp) -> [HistoryEvent] {
        history.filter { $0.kind == .test && $0.app == app.id }.reversed()
    }

    /// The check that ran before this one for the same app and model, whose output can be compared.
    func earlierOutput(before event: HistoryEvent) -> HistoryEvent? {
        history.last { $0.kind == .test && $0.app == event.app && $0.testedModel == event.testedModel && $0.at < event.at &&
            $0.outputFile.map { FileManager.default.fileExists(atPath: $0) } == true }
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

    /// Apps with a check whose last test is out of date.
    var staleApps: [RegisteredApp] {
        apps.filter { app in
            guard app.hasCheck, case .done(_, let stale) = status(of: app) else { return false }
            return stale != nil
        }
    }

    /// Apps worth testing now: out of date, or never tested.
    var appsNeedingTest: [RegisteredApp] {
        apps.filter { app in
            guard app.hasCheck else { return false }
            switch status(of: app) {
            case .never: return true
            case .done(_, let stale): return stale != nil
            case .running: return false
            }
        }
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

    /// Whether an app needs a look: it failed, wasn't tested since a change, or recorded something it shouldn't.
    func needsAttention(_ app: RegisteredApp) -> Bool {
        if usageProblems[app.id] != nil { return true }
        guard app.hasCheck else { return false }
        switch status(of: app) {
        case .never: return true
        case .done(let e, let stale): return e.result == "failed" || stale != nil
        case .running: return false
        }
    }

    /// Things worth a look: updates, and apps that need one.
    var attentionCount: Int {
        updatesAvailable.count + (ollamaUpdate == nil ? 0 : 1) + apps.filter(needsAttention).count + newFamilyModelCount
    }

    // MARK: Model families

    /// Reads watch.json again (it's small: every refresh, so an edit by hand shows within 20 seconds).
    private func reloadFamilies() {
        let read = Families.load()
        if read.error == nil, read.families != families { families = read.families }
        familiesError = read.error
    }

    /// Reads ollama.com's library and notes the models that are new in each family.
    /// Part of the update check (every 6 hours). On any failure nothing changes but the message.
    func checkFamilies() async {
        reloadFamilies()
        switch await Families.fetchLibrary() {
        case .failure(let e):
            libraryError = e.message
        case .success(let list):
            if let why = Families.renamedError(familyState, families: families, library: list) {
                libraryError = why
                return
            }
            library = list
            libraryError = nil
            libraryWarnings = Families.warnings(about: list)
            libraryChecked = Date()
            var state = familyState
            _ = Families.update(&state, families: families, library: list)
            saveFamilyState(state)
        }
    }

    /// New models per family name, newest first, with when the manager first saw each.
    var newInFamilies: [String: [(name: String, since: Date)]] {
        var out: [String: [(name: String, since: Date)]] = [:]
        for family in families {
            guard let new = familyState[family.name]?.new, !new.isEmpty else { continue }
            out[family.name] = new.map { ($0.key, $0.value) }.sorted { ($0.since, $1.name) > ($1.since, $0.name) }
        }
        return out
    }

    var newFamilyModelCount: Int { newInFamilies.values.reduce(0) { $0 + $1.count } }

    func libraryModel(_ name: String) -> LibraryModel? { library.first { $0.name == name } }

    /// The family an installed model belongs to, if any.
    func family(of model: InstalledModel) -> ModelFamily? {
        guard let name = Families.libraryName(of: model.name) else { return nil }
        return families.first { $0.matches(name) }
    }

    /// Adds a family, or changes the one with the same name. Returns false if watch.json couldn't be written.
    @discardableResult
    func saveFamily(_ family: ModelFamily, replacing old: String? = nil) -> Bool {
        var list = families
        if let i = list.firstIndex(where: { $0.name == (old ?? family.name) }) { list[i] = family } else { list.append(family) }
        guard writeFamilies(list) else { return false }
        if let old, old != family.name {
            var state = familyState
            state[family.name] = state.removeValue(forKey: old)
            saveFamilyState(state)
        }
        baselineFamilies()
        return true
    }

    func removeFamily(_ family: ModelFamily) {
        guard writeFamilies(families.filter { $0.name != family.name }) else { return }
        var state = familyState
        state[family.name] = nil
        saveFamilyState(state)
    }

    func markSeen(_ model: String?, in family: String) {
        var state = familyState
        Families.markSeen(model, in: family, state: &state)
        saveFamilyState(state)
    }

    private func writeFamilies(_ list: [ModelFamily]) -> Bool {
        do {
            try Families.save(list)
            families = list
            familiesError = nil
            return true
        } catch {
            message = "Couldn't save watch.json: \(error.localizedDescription)"
            return false
        }
    }

    /// A family added or changed takes what it matches today as known, if the library has been read.
    private func baselineFamilies() {
        guard !library.isEmpty else { return }
        var state = familyState
        _ = Families.update(&state, families: families, library: library)
        saveFamilyState(state)
    }

    private func saveFamilyState(_ state: [String: FamilyState]) {
        familyState = state
        Families.saveState(state)
    }

    // MARK: Notifications

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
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
        await checkFamilies()
        lastUpdateCheck = Date()
        if notify { notifyAboutUpdates() }
    }

    /// One notification per new version, not one every six hours.
    private func notifyAboutUpdates() {
        let defaults = UserDefaults.standard
        var told = Set(defaults.stringArray(forKey: "notifiedUpdates") ?? [])
        var lines: [String] = []
        for (name, status) in remote {
            if case .updateAvailable(let id) = status, !told.contains("\(name)@\(id)") {
                told.insert("\(name)@\(id)")
                lines.append("A new version of \(name) is available.")
            }
        }
        for (family, names) in newInFamilies.mapValues({ $0.map(\.name) }) {
            for name in names where !told.contains("family@\(name)") {
                told.insert("family@\(name)")
                lines.append("ollama.com has a new model in your \(family) family: \(name).")
            }
        }
        if let v = ollamaUpdate, !told.contains("ollama@\(v)") {
            told.insert("ollama@\(v)")
            lines.append("Ollama \(v) is available.")
        }
        guard !lines.isEmpty else { return }
        defaults.set(Array(told), forKey: "notifiedUpdates")
        notify("Local AI update available", lines.joined(separator: " ") + " Open Local AI Manager to update and test your apps.")
    }

    // MARK: Jobs

    /// Starts a job, at once, so a second click can't start another before the first one shows.
    private func begin(_ title: String, canCancel: Bool = false) -> Bool {
        guard job == nil else { return false }
        job = Job(title: title, canCancel: canCancel)
        cancelRequested = false
        return true
    }

    func cancelJob() {
        cancelRequested = true
        runner?.cancel()
        job?.detail = "Stopping…"
    }

    // MARK: Tests

    func test(_ apps: [RegisteredApp], title: String, trialModel: String? = nil, automatic: Bool = false) {
        guard !apps.isEmpty, begin(title, canCancel: true) else { return }
        Task {
            await performTests(apps, trialModel: trialModel, automatic: automatic)
            job = nil
            await refresh()
        }
    }

    func testAll() { test(apps.filter(\.hasCheck), title: "Checking every app") }

    func testNeeded() { test(appsNeedingTest, title: "Checking apps that need a new test") }

    /// Runs the app's check with another installed model, without changing what the app uses.
    func tryModel(_ model: String, for app: RegisteredApp) {
        test([app], title: "Trying \(model) with \(app.name)", trialModel: model)
    }

    /// Re-tests out-of-date apps by itself, when it's on and you're away from the Mac, memory is fine and
    /// nothing else is running. Each app at most once every 6 hours, so one that can't run isn't retried all night.
    private func retestWhileAwayIfDue() {
        guard autoRetest, job == nil, reachable, MemoryPressure.level() == .normal, SystemStats.userAway() else { return }
        let due = staleApps.filter { app in
            app.folderExists && (autoTried[app.id].map { Date().timeIntervalSince($0) > 6 * 3600 } ?? true)
        }
        guard !due.isEmpty else { return }
        due.forEach { autoTried[$0.id] = Date() }
        test(due, title: "Re-testing apps while you're away", automatic: true)
    }

    /// Switches the app to another model: apps read their entry in apps.json before their work.
    /// The app's own default stays first in `models`. Returns false if apps.json couldn't be changed.
    @discardableResult
    func useModel(_ model: String, for app: RegisteredApp) -> Bool {
        changeModel(of: app, to: model)
    }

    /// Clears the manager's choice, so the app uses its own default again.
    @discardableResult
    func useDefault(for app: RegisteredApp) -> Bool {
        changeModel(of: app, to: nil)
    }

    private func changeModel(of app: RegisteredApp, to model: String?) -> Bool {
        let before = app.currentModel
        do {
            try Registry.edit(app.id) { entry in
                if let model {
                    let list = entry["models"] as? [String] ?? []
                    entry["models"] = Registry.models(list, choosing: model)
                    entry["model"] = model
                } else {
                    entry.removeValue(forKey: "model")
                }
            }
        } catch {
            message = "Couldn't switch \(app.name): \(error.localizedDescription)"
            return false
        }
        let read = Registry.load()
        if let list = read.apps { apps = list }
        let after = self.app(app.id)?.currentModel
        if before != after {
            log(HistoryEvent(kind: .modelChosen, model: after, from: before, to: after, by: "manager",
                             app: app.id, appName: app.name,
                             summary: model == nil ? "Back to the app's own default." : nil))
        }
        return true
    }

    /// Runs each app's check, one after another, and logs every result. Each check gets the model to use
    /// in LOCAL_AI_MODEL: the app's chosen model, or `trialModel` to try another one.
    private func performTests(_ list: [RegisteredApp], trialModel: String? = nil, automatic: Bool = false) async {
        if MemoryPressure.level() == .critical {
            message = "The Mac is short of memory right now, so the checks didn't start. Close something heavy and try again."
            return
        }
        var results: [(RegisteredApp, HistoryEvent)] = []
        for (i, app) in list.enumerated() {
            if cancelRequested { break }
            job?.detail = list.count > 1 ? "\(app.name) (\(i + 1) of \(list.count))" : ""
            job?.output = ""
            job?.fraction = Double(i) / Double(max(list.count, 1))
            let model = trialModel ?? app.currentModel
            let tested = trialModel.map { [$0] } ?? app.models
            let digests = Dictionary(uniqueKeysWithValues: tested.compactMap { name in
                models.first { $0.name == name }.map { (name, $0.shortDigest) }
            })
            var event = HistoryEvent(kind: .test, model: model, app: app.id, appName: app.name, digests: digests,
                                     ollama: ollamaVersion, trial: trialModel == nil ? nil : true,
                                     automatic: automatic ? true : nil)

            guard let command = app.check, app.hasCheck else {
                event.result = "skipped"; event.summary = "No check command is registered for this app."
                log(event); results.append((app, event)); continue
            }
            guard app.folderExists else {
                event.result = "skipped"; event.summary = "Its folder wasn't found (\(app.folder)). Is its drive connected?"
                log(event); results.append((app, event)); continue
            }

            let stamp = Self.fileStamp.string(from: Date())
            let file = Paths.testOutput.appendingPathComponent("\(app.id)-\(stamp).txt")
            let r = CheckRunner()
            runner = r
            runningAppId = app.id
            let sampler = MetricsSampler()
            sampler.start()
            // The check's test data must never count as the app's usage, even if the check forgets to say so.
            var env = ["LOCAL_AI_USAGE": "off"]
            if let model { env["LOCAL_AI_MODEL"] = model }
            let outcome = await r.run(command, in: app.folderURL, outputFile: file, environment: env,
                                      background: automatic) { text in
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
            if let model, event.result == "passed" || event.result == "warnings" {
                let (report, seen) = Self.modelReport(outcome.output, requested: model, installed: models.map(\.name))
                event.modelReport = report
                event.reportedModel = seen
                if report == "other", let seen {
                    event.result = "failed"
                    event.summary = "It used \(seen), not \(model): the app may not read LOCAL_AI_MODEL."
                } else if report == "missing" {
                    event.result = "warnings"
                }
            }
            if outcome.leftovers {
                event.summary = (event.summary.map { $0 + " " } ?? "") + "(It left processes running; they were stopped.)"
            }
            log(event)
            results.append((app, event))
        }
        job?.fraction = 1
        Outputs.prune()
        guard !results.isEmpty else { return }
        let lines = results.map { app, e in "\(app.name)\(trialModel.map { " with \($0)" } ?? ""): \(resultWord(e.result).lowercased())" }
        message = "Checks finished. " + lines.joined(separator: "; ") + "."
        if !NSApp.isActive || automatic {
            let failed = results.filter { $0.1.result == "failed" }
            notify(failed.isEmpty ? "Checks finished" : "\(failed.map(\.0.name).joined(separator: ", ")) failed its check",
                   lines.joined(separator: "; ") + ".")
        }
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

    /// Whether the check's output names the model it was asked to use: "matched", "other" (it names another
    /// installed model and not this one, with that model) or "missing" (it names none).
    static func modelReport(_ output: String, requested: String, installed: [String]) -> (String, String?) {
        func mentions(_ name: String) -> Bool {
            let names = name.hasSuffix(":latest") ? [name, String(name.dropLast(7))] : [name]
            return names.contains { n in
                var from = output.startIndex
                while let r = output.range(of: n, range: from..<output.endIndex) {
                    let before = r.lowerBound == output.startIndex ? nil : output[output.index(before: r.lowerBound)]
                    let after = r.upperBound == output.endIndex ? nil : output[r.upperBound]
                    if isEdge(before) && isEdge(after) { return true }
                    from = r.upperBound
                }
                return false
            }
        }
        func isEdge(_ c: Character?) -> Bool {
            guard let c else { return true }
            return !(c.isLetter || c.isNumber || "._:-/".contains(c))
        }
        if mentions(requested) { return ("matched", requested) }
        if let other = installed.filter({ $0 != requested }).sorted(by: { $0.count > $1.count }).first(where: mentions) {
            return ("other", other)
        }
        return ("missing", nil)
    }

    // MARK: Update and roll back

    /// Holds the current version under a temporary name, downloads the new one, and only if it really changed
    /// keeps the old one as the backup (so an update that finds nothing new never replaces an older backup).
    /// Then checks every app that uses the model.
    func update(_ model: InstalledModel) {
        guard begin("Updating \(model.name)") else { return }
        Task {
            let backup = Self.backupName(of: model.name)
            let holding = Self.holdingName(of: model.name)
            do {
                job?.detail = "Holding on to the current version"
                try await Ollama.copy(from: model.name, to: holding)
                job?.detail = "Downloading"
                do {
                    try await Ollama.pull(model.name) { status, fraction in
                        Task { @MainActor in
                            self.job?.detail = status.capitalizedFirst
                            self.job?.fraction = fraction
                        }
                    }
                } catch {
                    try? await Ollama.delete(holding)
                    throw error
                }
                let after = try await Ollama.tags().first { $0.name == model.name }
                let newDigest = after?.shortDigest ?? "?"
                if newDigest == model.shortDigest {
                    try? await Ollama.delete(holding)
                    message = "\(model.name) was already the newest version."
                    remote[model.name] = .upToDate
                    job = nil
                    await refresh()
                    return
                }
                job?.detail = "Keeping the previous version as \(backup)"
                job?.fraction = nil
                try await Ollama.copy(from: holding, to: backup)
                try? await Ollama.delete(holding)
                log(HistoryEvent(kind: .backupMade, model: backup, to: model.shortDigest, by: "manager",
                                 summary: "Kept the version of \(model.name) before the update."))
                log(HistoryEvent(kind: .modelChanged, model: model.name, from: model.shortDigest, to: newDigest,
                                 by: "manager", ollama: ollamaVersion))
                remote[model.name] = .upToDate
                await refresh()
                job?.title = "Checking apps after updating \(model.name)"
                job?.canCancel = true
                await performTests(apps(using: model.name))
            } catch {
                log(HistoryEvent(kind: .updateFailed, model: model.name, from: model.shortDigest, by: "manager",
                                 summary: error.localizedDescription))
                message = "The update of \(model.name) didn't finish: \(error.localizedDescription)"
            }
            job = nil
            await refresh()
        }
    }

    /// Puts the backup back under the model's own name, then checks every app that uses it.
    func rollBack(_ model: InstalledModel) {
        guard let backup = backup(of: model), begin("Going back to the previous \(model.name)") else { return }
        Task {
            do {
                try await Ollama.copy(from: backup.name, to: model.name)
                log(HistoryEvent(kind: .rolledBack, model: model.name, from: model.shortDigest, to: backup.shortDigest,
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
        guard begin("Updating Ollama") else { return }
        Task {
            let before = ollamaVersion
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
                log(HistoryEvent(kind: .updateFailed, from: before, by: "manager",
                                 summary: "Ollama upgrade: " + (Self.summaryLine(outcome.output) ?? "exit code \(outcome.exitCode)"),
                                 outputFile: file.path))
                message = after == nil ? "Ollama didn't come back after the upgrade. Try: brew services restart ollama"
                                       : "The Ollama upgrade didn't finish. See the log for its output."
            } else if after != before {
                log(HistoryEvent(kind: .ollamaChanged, from: before, to: after, by: "manager", outputFile: file.path))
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
        guard begin("Removing \(backup.name)") else { return }
        Task {
            do {
                try await Ollama.delete(backup.name)
                log(HistoryEvent(kind: .backupRemoved, model: backup.name, from: backup.shortDigest, by: "manager"))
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
