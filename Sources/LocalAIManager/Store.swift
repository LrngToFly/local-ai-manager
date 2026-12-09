import Foundation

/// Where the manager keeps its files:
///   apps.json      the registry: which apps use which models, and how to test them
///   history.jsonl  the log, one event per line, oldest first
///   test-output/   the full output of each test run
enum Paths {
    static let folder: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Local AI Manager", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static let registry = folder.appendingPathComponent("apps.json")
    static let history = folder.appendingPathComponent("history.jsonl")
    static let testOutput: URL = {
        let url = folder.appendingPathComponent("test-output", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

// MARK: - Registry

/// One app that uses a local model. Apps register by adding an entry to apps.json.
struct RegisteredApp: Codable, Identifiable, Equatable {
    /// Short, stable id, e.g. "my-app".
    var id: String
    var name: String
    /// The app's project folder; the check runs here.
    var folder: String
    /// Model names exactly as `ollama list` shows them.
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

    var folderURL: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
    var folderExists: Bool { FileManager.default.fileExists(atPath: folderURL.path) }
}

struct Registry: Codable {
    var apps: [RegisteredApp]

    static func load() -> (Registry, String?) {
        guard let data = try? Data(contentsOf: Paths.registry) else {
            let empty = Registry(apps: [])
            empty.save()
            return (empty, nil)
        }
        do { return (try JSONDecoder().decode(Registry.self, from: data), nil) }
        catch { return (Registry(apps: []), "apps.json can't be read: \(error.localizedDescription)") }
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? enc.encode(self).write(to: Paths.registry, options: .atomic)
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
        case modelChosen      // an app was switched to another model in the manager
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
