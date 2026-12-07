import AppKit
import ServiceManagement
import SwiftUI

@main
struct LocalAIManagerApp: App {
    @StateObject private var manager = Manager()

    var body: some Scene {
        Window("Local AI Manager", id: "main") {
            ContentView()
                .environmentObject(manager)
                .frame(minWidth: 760, minHeight: 520)
                .onAppear { manager.start() }
        }
        .defaultSize(width: 900, height: 680)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(manager)
                .onAppear { manager.start() }
        } label: {
            Image(systemName: manager.attentionCount > 0 ? "cpu.fill" : "cpu")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var manager: Manager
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
            Text(job.title + (job.detail.isEmpty ? "" : " — \(job.detail)"))
        }
        ForEach(manager.updatesAvailable, id: \.self) { Text("Update available: \($0)") }
        if let v = manager.ollamaUpdate { Text("Update available: Ollama \(v)") }
        Divider()
        Button("Open Local AI Manager") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        Button("Check for Updates") { Task { await manager.checkForUpdates() } }
            .disabled(manager.checkingUpdates)
        Toggle("Open at Login", isOn: $openAtLogin)
            .onChange(of: openAtLogin) { _, on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    manager.message = "Couldn't change Open at Login: \(error.localizedDescription)"
                    openAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }
}
