import Foundation

// Usage recording. Off unless you turn it on for an app, for a set number of days.
//
//   usage/<app>.capture.json   {"until": ISO date}: the switch. Apps read it before each AI request.
//   usage/<app>.jsonl          one line of numbers per request, written by the app while recording is on:
//                              model, context size, tokens in and out, seconds, load seconds, tokens per
//                              second, and the date rounded to the day. No prompts, replies or names.
//   usage/<app>.ending.jsonl   the lines while the manager summarizes them (moved aside first, so an app
//                              appending at that moment doesn't lose a line or start a stray recording).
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
    /// The largest single request, input plus answer. Nil in summaries kept before this was added.
    var largestRequest: Int?

    /// How full the context got at most: the largest request over the context size.
    var largestShareOfContext: Double? {
        guard let c = contextSize, c > 0 else { return nil }
        // Older summaries only kept the largest input and the largest answer, which may come from different requests.
        return Double(largestRequest ?? (promptMax + outputMax)) / Double(c)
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
    static func endingFile(_ app: String) -> URL { folder.appendingPathComponent("\(app).ending.jsonl") }
    static let summariesFile = folder.appendingPathComponent("summaries.json")

    /// The only fields a line may have. Anything else (a title, a URL) shouldn't have been recorded.
    static let allowedFields: Set<String> = ["v", "day", "model", "numCtx", "promptTokens", "outputTokens",
                                            "seconds", "loadSeconds", "tokensPerSecond"]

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
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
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

    static func lines(in text: String) -> [UsageLine] {
        text.split(separator: "\n").compactMap { try? decoder.decode(UsageLine.self, from: Data($0.utf8)) }
    }

    static func lines(of app: String) -> [UsageLine] {
        guard let text = try? String(contentsOf: linesFile(app), encoding: .utf8) else { return [] }
        return lines(in: text)
    }

    /// What's wrong with recorded lines, if anything: fields that aren't allowed, values that aren't
    /// numbers, a day with a time. Empty when every line is as it should be.
    static func problems(in text: String) -> [String] {
        var out: [String] = []
        func note(_ s: String) { if !out.contains(s) { out.append(s) } }
        for raw in text.split(separator: "\n") where !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                note("A line isn't valid JSON."); continue
            }
            for key in obj.keys.sorted() where !allowedFields.contains(key) { note("A line has a field that isn't allowed: \"\(key)\".") }
            if let day = obj["day"] as? String {
                if day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) == nil {
                    note("A line's day isn't a plain date (YYYY-MM-DD), so it may hold a time.")
                }
            } else { note("A line has no day.") }
            if !(obj["model"] is String) { note("A line has no model name.") }
            for (key, value) in obj where allowedFields.contains(key) && key != "day" && key != "model" {
                if !(value is NSNumber) && !(value is NSNull) { note("A line's \"\(key)\" isn't a number.") }
            }
            if out.count >= 6 { break }
        }
        return out
    }

    static func lineCount(in text: String) -> Int {
        text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    static func summaries() -> [UsageSummary] {
        guard let data = try? Data(contentsOf: summariesFile) else { return [] }
        if let list = try? decoder.decode([UsageSummary].self, from: data) { return list }
        // Keep a damaged file aside rather than overwrite it with the next summary.
        let aside = folder.appendingPathComponent("summaries.damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: summariesFile, to: aside)
        return []
    }

    static func save(_ list: [UsageSummary]) throws {
        try write(encoder.encode(list), to: summariesFile)
    }

    /// Ends recording: summarizes the lines per model, keeps the summaries, deletes the lines and the switch.
    ///
    /// The switch goes first, so apps stop adding lines; then the lines are moved aside before they're read,
    /// so a line appended at that moment lands in what's summarized rather than being lost.
    static func finish(_ app: String, appName: String, started: Date?, ended: Date) throws -> [UsageSummary] {
        try? FileManager.default.removeItem(at: captureFile(app))
        let fm = FileManager.default
        let ending = endingFile(app)
        if fm.fileExists(atPath: linesFile(app).path) {
            if fm.fileExists(atPath: ending.path) {
                // Left from a finish that couldn't save: add the newer lines to it.
                if let more = try? Data(contentsOf: linesFile(app)), let h = try? FileHandle(forWritingTo: ending) {
                    h.seekToEndOfFile(); h.write(more); try? h.close()
                }
                try? fm.removeItem(at: linesFile(app))
            } else {
                try fm.moveItem(at: linesFile(app), to: ending)
            }
        }
        let text = (try? String(contentsOf: ending, encoding: .utf8)) ?? ""
        let made = summarize(lines(in: text), app: app, appName: appName, started: started, ended: ended)
        if !made.isEmpty { try save(summaries() + made) }
        try? fm.removeItem(at: ending)
        return made
    }

    /// One summary per model in the lines.
    static func summarize(_ lines: [UsageLine], app: String, appName: String, started: Date?, ended: Date) -> [UsageSummary] {
        let firstDay = started.map(dayFormat.string(from:)) ?? lines.map(\.day).min() ?? dayFormat.string(from: ended)
        let lastDay = dayFormat.string(from: min(ended, Date()))
        let days = max(1, (Calendar.current.dateComponents([.day], from: dayFormat.date(from: firstDay) ?? ended,
                                                            to: dayFormat.date(from: lastDay) ?? ended).day ?? 0) + 1)
        return Dictionary(grouping: lines, by: \.model).keys.sorted().map { model in
            summarize(lines.filter { $0.model == model }, app: app, appName: appName, model: model,
                      firstDay: firstDay, lastDay: lastDay, days: days)
        }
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
            daily: daily(l),
            largestRequest: l.map { $0.promptTokens + $0.outputTokens }.max())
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

    /// Deletes recorded lines without summarizing them (for lines that shouldn't have been recorded).
    static func deleteLines(of app: String) {
        try? FileManager.default.removeItem(at: linesFile(app))
        try? FileManager.default.removeItem(at: endingFile(app))
    }
}
