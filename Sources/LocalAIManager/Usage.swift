import Foundation

// Usage recording. Off unless you turn it on for an app, for a set number of days.
//
//   usage/<app>.capture.json   {"until": ISO date}: the switch. Apps read it before each AI request.
//   usage/<app>.jsonl          one line of numbers per request, written by the app while recording is on:
//                              model, context size, tokens in and out, seconds, load seconds, tokens per
//                              second, and the date rounded to the day. No prompts, replies or names.
//   usage/summaries.json       what's kept: one summary per app and model when recording ends. The lines are
//                              then deleted.
//
// The folder and files can be read by you only (700 and 600).

struct UsageLine: Codable {
    var v: Int?
    var day: String
    var model: String
    var numCtx: Int?
    var promptTokens: Int
    var outputTokens: Int
    var seconds: Double?
    var loadSeconds: Double?
    var tokensPerSecond: Double?
}

/// One day's totals for an app and model: numbers only, kept with the summary so it can be charted.
struct DailyUsage: Codable, Equatable {
    var day: String
    var requests: Int
    var promptTokens: Int
    var outputTokens: Int
}

struct UsageSummary: Codable, Identifiable, Equatable {
    var id = UUID()
    var app: String
    var appName: String
    var model: String
    var firstDay: String
    var lastDay: String
    /// The days recording was on (not only the days with requests).
    var days: Int
    var requests: Int
    var promptMedian: Int
    var promptP90: Int
    var promptMax: Int
    var outputMedian: Int
    var outputMax: Int
    var contextSize: Int?
    var secondsMedian: Double?
    var tokensPerSecondMedian: Double?
    /// Requests that had to load the model first (it wasn't in memory).
    var coldLoads: Int
    var loadSecondsMedian: Double?
    var finishedAt = Date()
    /// Tokens per day while recording was on. Nil in summaries kept before this was added.
    var daily: [DailyUsage]?

    /// How full the context got at most: the largest input over the context size.
    var largestShareOfContext: Double? {
        guard let c = contextSize, c > 0 else { return nil }
        return Double(promptMax + outputMax) / Double(c)
    }
}

struct Capture: Codable { var until: Date; var started: Date? }

enum Usage {
    static let folder: URL = {
        let url = Paths.folder.appendingPathComponent("usage", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }()
    static func captureFile(_ app: String) -> URL { folder.appendingPathComponent("\(app).capture.json") }
    static func linesFile(_ app: String) -> URL { folder.appendingPathComponent("\(app).jsonl") }
    static let summariesFile = folder.appendingPathComponent("summaries.json")

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func capture(of app: String) -> Capture? {
        guard let data = try? Data(contentsOf: captureFile(app)) else { return nil }
        return try? decoder.decode(Capture.self, from: data)
    }

    static func start(_ app: String, days: Int) throws {
        let now = Date()
        let until = Calendar.current.date(byAdding: .day, value: days, to: now)!
        try write(encoder.encode(Capture(until: until, started: now)), to: captureFile(app))
    }

    static func lines(of app: String) -> [UsageLine] {
        guard let text = try? String(contentsOf: linesFile(app), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(UsageLine.self, from: Data($0.utf8)) }
    }

    static func lineCount(of app: String) -> Int {
        guard let data = try? Data(contentsOf: linesFile(app)) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    static func summaries() -> [UsageSummary] {
        guard let data = try? Data(contentsOf: summariesFile) else { return [] }
        return (try? decoder.decode([UsageSummary].self, from: data)) ?? []
    }

    static func save(_ list: [UsageSummary]) throws {
        try write(encoder.encode(list), to: summariesFile)
    }

    /// Ends recording: summarizes the lines per model, keeps the summaries, deletes the lines and the switch.
    static func finish(_ app: String, appName: String, started: Date?, ended: Date) throws -> [UsageSummary] {
        let lines = lines(of: app)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let firstDay = started.map(fmt.string(from:)) ?? lines.map(\.day).min() ?? fmt.string(from: ended)
        let lastDay = fmt.string(from: min(ended, Date()))
        let days = max(1, (Calendar.current.dateComponents([.day], from: fmt.date(from: firstDay) ?? ended,
                                                            to: fmt.date(from: lastDay) ?? ended).day ?? 0) + 1)
        let made = Dictionary(grouping: lines, by: \.model).keys.sorted().map { model in
            summarize(lines.filter { $0.model == model }, app: app, appName: appName, model: model,
                      firstDay: firstDay, lastDay: lastDay, days: days)
        }
        if !made.isEmpty { try save(summaries() + made) }
        try? FileManager.default.removeItem(at: linesFile(app))
        try? FileManager.default.removeItem(at: captureFile(app))
        return made
    }

    static func summarize(_ l: [UsageLine], app: String, appName: String, model: String,
                          firstDay: String, lastDay: String, days: Int) -> UsageSummary {
        let prompts = l.map(\.promptTokens).sorted()
        let outputs = l.map(\.outputTokens).sorted()
        // Loading the model takes seconds; a request to a model already in memory takes milliseconds to "load".
        let cold = l.filter { ($0.loadSeconds ?? 0) >= 1 }
        return UsageSummary(
            app: app, appName: appName, model: model, firstDay: firstDay, lastDay: lastDay, days: days,
            requests: l.count,
            promptMedian: percentile(prompts, 0.5) ?? 0, promptP90: percentile(prompts, 0.9) ?? 0,
            promptMax: prompts.last ?? 0,
            outputMedian: percentile(outputs, 0.5) ?? 0, outputMax: outputs.last ?? 0,
            contextSize: l.compactMap(\.numCtx).max(),
            secondsMedian: percentile(l.compactMap(\.seconds).sorted(), 0.5),
            tokensPerSecondMedian: percentile(l.compactMap(\.tokensPerSecond).sorted(), 0.5),
            coldLoads: cold.count,
            loadSecondsMedian: percentile(cold.compactMap(\.loadSeconds).sorted(), 0.5),
            daily: daily(l))
    }

    /// Requests and tokens per day, oldest first.
    static func daily(_ l: [UsageLine]) -> [DailyUsage] {
        Dictionary(grouping: l, by: \.day).map { day, lines in
            DailyUsage(day: day, requests: lines.count,
                       promptTokens: lines.reduce(0) { $0 + $1.promptTokens },
                       outputTokens: lines.reduce(0) { $0 + $1.outputTokens })
        }.sorted { $0.day < $1.day }
    }

    static func percentile<T>(_ sorted: [T], _ p: Double) -> T? {
        guard !sorted.isEmpty else { return nil }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    static func deleteSummaries(of app: String) throws {
        try save(summaries().filter { $0.app != app })
    }
}
