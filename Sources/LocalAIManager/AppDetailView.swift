import AppKit
import Charts
import SwiftUI

/// Everything about one app: its entry, its last check, trials of other models, how long its checks took,
/// and its recorded usage.
struct AppDetailView: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation
    let app: RegisteredApp
    @State private var switchTo: String?
    @State private var confirmDefault = false
    @State private var recordDays: Int?
    @State private var confirmDeleteSummaries = false
    @State private var confirmDiscard = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                problems
                lastCheck
                if !manager.trials(of: app).isEmpty { trials }
                checkTimes
                usage
                recentChecks
            }
            .padding(18)
        }
        .confirmationDialog("Switch \(app.name) to \(switchTo ?? "")?", isPresented: Binding(
            get: { switchTo != nil }, set: { if !$0 { switchTo = nil } })) {
            if let m = switchTo {
                if app.hasCheck {
                    Button("Switch and Test") {
                        if manager.useModel(m, for: app), let updated = manager.app(app.id) {
                            manager.test([updated], title: "Checking \(app.name) with \(m)")
                        }
                    }
                }
                Button("Switch") { manager.useModel(m, for: app) }
            }
            Button("Cancel", role: .cancel) { switchTo = nil }
        } message: {
            Text("""
            \(app.name) reads its model from the manager: \(app.background == true ? "its next batch of work" : "its next request") \
            uses \(switchTo ?? ""). An app that hasn't been changed to read it keeps \(app.currentModel ?? "its own model") \
            until it is. Using two different models at once can mean two in memory, or loading one after the other.
            """)
        }
        .confirmationDialog("Go back to \(app.name)'s own default, \(app.defaultModel ?? "")?", isPresented: $confirmDefault) {
            if app.hasCheck {
                Button("Use Default and Test") {
                    if manager.useDefault(for: app), let updated = manager.app(app.id) {
                        manager.test([updated], title: "Checking \(app.name) with its default")
                    }
                }
            }
            Button("Use Default") { manager.useDefault(for: app) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The manager's choice is removed from apps.json, so \(app.name) uses the first model in its list again.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.name).font(.title2.bold())
                    if app.background == true { BackgroundBadge() }
                }
                HStack(spacing: 6) {
                    Text(app.folder).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    if app.folderExists {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([app.folderURL]) } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless).help("Show in Finder")
                        .accessibilityLabel("Show in Finder")
                    }
                }
                if let check = app.check {
                    Text("Check: \(check)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let notes = app.notes { Text(notes).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            modelMenu
            Button("Test") { manager.test([app], title: "Checking \(app.name)") }
                .buttonStyle(.borderedProminent)
                .disabled(manager.job != nil || !app.hasCheck)
                .help(app.check ?? "No check command registered")
        }
    }

    private var otherModels: [String] {
        manager.mainModels.map(\.name).filter { $0 != app.currentModel }
    }

    /// Try the app's check with another installed model, or switch the app to it.
    private var modelMenu: some View {
        Menu {
            Section(app.model == nil ? "Uses its default, \(app.currentModel ?? "no model")"
                                     : "Uses \(app.currentModel ?? "?"), chosen here") {}
            if app.model != nil, let d = app.defaultModel {
                Button("Use Its Default (\(d))…") { confirmDefault = true }
            }
            if otherModels.isEmpty {
                Text("No other model is installed")
            } else {
                Section("Try with (runs its check, changes nothing)") {
                    ForEach(otherModels, id: \.self) { m in
                        Button(m) { manager.tryModel(m, for: app) }.disabled(!app.hasCheck)
                    }
                }
                Section("Switch to") {
                    ForEach(otherModels, id: \.self) { m in Button("\(m)…") { switchTo = m } }
                }
            }
        } label: {
            Label(app.currentModel ?? "Model", systemImage: "cpu")
        }
        .fixedSize()
        .disabled(manager.job != nil)
        .help("The model \(app.name) uses. Try another one with its check, or switch to it.")
    }

    // MARK: Problems

    @ViewBuilder private var problems: some View {
        let list = manager.problems(of: app)
        if !list.isEmpty {
            section("Its entry in apps.json") {
                ForEach(list, id: \.self) { p in
                    Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
        if let bad = manager.usageProblems[app.id] {
            section("Recorded usage holds more than numbers") {
                ForEach(bad, id: \.self) { p in Label(p, systemImage: "hand.raised.fill").foregroundStyle(.red) }
                Text("Usage lines may hold only the model's name, the day and numbers. The app's recording code needs a fix.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Delete Recorded Lines and Stop Recording…", role: .destructive) { confirmDiscard = true }
            }
            .confirmationDialog("Delete \(app.name)'s recorded lines?", isPresented: $confirmDiscard) {
                Button("Delete", role: .destructive) { manager.discardRecording(app) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The lines are deleted without a summary and recording stops. This can't be undone.")
            }
        }
    }

    // MARK: Last check

    @ViewBuilder private var lastCheck: some View {
        section("Last check") {
            switch manager.status(of: app) {
            case .never:
                Text(app.hasCheck ? "Not tested yet." : "No check command is registered, so it can't be tested.")
                    .foregroundStyle(.secondary)
            case .running:
                Label("Testing now…", systemImage: "hourglass").foregroundStyle(.secondary)
            case .done(let e, let stale):
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        resultIcon(e.result)
                        Text("\(resultWord(e.result)) \(e.at.formatted(date: .abbreviated, time: .shortened))\(durationText(e))")
                            .font(.body.weight(.medium))
                        if e.automatic == true { Text("while you were away").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if e.outputFile != nil { Button("Output") { nav.showOutput(of: e, manager: manager) } }
                    }
                    if let m = e.testedModel { Text("With \(m)").font(.callout).foregroundStyle(.secondary) }
                    if let s = e.summary { Text(s).font(.callout).textSelection(.enabled) }
                    modelReportLine(e)
                    if let m = e.metrics {
                        Text(metricsLine(m, before: manager.previousTest(of: app, before: e)?.metrics))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let stale {
                        Label("Needs a new test: \(stale).", systemImage: "exclamationmark.circle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    @ViewBuilder private func modelReportLine(_ e: HistoryEvent) -> some View {
        switch e.modelReport {
        case "matched":
            Label("Its output names \(e.reportedModel ?? "the model"), the model it was asked to use.", systemImage: "checkmark")
                .font(.caption).foregroundStyle(.secondary)
        case "missing":
            Label("Its output doesn't say which model it used, so the manager can't tell whether it read LOCAL_AI_MODEL. "
                  + "Checks should print the model and where the choice came from.", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.orange)
        case "other":
            Label("It used \(e.reportedModel ?? "another model") instead of \(e.model ?? "the one asked for"). "
                  + "The app may not read LOCAL_AI_MODEL, so Try with… and Switch to don't reach it.", systemImage: "xmark.octagon")
                .font(.caption).foregroundStyle(.red)
        default:
            EmptyView()
        }
    }

    private func durationText(_ e: HistoryEvent) -> String {
        guard let s = e.seconds else { return "" }
        var text = " · took \(formatDuration(s))"
        if let prev = manager.previousTest(of: app, before: e), let p = prev.seconds, p > 0 {
            let ratio = s / p
            if ratio > 1.25 { text += String(format: " (%.1f× slower than before)", ratio) }
            else if ratio < 0.8 { text += String(format: " (%.1f× faster than before)", 1 / ratio) }
        }
        return text
    }

    // MARK: Trials

    private var trials: some View {
        section("Other models tried") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Model"); Text("When"); Text("Result"); Text("Took"); Text("")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(manager.trials(of: app)) { t in
                    GridRow {
                        Text(t.model ?? "?")
                        Text(t.at.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        HStack(spacing: 4) { resultIcon(t.result); Text(resultWord(t.result)) }
                        Text((t.seconds.map(formatDuration) ?? "–") + speedVersusCurrent(t)).foregroundStyle(.secondary)
                        HStack {
                            if t.outputFile != nil { Button("Output") { nav.showOutput(of: t, manager: manager) }.controlSize(.small) }
                            if let m = t.model, ["passed", "warnings"].contains(t.result ?? "") {
                                Button("Switch…") { switchTo = m }.controlSize(.small).disabled(manager.job != nil)
                            }
                        }
                    }
                }
            }
        }
    }

    private func speedVersusCurrent(_ t: HistoryEvent) -> String {
        guard let s = t.seconds, case .done(let e, _) = manager.status(of: app), let c = e.seconds, c > 0, s > 0 else { return "" }
        let ratio = s / c
        if ratio > 1.25 { return String(format: " (%.1f× slower than %@)", ratio, e.model ?? "now") }
        if ratio < 0.8 { return String(format: " (%.1f× faster than %@)", 1 / ratio, e.model ?? "now") }
        return ""
    }

    // MARK: Check times

    private struct TimePoint: Identifiable {
        var id: UUID
        var at: Date
        var seconds: Double
        var model: String
    }

    @ViewBuilder private var checkTimes: some View {
        let points = manager.checkTimes(of: app).map {
            TimePoint(id: $0.id, at: $0.at, seconds: $0.seconds ?? 0, model: $0.testedModel ?? "?")
        }
        if points.count >= 2 {
            section("How long its check took") {
                Text("Passed checks only, per model. A jump after an update is worth a look.")
                    .font(.caption).foregroundStyle(.secondary)
                Chart(points) { p in
                    LineMark(x: .value("When", p.at), y: .value("Minutes", p.seconds / 60))
                        .foregroundStyle(by: .value("Model", p.model))
                    PointMark(x: .value("When", p.at), y: .value("Minutes", p.seconds / 60))
                        .foregroundStyle(by: .value("Model", p.model))
                }
                .chartYAxisLabel("minutes")
                .frame(height: 160)
            }
        }
    }

    // MARK: Usage

    private var usage: some View {
        section("Usage") {
            HStack {
                if let r = manager.recordings[app.id] {
                    Label("Recording until \(r.capture.until.formatted(date: .abbreviated, time: .shortened)) · "
                          + "\(r.count) request\(r.count == 1 ? "" : "s") so far", systemImage: "record.circle")
                        .foregroundStyle(.purple)
                    Spacer()
                    Button("Stop Now") { manager.finishRecording(app) }
                } else {
                    Text("Not recording.").foregroundStyle(.secondary)
                    Spacer()
                    Menu("Record Usage") {
                        ForEach([1, 7, 14, 30], id: \.self) { d in Button("For \(d) day\(d == 1 ? "" : "s")…") { recordDays = d } }
                    }
                    .fixedSize()
                    .help("Record how \(app.name) uses its model, as numbers only, for a few days")
                }
                if !manager.latestUsage(of: app).isEmpty {
                    Button("Delete Summaries…", role: .destructive) { confirmDeleteSummaries = true }
                }
            }
            if let r = manager.recordings[app.id], r.count == 0, let started = r.capture.started,
               Date().timeIntervalSince(started) > 24 * 3600 {
                Text("Nothing recorded in the first day. If \(app.name) has been in use, it may not support recording yet.")
                    .font(.caption).foregroundStyle(.orange)
            }
            ForEach(manager.latestUsage(of: app)) { UsageTable(summary: $0) }
        }
        .confirmationDialog("Record \(app.name)'s usage for \(recordDays ?? 0) days?", isPresented: Binding(
            get: { recordDays != nil }, set: { if !$0 { recordDays = nil } })) {
            Button("Start Recording") { if let d = recordDays { manager.startRecording(app, days: d) } }
            Button("Cancel", role: .cancel) { recordDays = nil }
        } message: {
            Text("""
            Each AI request adds one line of numbers: the model, tokens in and out, how long it took, whether the \
            model had to load, and the date (to the day). No prompts, answers, file names or titles. \
            Recording stops by itself after \(recordDays ?? 0) days, even if this app isn't open; then the lines \
            become one summary and are deleted. Only your user account can read them. \
            Apps record only after they've been changed to support it.
            """)
        }
        .confirmationDialog("Delete \(app.name)'s usage summaries?", isPresented: $confirmDeleteSummaries) {
            Button("Delete", role: .destructive) { manager.deleteUsage(of: app) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every kept summary of \(app.name)'s usage is deleted, and its days leave the Usage charts. This can't be undone.")
        }
    }

    // MARK: Recent checks

    @ViewBuilder private var recentChecks: some View {
        let list = Array(manager.tests(of: app).prefix(10))
        if !list.isEmpty {
            section("Recent checks") {
                ForEach(list) { e in
                    HStack(spacing: 8) {
                        resultIcon(e.result)
                        Text(e.at.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                        Text(e.testedModel ?? "").foregroundStyle(.secondary)
                        if e.trial == true { Text("tried").font(.caption).foregroundStyle(.secondary) }
                        if e.automatic == true { Text("while away").font(.caption).foregroundStyle(.secondary) }
                        Text(resultWord(e.result).lowercased() + (e.seconds.map { " in \(formatDuration($0))" } ?? ""))
                        Spacer()
                        if let f = e.outputFile, FileManager.default.fileExists(atPath: f) {
                            Button("Output") { nav.showOutput(of: e, manager: manager) }.controlSize(.small)
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
    }
}

/// One usage summary as a small table.
struct UsageTable: View {
    let summary: UsageSummary

    var body: some View {
        let u = summary
        VStack(alignment: .leading, spacing: 6) {
            Text("\(u.firstDay) to \(u.lastDay) · \(u.days) day\(u.days == 1 ? "" : "s") · \(u.model)")
                .font(.callout.weight(.medium))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("Requests", "\(u.requests)" + (u.days > 1 ? String(format: ", about %.0f a day", Double(u.requests) / Double(u.days)) : ""))
                row("Input tokens", "typically \(tokens(u.promptMedian)), 9 in 10 under \(tokens(u.promptP90)), largest \(tokens(u.promptMax))")
                row("Answer tokens", "typically \(tokens(u.outputMedian)), largest \(tokens(u.outputMax))")
                if let c = u.contextSize {
                    let share = u.largestShareOfContext ?? 0
                    GridRow {
                        Text("Context").foregroundStyle(.secondary)
                        Text("\(tokens(c)) sent; the largest request used \(Int(share * 100))%"
                             + (share > 0.9 ? ": longer inputs would be cut short" : ""))
                            .foregroundStyle(share > 0.9 ? .orange : .primary)
                    }
                }
                if let t = u.tokensPerSecondMedian {
                    row("Speed", String(format: "%.1f tokens a second", t) + (u.secondsMedian.map { ", typically \(formatDuration($0)) a request" } ?? ""))
                }
                let pct = u.requests > 0 ? Int((Double(u.coldLoads) / Double(u.requests) * 100).rounded()) : 0
                row("Loaded the model first", "\(u.coldLoads) (\(pct)%)" + (u.loadSecondsMedian.map { ", about \(formatDuration($0)) each" } ?? ""))
            }
            .font(.callout)
            .textSelection(.enabled)
        }
        .padding(.top, 4)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }
}
