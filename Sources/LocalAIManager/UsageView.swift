import Charts
import SwiftUI

/// Charts of the usage you recorded (numbers only). Nothing here is recorded unless you turned
/// recording on for an app; finished recordings keep one total per day.
struct UsageView: View {
    @EnvironmentObject var manager: Manager

    private struct DayPoint: Identifiable {
        var id = UUID()
        var app: String
        var day: Date
        var tokens: Int
    }

    private struct ContextPoint: Identifiable {
        var id = UUID()
        var label: String
        var share: Double
        var promptMax: Int
        var context: Int
    }

    private struct SpeedPoint: Identifiable {
        var id = UUID()
        var label: String
        var tokensPerSecond: Double
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var dayPoints: [DayPoint] {
        var totals: [String: [Date: Int]] = [:]
        func add(_ app: String, _ list: [DailyUsage]) {
            for d in list {
                guard let date = Self.dayFormat.date(from: d.day) else { continue }
                totals[app, default: [:]][date, default: 0] += d.promptTokens + d.outputTokens
            }
        }
        for s in manager.usageSummaries { add(s.appName, s.daily ?? []) }
        for (id, list) in manager.liveDaily { add(manager.apps.first { $0.id == id }?.name ?? id, list) }
        return totals.flatMap { app, days in
            days.map { DayPoint(app: app, day: $0.key, tokens: $0.value) }
        }.sorted { $0.day < $1.day }
    }

    /// The latest finished summary per app and model.
    private var latest: [UsageSummary] {
        var seen = Set<String>()
        return manager.usageSummaries.reversed().filter { seen.insert($0.app + "|" + $0.model).inserted }
            .sorted { ($0.appName, $0.model) < ($1.appName, $1.model) }
    }

    private var contextPoints: [ContextPoint] {
        latest.compactMap { s in
            guard let share = s.largestShareOfContext, let c = s.contextSize else { return nil }
            return ContextPoint(label: "\(s.appName) · \(s.model)", share: share, promptMax: s.promptMax, context: c)
        }
    }

    private var speedPoints: [SpeedPoint] {
        latest.compactMap { s in
            s.tokensPerSecondMedian.map { SpeedPoint(label: "\(s.appName) · \(s.model)", tokensPerSecond: $0) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if dayPoints.isEmpty && latest.isEmpty {
                    emptyState
                } else {
                    if !dayPoints.isEmpty { tokensPerDay }
                    if !contextPoints.isEmpty { contextHeadroom }
                    if !speedPoints.isEmpty { speed }
                }
                if !manager.recordings.isEmpty {
                    Label("Recording is on for \(manager.recordings.count) app\(manager.recordings.count == 1 ? "" : "s"). "
                          + "Today's numbers appear here as they come in; the rest when recording ends.",
                          systemImage: "record.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No usage recorded yet").font(.headline)
            Text("Turn on recording on an app's page (Record Usage) and pick a number of days. "
                 + "The charts fill in with tokens per day, how close requests come to the context size, and speed.")
                .foregroundStyle(.secondary)
        }
    }

    /// Days between labels on the day axis, so a month of recordings doesn't run its labels together.
    private var labelEvery: Int {
        guard let first = dayPoints.first?.day, let last = dayPoints.last?.day else { return 1 }
        let span = (Calendar.current.dateComponents([.day], from: first, to: last).day ?? 0) + 1
        return span <= 14 ? 1 : span <= 28 ? 2 : 7
    }

    private var tokensPerDay: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tokens per day").font(.headline)
            Text("Input plus output, per app. Only days that were recorded.").font(.caption).foregroundStyle(.secondary)
            Chart(dayPoints) { p in
                BarMark(x: .value("Day", p.day, unit: .day), y: .value("Tokens", p.tokens))
                    .foregroundStyle(by: .value("App", p.app))
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: labelEvery)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                }
            }
            .frame(height: 200)
        }
    }

    private var contextHeadroom: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("How full the context got").font(.headline)
            Text("The largest single request (input plus answer) against the context size sent. Near 100% means longer inputs would be cut short.")
                .font(.caption).foregroundStyle(.secondary)
            Chart(contextPoints) { p in
                BarMark(x: .value("Share", min(p.share, 1.2)), y: .value("App", p.label))
                    .foregroundStyle(p.share > 0.9 ? Color.orange : Color.accentColor)
                    .annotation(position: .trailing) {
                        Text("\(Int(p.share * 100))%").font(.caption).foregroundStyle(.secondary)
                    }
                RuleMark(x: .value("Limit", 1.0)).foregroundStyle(.red.opacity(0.6)).lineStyle(StrokeStyle(dash: [4, 3]))
            }
            .chartXScale(domain: 0...1.3)
            .chartXAxis {
                AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d * 100))%") } }
                }
            }
            .frame(height: CGFloat(contextPoints.count) * 36 + 40)
        }
    }

    private var speed: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Speed").font(.headline)
            Text("Typical answer speed in tokens a second. Compare only the same model across recordings.")
                .font(.caption).foregroundStyle(.secondary)
            Chart(speedPoints) { p in
                BarMark(x: .value("Tokens a second", p.tokensPerSecond), y: .value("App", p.label))
                    .annotation(position: .trailing) {
                        Text(String(format: "%.1f", p.tokensPerSecond)).font(.caption).foregroundStyle(.secondary)
                    }
            }
            .frame(height: CGFloat(speedPoints.count) * 36 + 40)
        }
    }
}
