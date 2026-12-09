import Foundation

/// Where the manager keeps its files:
///   apps.json      the registry: which apps use which models, and how to test them
///   history.jsonl  the log, one event per line, oldest first
///   test-output/   the full output of each test run
///   usage/         usage recording (see Usage.swift)
///   watch.json     the model families you watch, and watch-state.json what's known and new in each
///                  (see Families.swift)
///
/// `LOCAL_AI_MANAGER_APPS` moves all of them next to another apps.json, as it does for the apps
/// (the manager's tests use it so they never touch the real files).
enum Paths {
    static let registry: URL = {
        if let custom = ProcessInfo.processInfo.environment["LOCAL_AI_MANAGER_APPS"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Local AI Manager/apps.json")
    }()
    static let folder: URL = {
        let url = registry.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static let history = folder.appendingPathComponent("history.jsonl")
    static let testOutput: URL = {
        let url = folder.appendingPathComponent("test-output", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Changes when a file is written: its modification time and size. Nil if it doesn't exist.
    static func stamp(_ url: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let t = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(t)|\((a[.size] as? NSNumber)?.int64Value ?? 0)"
    }
}

// MARK: - Registry

/// One app that uses a local model. Apps register by adding an entry to apps.json.
struct RegisteredApp: Codable, Identifiable, Equatable, Hashable {
    /// Short, stable id, e.g. "my-app".
    var id: String
    var name: String
    /// The app's project folder; the check runs here.
    var folder: String
    /// Model names exactly as `ollama list` shows them, the app's own default first.
    var models: [String]
    /// The model chosen for this app in the manager. Apps read it before their work (the rules are in
    /// ~/.claude/CLAUDE.md); nil means the app uses its own default, the first of `models`.
    var model: String?
    /// Shell command for the app's live AI check, run in `folder` by a login shell.
    /// Exit code 0 means it passed.
    var check: String?
    /// Whether the app uses the model in the background on its own.
    var background: Bool?
    var notes: String?

    /// The model the app uses now.
    var currentModel: String? { model ?? models.first }
    /// The app's own default: what it uses when the manager hasn't chosen one.
    var defaultModel: String? { models.first }

    var hasCheck: Bool { !(check ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    var folderURL: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
    var folderExists: Bool { FileManager.default.fileExists(atPath: folderURL.path) }
}

/// What reading apps.json found.
struct RegistryRead {
    /// Nil when the file can't be read at all (then the window keeps showing the last good list).
    var apps: [RegisteredApp]?
    /// Why the whole file can't be read.
    var fileError: String?
    /// Entries that were left out, and why.
    var skipped: [String] = []
}

struct RegistryError: LocalizedError {
    var errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

enum Registry {
    static func load(from url: URL = Paths.registry) -> RegistryRead {
        guard let data = try? Data(contentsOf: url) else {
            if !FileManager.default.fileExists(atPath: url.path) {
                try? Data("{\n  \"apps\" : [\n\n  ]\n}\n".utf8).write(to: url, options: .atomic)
            }
            return RegistryRead(apps: [])
        }
        return parse(data)
    }

    /// Reads each entry on its own, so one bad entry doesn't hide the others.
    static func parse(_ data: Data) -> RegistryRead {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) } catch {
            let why = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            return RegistryRead(fileError: "apps.json isn't valid JSON (\(why)).")
        }
        guard let list = (root as? [String: Any])?["apps"] as? [Any] else {
            return RegistryRead(fileError: "apps.json should be an object with an \"apps\" list.")
        }
        var apps: [RegisteredApp] = []
        var skipped: [String] = []
        for (i, item) in list.enumerated() {
            let label = ((item as? [String: Any])?["id"] as? String).map { "Entry \(i + 1) (\($0))" } ?? "Entry \(i + 1)"
            guard let entry = item as? [String: Any], let one = try? JSONSerialization.data(withJSONObject: entry) else {
                skipped.append("\(label) isn't an object."); continue
            }
            do {
                let app = try JSONDecoder().decode(RegisteredApp.self, from: one)
                if apps.contains(where: { $0.id == app.id }) {
                    skipped.append("\(label) has the same id as an earlier entry, so it's left out.")
                } else {
                    apps.append(app)
                }
            } catch {
                skipped.append("\(label) can't be read: \(describe(error)).")
            }
        }
        return RegistryRead(apps: apps, skipped: skipped)
    }

    static func describe(_ error: Error) -> String {
        switch error as? DecodingError {
        case .keyNotFound(let key, _): return "it has no \"\(key.stringValue)\""
        case .typeMismatch(_, let c), .valueNotFound(_, let c):
            return "\"\(c.codingPath.map(\.stringValue).joined(separator: "."))\" has the wrong type"
        case .dataCorrupted(let c): return c.debugDescription
        default: return error.localizedDescription
        }
    }

    /// Changes one entry and keeps everything else in the file as it was, including fields the manager
    /// doesn't know about.
    static func edit(_ id: String, at url: URL = Paths.registry, _ change: (inout [String: Any]) -> Void) throws {
        let data = try Data(contentsOf: url)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var list = root["apps"] as? [Any] else { throw RegistryError("apps.json doesn't have an \"apps\" list.") }
        guard let i = list.firstIndex(where: { ($0 as? [String: Any])?["id"] as? String == id }),
              var entry = list[i] as? [String: Any] else { throw RegistryError("it isn't in apps.json any more.") }
        change(&entry)
        list[i] = entry
        root["apps"] = list
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (out + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    /// The `models` list after choosing `model`: the app's own default stays first, and the chosen
    /// model is added if it isn't listed, so updates to either re-test the app.
    static func models(_ models: [String], choosing model: String) -> [String] {
        models.contains(model) ? models : models + [model]
    }

    /// Things in an entry that need a look. `installed` is nil when Ollama can't be asked.
    static func problems(of app: RegisteredApp, installed: [String]?, folderExists: Bool) -> [String] {
        var out: [String] = []
        if app.id.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) == nil {
            out.append("Its id should be lowercase letters, digits and dashes (it names its usage files).")
        }
        if app.models.isEmpty { out.append("It lists no models, so updates won't re-test it.") }
        if let m = app.model, !app.models.contains(m) {
            out.append("Its chosen model \(m) isn't in its models list.")
        }
        if let installed {
            let missing = Array(Set(app.models + [app.model].compactMap { $0 })).sorted().filter { !installed.contains($0) }
            if !missing.isEmpty {
                out.append("\(missing.joined(separator: ", ")) \(missing.count == 1 ? "isn't" : "aren't") installed.")
            }
        }
        if !app.hasCheck { out.append("It has no check command, so it can't be tested.") }
        if !folderExists { out.append("Its folder wasn't found: \(app.folder). Is its drive connected?") }
        return out
    }
}

// MARK: - History

struct HistoryEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case firstSeen        // the manager saw a model for the first time
        case modelAdded       // a new model appeared
        case modelChanged     // a model's files changed (updated)
        case modelRemoved
        case ollamaChanged    // Ollama itself was upgraded (or first seen: from == nil)
        case backupMade       // the previous version was kept under a backup name
        case backupRemoved
        case rolledBack
        case updateFailed
        case test             // an app's AI check ran (trial: with another model, to try it)
        case modelChosen      // an app was switched to another model in the manager (to nil: its default)
        case usageRecording   // recording an app's usage started or ended (summary says which)
    }

    var id = UUID()
    var at = Date()
    var kind: Kind
    var model: String?
    /// Previous and new version: model digests (12 characters) or Ollama versions.
    var from: String?
    var to: String?
    /// "manager" when this app made the change, "outside" when it was noticed later.
    var by: String?
    var app: String?
    var appName: String?
    /// For tests: "passed", "warnings", "failed", "skipped" or "cancelled".
    var result: String?
    var seconds: Double?
    /// The model versions and Ollama version a test ran against.
    var digests: [String: String]?
    var ollama: String?
    var summary: String?
    var outputFile: String?
    /// A test of a model the app doesn't use yet. Doesn't count as the app's test status.
    var trial: Bool?
    /// For tests: what the Mac was doing while the check ran.
    var metrics: CheckMetrics?
    /// For tests: whether the check's output named the model it was asked to use:
    /// "matched", "missing" (it named none) or "other" (it named `reportedModel` instead).
    var modelReport: String?
    var reportedModel: String?
    /// For tests: started by the manager while you were away, not by you.
    var automatic: Bool?

    /// The model a test ran with. Tests logged before the manager recorded it fall back to the one
    /// model whose version they logged.
    var testedModel: String? {
        model ?? ((digests?.count == 1) ? digests?.keys.first : nil)
    }
}

enum History {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func load() -> [HistoryEvent] {
        guard let text = try? String(contentsOf: Paths.history, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(HistoryEvent.self, from: Data($0.utf8)) }
    }

    static func append(_ event: HistoryEvent) {
        guard var line = try? encoder.encode(event) else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: Paths.history) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: Paths.history)
        }
    }
}

// MARK: - Check output files

/// The full output of each check, kept in test-output/. Only the newest few per app are kept.
enum Outputs {
    static let keepPerApp = 20

    /// Deletes all but the newest `keep` files per app (and per Ollama upgrade log).
    static func prune(keep: Int = keepPerApp, in folder: URL = Paths.testOutput) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        var groups: [String: [String]] = [:]
        for name in names {
            guard let r = name.range(of: #"-\d{4}-\d{2}-\d{2}-\d{6}\.txt$"#, options: .regularExpression) else { continue }
            groups[String(name[..<r.lowerBound]), default: []].append(name)
        }
        for (_, files) in groups where files.count > keep {
            for name in files.sorted().dropLast(keep) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    /// How many files there are and how much space they take.
    static func size(in folder: URL = Paths.testOutput) -> (files: Int, bytes: Int64) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return (0, 0) }
        let bytes = names.reduce(Int64(0)) { sum, name in
            let a = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return sum + ((a?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        return (names.count, bytes)
    }
}
