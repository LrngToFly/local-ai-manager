import AppKit
import ServiceManagement
import SwiftUI

/// What the window shows: a page in the sidebar, and the check output open in a sheet.
enum Page: Hashable {
    case models
    case families
    case app(String)
    case usage
    case history
}

/// A check's output to show, and optionally the earlier run of the same check to compare it with.
struct OutputRequest: Identifiable {
    var title: String
    var path: String
    var earlierPath: String?
    var id: String { path }
}

@MainActor
final class Navigation: ObservableObject {
    @Published var page: Page? = .models
    @Published var output: OutputRequest?

    func showOutput(of event: HistoryEvent, manager: Manager) {
        guard let path = event.outputFile else { return }
        let title = "\(event.appName ?? event.app ?? "Ollama") · \(event.at.formatted(date: .abbreviated, time: .shortened))"
        output = OutputRequest(title: title, path: path, earlierPath: manager.earlierOutput(before: event)?.outputFile)
    }
}

@main
struct LocalAIManagerApp: App {
    @StateObject private var manager = Manager()
    @StateObject private var nav = Navigation()

    var body: some Scene {
        Window("Local AI Manager", id: "main") {
            ContentView()
                .environmentObject(manager)
                .environmentObject(nav)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear { manager.start() }
        }
        .defaultSize(width: 1040, height: 720)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await manager.refresh() } }
                    .keyboardShortcut("r")
            }
            CommandMenu("Checks") {
                Button("Test Every App") { manager.testAll() }
                    .keyboardShortcut("t")
                    .disabled(manager.job != nil || manager.apps.isEmpty)
                Button("Test Apps That Need It") { manager.testNeeded() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(manager.job != nil || manager.appsNeedingTest.isEmpty)
                Button("Stop") { manager.cancelJob() }
                    .keyboardShortcut(".")
                    .disabled(manager.job?.canCancel != true)
                Divider()
                Button("Check for Updates") { Task { await manager.checkForUpdates() } }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(manager.checkingUpdates)
            }
        }

        Settings {
            SettingsView().environmentObject(manager)
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(manager)
                .environmentObject(nav)
                .onAppear { manager.start() }
        } label: {
            Image(systemName: manager.attentionCount > 0 ? "cpu.fill" : "cpu")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var manager: Manager
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Toggle("Open at login", isOn: $openAtLogin)
                .onChange(of: openAtLogin) { _, on in setOpenAtLogin(on, manager: manager) { openAtLogin = $0 } }
            Toggle("Re-test apps by myself while you're away", isOn: $manager.autoRetest)
            Text("""
            When a model or Ollama changes, the apps that use it need a new test. With this on, the manager runs \
            those checks itself once the screen is locked or the Mac has been idle for 10 minutes, if memory \
            pressure is normal and nothing else is running. Each app at most once every 6 hours. You get a \
            notification with the results.
            """)
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Check output kept") {
                Text("The newest \(Outputs.keepPerApp) per app · now \(manager.outputsSize.files) files, \(bytes(manager.outputsSize.bytes))")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
func setOpenAtLogin(_ on: Bool, manager: Manager, revert: (Bool) -> Void) {
    do {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
        manager.message = "Couldn't change Open at Login: \(error.localizedDescription)"
        revert(SMAppService.mainApp.status == .enabled)
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation
    @Environment(\.openWindow) private var openWindow
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        if !manager.reachable {
            Text("Ollama isn't running")
        } else {
            Text("Ollama \(manager.ollamaVersion ?? "")")
            ForEach(manager.mainModels) { m in
                Text("\(m.name)\(manager.loadedInfo(m.name) != nil ? " · in memory" : "")")
            }
        }
        if let job = manager.job {
            Divider()
            Text(job.title + (job.fraction.map { " (\(Int($0 * 100))%)" } ?? ""))
            if !job.detail.isEmpty { Text(job.detail) }
            if job.canCancel { Button("Stop") { manager.cancelJob() } }
        }
        ForEach(manager.updatesAvailable, id: \.self) { Text("Update available: \($0)") }
        if manager.newFamilyModelCount > 0 {
            Button("New in your model families: \(manager.newFamilyModelCount)") { open(.families) }
        }
        if let v = manager.ollamaUpdate { Text("Update available: Ollama \(v)") }
        if !manager.apps.isEmpty {
            Divider()
            Section("Apps") {
                ForEach(manager.apps) { app in
                    Button("\(statusSymbol(app))  \(app.name)") { open(.app(app.id)) }
                }
            }
        }
        Divider()
        Button("Open Local AI Manager") { open(nil) }
        Button("Test Apps That Need It (\(manager.appsNeedingTest.count))") { manager.testNeeded() }
            .disabled(manager.job != nil || manager.appsNeedingTest.isEmpty)
        Button("Check for Updates") { Task { await manager.checkForUpdates() } }
            .disabled(manager.checkingUpdates)
        Toggle("Re-test While I'm Away", isOn: $manager.autoRetest)
        Toggle("Open at Login", isOn: $openAtLogin)
            .onChange(of: openAtLogin) { _, on in setOpenAtLogin(on, manager: manager) { openAtLogin = $0 } }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }

    private func open(_ page: Page?) {
        if let page { nav.page = page }
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    /// A menu can't show coloured icons, so a symbol character stands for the status.
    private func statusSymbol(_ app: RegisteredApp) -> String {
        switch manager.status(of: app) {
        case .running: return "⏳"
        case .never: return app.hasCheck ? "○" : "–"
        case .done(let e, let stale):
            if stale != nil { return "⚠️" }
            switch e.result {
            case "passed": return "✅"
            case "warnings": return "🟡"
            case "failed": return "❌"
            default: return "–"
            }
        }
    }
}
