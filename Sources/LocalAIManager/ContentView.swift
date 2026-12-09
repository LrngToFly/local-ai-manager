import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            VStack(spacing: 0) {
                HeaderBar()
                if let job = manager.job { JobPanel(job: job) }
                if let msg = manager.message {
                    HStack(alignment: .top) {
                        Image(systemName: "info.circle")
                        Text(msg).textSelection(.enabled)
                        Spacer()
                        Button { manager.message = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .help("Dismiss")
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.12))
                }
                Divider()
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .sheet(item: $nav.output) { OutputSheet(request: $0) }
    }

    @ViewBuilder private var page: some View {
        switch nav.page ?? .models {
        case .models: ModelsPage()
        case .families: FamiliesView()
        case .app(let id):
            if let app = manager.app(id) {
                AppDetailView(app: app).id(id)
            } else {
                ContentUnavailableView("This app isn't in apps.json any more", systemImage: "questionmark.app")
            }
        case .usage: UsageView()
        case .history: HistoryView()
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation

    var body: some View {
        List(selection: $nav.page) {
            Label("Models", systemImage: "cpu").tag(Page.models)
            Label("Families", systemImage: "square.stack.3d.up")
                .badge(manager.newFamilyModelCount)
                .tag(Page.families)
            Label("Usage", systemImage: "chart.bar").tag(Page.usage)
            Label("History", systemImage: "clock.arrow.circlepath").tag(Page.history)
            Section("Apps") {
                ForEach(manager.apps) { app in
                    HStack(spacing: 8) {
                        AppStatusIcon(app: app).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.currentModel ?? "no model").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if manager.recordings[app.id] != nil {
                            Image(systemName: "record.circle").foregroundStyle(.purple).help("Recording usage")
                        }
                        if !manager.problems(of: app).isEmpty || manager.usageProblems[app.id] != nil {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                .help("Its entry or its recorded usage needs a look")
                        }
                    }
                    .tag(Page.app(app.id))
                }
                if manager.apps.isEmpty {
                    Text("No apps registered yet").foregroundStyle(.secondary)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    manager.testNeeded()
                } label: {
                    Label("Test Apps That Need It (\(manager.appsNeedingTest.count))", systemImage: "checkmark.circle.badge.questionmark")
                }
                .disabled(manager.job != nil || manager.appsNeedingTest.isEmpty)
                .help("Runs the check of every app that was never tested, or whose model or Ollama changed since (⇧⌘T)")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Paths.registry])
                } label: {
                    Label("Show apps.json", systemImage: "doc.text")
                }
                .help("Apps register in apps.json. The window picks up changes within 20 seconds.")
            }
            .buttonStyle(.borderless)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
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
                    HStack(spacing: 6) {
                        Text("Ollama \(v) is available").foregroundStyle(.orange)
                        if let url = Ollama.releaseNotesURL(v) { Link("What's new", destination: url) }
                    }
                    .font(.caption)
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
                .help("Refresh (⌘R)")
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
                if job.canCancel { Button("Stop") { manager.cancelJob() }.help("Stops the check and everything it started (⌘.)") }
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

// MARK: - Models page

struct ModelsPage: View {
    @EnvironmentObject var manager: Manager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                RegistryIssues()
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
            }
            .padding(16)
        }
    }
}

/// Problems with apps.json as a whole, and entries that were left out.
struct RegistryIssues: View {
    @EnvironmentObject var manager: Manager

    var body: some View {
        if let err = manager.registryError {
            VStack(alignment: .leading, spacing: 4) {
                Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("Showing the apps from the last time it could be read. Fix the file and the window picks it up within 20 seconds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !manager.registrySkipped.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("Some entries in apps.json were left out", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                ForEach(manager.registrySkipped, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
    }
}

struct ModelCard: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation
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
                if let url = Ollama.pageURL(of: model.name) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .help("Its page on ollama.com")
                        .accessibilityLabel("Open \(model.name) on ollama.com")
                }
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
            familyLine

            if users.isEmpty {
                Text("No registered app uses this model.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(users) { app in
                        AppLine(app: app, model: model.name)
                        if app.id != users.last?.id { Divider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }

            HStack {
                if !users.isEmpty {
                    Button("Test All Apps") { manager.test(users.filter(\.hasCheck), title: "Checking apps that use \(model.name)") }
                        .disabled(manager.job != nil || !users.contains(where: \.hasCheck))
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
            1. The new version is downloaded. Apps using \(model.name) right now keep working.
            2. If it really is new, the current version is kept as \(Manager.backupName(of: model.name)) so you can \
            go back (replacing an older backup). It shares files with the model, so it takes almost no extra space.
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

    /// Its family, anything new in it, and when ollama.com last changed the model.
    @ViewBuilder private var familyLine: some View {
        let entry = Families.libraryName(of: model.name).flatMap(manager.libraryModel)
        let family = manager.family(of: model)
        let new = family.flatMap { manager.newInFamilies[$0.name] } ?? []
        if entry != nil || family != nil {
            HStack(spacing: 14) {
                if let family {
                    Button {
                        nav.page = .families
                    } label: {
                        Label(new.isEmpty ? "\(family.name) family" : "\(family.name) family: \(new.map(\.name).joined(separator: ", ")) new on ollama.com",
                              systemImage: new.isEmpty ? "square.stack.3d.up" : "sparkles")
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(new.isEmpty ? Color.secondary : Color.orange)
                }
                if let updated = entry?.updated {
                    if Date().timeIntervalSince(updated) > Families.staleAfter {
                        Label("ollama.com hasn't updated it since \(updated.formatted(date: .abbreviated, time: .omitted))",
                              systemImage: "hourglass").foregroundStyle(.orange)
                    } else {
                        Label("Updated on ollama.com \(updated.formatted(date: .abbreviated, time: .omitted))", systemImage: "globe")
                    }
                }
            }
            .font(.callout).foregroundStyle(.secondary)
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

/// One app under a model: its status in a line, and a way to its page.
struct AppLine: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation
    let app: RegisteredApp
    let model: String

    var body: some View {
        HStack(spacing: 10) {
            AppStatusIcon(app: app).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name).font(.body.weight(.medium))
                    if app.background == true { BackgroundBadge() }
                }
                Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Test") { manager.test([app], title: "Checking \(app.name)") }
                .disabled(manager.job != nil || !app.hasCheck)
                .help(app.check ?? "No check command registered")
            Button("Details") { nav.page = .app(app.id) }
        }
        .padding(10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { nav.page = .app(app.id) }
    }

    private var statusLine: String {
        var parts: [String] = []
        if app.currentModel != model { parts.append("Lists it, but uses \(app.currentModel ?? "another model") now") }
        parts.append(shortStatus(manager.status(of: app), hasCheck: app.hasCheck))
        return parts.joined(separator: " · ")
    }
}

// MARK: - Shared bits

struct BackgroundBadge: View {
    var body: some View {
        Text("runs in background").font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }
}

struct AppStatusIcon: View {
    @EnvironmentObject var manager: Manager
    let app: RegisteredApp

    var body: some View {
        switch manager.status(of: app) {
        case .never: Image(systemName: "circle.dashed").foregroundStyle(.secondary).help("Not tested yet")
        case .running: ProgressView().controlSize(.small)
        case .done(let e, let stale):
            if stale != nil {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("Needs a new test")
            } else {
                resultIcon(e.result).help(resultWord(e.result))
            }
        }
    }
}

func shortStatus(_ status: TestStatus, hasCheck: Bool) -> String {
    switch status {
    case .never: return hasCheck ? "Not tested yet" : "No check registered"
    case .running: return "Testing now…"
    case .done(let e, let stale):
        let when = e.at.formatted(date: .abbreviated, time: .shortened)
        return stale == nil ? "\(resultWord(e.result)) \(when)" : "Needs a new test (last: \(resultWord(e.result).lowercased()) \(when))"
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

/// A different symbol for each result, not only a different colour.
@ViewBuilder func resultIcon(_ r: String?) -> some View {
    switch r {
    case "passed": Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case "warnings": Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
    case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    default: Image(systemName: "minus.circle").foregroundStyle(.secondary)
    }
}

func formatDuration(_ s: Double) -> String {
    s < 60 ? "\(Int(s.rounded()))s" : "\(Int(s) / 60)m \(Int(s) % 60)s"
}

func tokens(_ n: Int) -> String {
    n >= 1000 ? String(format: "%.1fk", Double(n) / 1000).replacingOccurrences(of: ".0k", with: "k") : "\(n)"
}
