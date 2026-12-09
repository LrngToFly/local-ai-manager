import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var manager: Manager
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar()
            if let job = manager.job { JobPanel(job: job) }
            if let msg = manager.message {
                HStack(alignment: .top) {
                    Image(systemName: "info.circle")
                    Text(msg).textSelection(.enabled)
                    Spacer()
                    Button { manager.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.12))
            }
            Picker("", selection: $tab) {
                Text("Models and Apps").tag(0)
                Text("Usage").tag(2)
                Text("History").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 380)
            .padding(.vertical, 10)
            Divider()
            switch tab {
            case 0: OverviewView()
            case 2: UsageView()
            default: HistoryView()
            }
        }
    }
}

// MARK: - Header

struct HeaderBar: View {
    @EnvironmentObject var manager: Manager
    @State private var confirmOllama = false

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(manager.reachable ? .green : .red).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(manager.reachable ? "Ollama \(manager.ollamaVersion ?? "")" : "Ollama isn't running")
                    .font(.headline)
                if let v = manager.ollamaUpdate {
                    Text("Ollama \(v) is available").font(.caption).foregroundStyle(.orange)
                } else if let checked = manager.lastUpdateCheck {
                    Text("Checked for updates \(checked.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if manager.ollamaUpdate != nil {
                Button("Update Ollama…") { confirmOllama = true }.disabled(manager.job != nil)
            }
            Button {
                Task { await manager.checkForUpdates() }
            } label: {
                if manager.checkingUpdates { ProgressView().controlSize(.small) } else { Text("Check for Updates") }
            }
            .disabled(manager.checkingUpdates)
            Button { Task { await manager.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh")
        }
        .padding(14)
        .background(.bar)
        .confirmationDialog("Update Ollama to \(manager.ollamaUpdate ?? "")?", isPresented: $confirmOllama) {
            Button("Update and Check Apps") { manager.updateOllama() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            This runs “brew upgrade ollama” and restarts the shared Ollama server, so any app using it at \
            this moment loses its current request. Then it runs every app's AI check.
            Homebrew can't easily go back to the old version.
            """)
        }
    }
}

struct JobPanel: View {
    @EnvironmentObject var manager: Manager
    let job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProgressView().controlSize(.small)
                Text(job.title).font(.headline)
                if !job.detail.isEmpty { Text("— \(job.detail)").foregroundStyle(.secondary) }
                Spacer()
                if job.canCancel { Button("Stop") { manager.cancelJob() } }
            }
            if let f = job.fraction { ProgressView(value: f) }
            if !job.output.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(job.output.suffix(8000))
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 140)
                    .background(Color(nsColor: .textBackgroundColor))
                    .onChange(of: job.output) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
        .padding(12)
        .background(Color.yellow.opacity(0.08))
    }
}

// MARK: - Models and apps

struct OverviewView: View {
    @EnvironmentObject var manager: Manager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let err = manager.registryError {
                    Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if manager.mainModels.isEmpty {
                    Text(manager.reachable ? "No models are installed." : "Start Ollama to see its models: brew services start ollama")
                        .foregroundStyle(.secondary)
                }
                if manager.reachable { MemoryCard() }
                ForEach(manager.mainModels) { ModelCard(model: $0) }
                ForEach(manager.appsWithMissingModels, id: \.0.id) { app, missing in
                    Label("\(app.name) uses \(missing.joined(separator: ", ")), which isn't installed.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                RegistryFooter()
            }
            .padding(16)
        }
    }
}

struct ModelCard: View {
    @EnvironmentObject var manager: Manager
    let model: InstalledModel
    @State private var confirmUpdate = false
    @State private var confirmRollback = false
    @State private var confirmRemoveBackup = false

    var body: some View {
        let users = manager.apps(using: model.name)
        let backup = manager.backup(of: model)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.name).font(.title3.bold())
                Text(model.shortDigest).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .help("Version id (as in ollama list)")
                Spacer()
                remoteBadge
            }
            HStack(spacing: 14) {
                Label(ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file), systemImage: "internaldrive")
                if let since = manager.installedSince(model) {
                    Label("This version since \(since.formatted(date: .abbreviated, time: .shortened))", systemImage: "calendar")
                }
                memoryLabel
            }
            .font(.callout).foregroundStyle(.secondary)

            if users.isEmpty {
                Text("No registered app uses this model.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(users) { app in
                        AppRow(app: app)
                        if app.id != users.last?.id { Divider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }

            HStack {
                if !users.isEmpty {
                    Button("Test All Apps") { manager.test(users, title: "Checking apps that use \(model.name)") }
                        .disabled(manager.job != nil)
                }
                if case .updateAvailable = manager.remote[model.name] {
                    Button("Update…") { confirmUpdate = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(manager.job != nil)
                }
                Spacer()
                if let backup {
                    Text("Previous version kept: \(backup.shortDigest)")
                        .font(.caption).foregroundStyle(.secondary)
                    if backup.digest != model.digest {
                        Button("Go Back…") { confirmRollback = true }.disabled(manager.job != nil)
                    }
                    Button("Remove Backup…") { confirmRemoveBackup = true }.disabled(manager.job != nil)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
        .confirmationDialog("Update \(model.name)?", isPresented: $confirmUpdate) {
            Button("Update and Check Apps") { manager.update(model) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            1. The current version is kept as \(Manager.backupName(of: model.name)) so you can go back. \
            It shares files with the current version, so it takes almost no extra space.
            2. The new version is downloaded. Apps using \(model.name) right now keep working.
            3. Each app's AI check runs, one after another: \(users.map(\.name).joined(separator: ", ")). \
            This loads the model and can take several minutes.
            """)
        }
        .confirmationDialog("Go back to the previous \(model.name)?", isPresented: $confirmRollback) {
            Button("Go Back and Check Apps") { manager.rollBack(model) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.name) becomes version \(backup?.shortDigest ?? "") again, for every app. Then each app's AI check runs.")
        }
        .confirmationDialog("Remove \(backup?.name ?? "the backup")?", isPresented: $confirmRemoveBackup) {
            Button("Remove", role: .destructive) { if let backup { manager.removeBackup(backup) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won't be able to go back to version \(backup?.shortDigest ?? "") without downloading it again, if ollama.com still has it.")
        }
    }

    @ViewBuilder private var remoteBadge: some View {
        switch manager.remote[model.name] {
        case .upToDate:
            Label("Up to date", systemImage: "checkmark.seal").foregroundStyle(.green)
        case .updateAvailable(let id):
            Label("Update available (\(id))", systemImage: "arrow.down.circle.fill").foregroundStyle(.orange)
        case .unknown(let why):
            Label("Can't check: \(why)", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case nil:
            if manager.checkingUpdates { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder private var memoryLabel: some View {
        if let l = manager.loadedInfo(model.name) {
            let until = l.expiresAt.map { " until \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
            Label("In memory (\(ByteCountFormatter.string(fromByteCount: l.sizeInMemory, countStyle: .memory)))\(until)",
                  systemImage: "memorychip.fill")
                .foregroundStyle(.blue)
        } else {
            Label("Not in memory", systemImage: "memorychip")
        }
    }
}

struct AppRow: View {
    @EnvironmentObject var manager: Manager
    let app: RegisteredApp
    @State private var switchTo: String?
    @State private var recordDays: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIcon.frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).font(.body.weight(.medium))
                    if app.background == true {
                        Text("runs in background").font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                }
                statusText.font(.callout)
                ForEach(manager.trials(of: app)) { trialRow($0) }
                usageSection
                if !app.folderExists {
                    Text("Folder not found: \(app.folder). Is its drive connected?").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if case .done(let e, _) = manager.status(of: app), let file = e.outputFile {
                Button("Output") { NSWorkspace.shared.open(URL(fileURLWithPath: file)) }
            }
            usageMenu
            modelMenu
            Button("Test") { manager.test([app], title: "Checking \(app.name)") }
                .disabled(manager.job != nil || app.check == nil)
                .help(app.check ?? "No check command registered")
        }
        .padding(10)
        .confirmationDialog("Switch \(app.name) to \(switchTo ?? "")?", isPresented: Binding(
            get: { switchTo != nil }, set: { if !$0 { switchTo = nil } })) {
            if let m = switchTo {
                if app.check != nil {
                    Button("Switch and Test") {
                        if manager.useModel(m, for: app), let updated = manager.apps.first(where: { $0.id == app.id }) {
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
    }

    // MARK: Usage recording

    @ViewBuilder private var usageSection: some View {
        if let r = manager.recordings[app.id] {
            HStack(spacing: 6) {
                Image(systemName: "record.circle").foregroundStyle(.purple)
                Text("Recording usage until \(r.capture.until.formatted(date: .abbreviated, time: .shortened)) · "
                     + "\(r.count) request\(r.count == 1 ? "" : "s") so far")
                Button("Stop Now") { manager.finishRecording(app) }.controlSize(.mini)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(manager.latestUsage(of: app)) { u in
            VStack(alignment: .leading, spacing: 1) {
                Text(usageHeadline(u)).font(.caption.weight(.medium))
                Text(usageDetail(u)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if let share = u.largestShareOfContext, share > 0.9 {
                    Text("The largest request used \(Int(share * 100))% of the context size: longer inputs would be cut short.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func usageHeadline(_ u: UsageSummary) -> String {
        let perDay = Double(u.requests) / Double(max(u.days, 1))
        return "Usage \(u.firstDay) to \(u.lastDay) (\(u.days) day\(u.days == 1 ? "" : "s")) with \(u.model): "
            + "\(u.requests) request\(u.requests == 1 ? "" : "s")"
            + (u.days > 1 ? String(format: ", about %.0f a day", perDay) : "")
    }

    private func usageDetail(_ u: UsageSummary) -> String {
        var parts = ["Input typically \(tokens(u.promptMedian)) tokens, 9 in 10 under \(tokens(u.promptP90)), largest \(tokens(u.promptMax))"
                     + (u.contextSize.map { " of a \(tokens($0)) context" } ?? "")
                     + "; answers up to \(tokens(u.outputMax))."]
        var speed: [String] = []
        if let t = u.tokensPerSecondMedian { speed.append(String(format: "%.1f tokens a second", t)) }
        if let s = u.secondsMedian { speed.append("typically \(formatDuration(s)) a request") }
        if !speed.isEmpty { parts.append(speed.joined(separator: ", ").capitalizedFirst + ".") }
        let pct = u.requests > 0 ? Int((Double(u.coldLoads) / Double(u.requests) * 100).rounded()) : 0
        parts.append("Had to load the model first for \(u.coldLoads) (\(pct)%)"
                     + (u.loadSecondsMedian.map { ", about \(formatDuration($0)) each" } ?? "") + ".")
        return parts.joined(separator: " ")
    }

    private func tokens(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000).replacingOccurrences(of: ".0k", with: "k") : "\(n)"
    }

    private var usageMenu: some View {
        Menu {
            if manager.recordings[app.id] != nil {
                Button("Stop Recording Now") { manager.finishRecording(app) }
            } else {
                Section("Record usage for") {
                    ForEach([1, 7, 14, 30], id: \.self) { d in Button("\(d) day\(d == 1 ? "" : "s")…") { recordDays = d } }
                }
            }
            if !manager.latestUsage(of: app).isEmpty {
                Button("Delete Usage Summaries", role: .destructive) { manager.deleteUsage(of: app) }
            }
        } label: {
            Image(systemName: manager.recordings[app.id] != nil ? "chart.bar.fill" : "chart.bar")
        }
        .fixedSize()
        .help("Record how \(app.name) uses its model, as numbers only, for a few days")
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
    }

    private var otherModels: [String] {
        manager.mainModels.map(\.name).filter { $0 != app.currentModel }
    }

    /// Try the app's check with another installed model, or switch the app to it.
    private var modelMenu: some View {
        Menu {
            Section("Uses \(app.currentModel ?? "no model")") {}
            if otherModels.isEmpty {
                Text("No other model is installed")
            } else {
                Section("Try with (runs its check, changes nothing)") {
                    ForEach(otherModels, id: \.self) { m in
                        Button(m) { manager.tryModel(m, for: app) }.disabled(app.check == nil)
                    }
                }
                Section("Switch to") {
                    ForEach(otherModels, id: \.self) { m in Button("\(m)…") { switchTo = m } }
                }
            }
        } label: {
            Text(app.currentModel ?? "Model")
        }
        .fixedSize()
        .disabled(manager.job != nil)
        .help("The model \(app.name) uses. Try another one with its check, or switch to it.")
    }

    private func trialRow(_ t: HistoryEvent) -> some View {
        HStack(spacing: 6) {
            resultIcon(t.result).font(.caption)
            Text("Tried \(t.model ?? "?") \(t.at.formatted(date: .abbreviated, time: .shortened)): "
                 + resultWord(t.result).lowercased() + (t.seconds.map { " in \(formatDuration($0))" } ?? "")
                 + speedVersusCurrent(t))
                .font(.caption).foregroundStyle(.secondary)
            if let f = t.outputFile {
                Button("Output") { NSWorkspace.shared.open(URL(fileURLWithPath: f)) }.controlSize(.mini)
            }
            if let m = t.model, ["passed", "warnings"].contains(t.result ?? "") {
                Button("Switch…") { switchTo = m }.controlSize(.mini).disabled(manager.job != nil)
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

    @ViewBuilder private var statusIcon: some View {
        switch manager.status(of: app) {
        case .never: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .done(let e, let stale):
            if stale != nil { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
            else { resultIcon(e.result) }
        }
    }

    @ViewBuilder private var statusText: some View {
        switch manager.status(of: app) {
        case .never:
            Text(app.check == nil ? "No check registered" : "Not tested yet").foregroundStyle(.secondary)
        case .running:
            Text("Testing now…").foregroundStyle(.secondary)
        case .done(let e, let stale):
            VStack(alignment: .leading, spacing: 2) {
                Text("\(resultWord(e.result)) \(e.at.formatted(date: .abbreviated, time: .shortened))\(durationText(e))")
                    .foregroundStyle(stale == nil ? .primary : .secondary)
                if let s = e.summary { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if let m = e.metrics { Text(metricsLine(m, before: manager.previousTest(of: app, before: e)?.metrics))
                    .font(.caption).foregroundStyle(.secondary) }
                if let stale { Text("Needs a new test: \(stale).").font(.caption).foregroundStyle(.orange) }
            }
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
}

/// "During the check: …" for a test's metrics, with a note when memory use differs from the last check.
func metricsLine(_ m: CheckMetrics, before: CheckMetrics?) -> String {
    var parts = ["memory pressure \(m.peakPressure)"]
    if let b = m.peakModelBytes { parts.append("\(bytes(b)) of models in memory") }
    if let g = m.gpuAverage, let p = m.gpuPeak { parts.append(String(format: "GPU %.0f%% busy on average, peak %.0f%%", g, p)) }
    if let s = m.swapGrowthBytes, s > 100 * 1024 * 1024 { parts.append("swap grew by \(bytes(s))") }
    var text = "During the check: " + parts.joined(separator: ", ") + "."
    if let now = m.peakModelBytes, let was = before?.peakModelBytes, was > 0,
       abs(Double(now - was)) / Double(was) > 0.1 {
        text += " Models took \(bytes(now)) of memory, was \(bytes(was)) last time."
    }
    return text
}

struct RegistryFooter: View {
    var body: some View {
        HStack {
            Text("Apps register in apps.json. Edit it to add an app; the window picks up changes within 20 seconds.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Show apps.json") { NSWorkspace.shared.activateFileViewerSelecting([Paths.registry]) }
                .controlSize(.small)
        }
    }
}

// MARK: - Shared bits

func resultWord(_ r: String?) -> String {
    switch r {
    case "passed": return "Passed"
    case "warnings": return "Passed with warnings"
    case "failed": return "Failed"
    case "skipped": return "Skipped"
    case "cancelled": return "Stopped"
    default: return r ?? "?"
    }
}

@ViewBuilder func resultIcon(_ r: String?) -> some View {
    switch r {
    case "passed": Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case "warnings": Image(systemName: "checkmark.circle.fill").foregroundStyle(.yellow)
    case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    default: Image(systemName: "minus.circle").foregroundStyle(.secondary)
    }
}

func formatDuration(_ s: Double) -> String {
    s < 60 ? "\(Int(s.rounded()))s" : "\(Int(s) / 60)m \(Int(s) % 60)s"
}
