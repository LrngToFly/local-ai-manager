import SwiftUI

/// Who is holding the Mac's memory right now. View only: the manager never unloads a model, because
/// another app may be about to use it. Ollama unloads it by itself when its time is up.
struct MemoryCard: View {
    @EnvironmentObject var manager: Manager
    /// Ollama keeps a model loaded for 5 minutes after the last request unless an app asks for longer.
    private static let usualHold: TimeInterval = 5 * 60

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            card(now: context.date)
        }
    }

    private func card(now: Date) -> some View {
        let ram = SystemStats.physicalMemory
        let held = manager.loaded.reduce(Int64(0)) { $0 + $1.sizeInMemory }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Memory", systemImage: "memorychip").font(.headline)
                Spacer()
                pressureBadge
            }
            if manager.loaded.isEmpty {
                Text("No model is in memory. Apps load one when they have work, and Ollama frees it afterwards.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ProgressView(value: min(Double(held) / Double(max(ram, 1)), 1)) {
                    Text("Models in memory: \(bytes(held)) of this Mac's \(bytes(ram))").font(.callout)
                }
                ForEach(manager.loaded, id: \.name) { row($0, now: now) }
                ForEach(manager.duplicateLoaded, id: \.0) { a, b in
                    Label("\(a) and \(b) are the same files but both loaded, so memory holds two copies. "
                          + "Using a backup name with an app causes this.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if let swap = manager.swapUsed, swap > 512 * 1024 * 1024 {
                Text("The Mac is using \(bytes(swap)) of swap, meaning memory has run short at some point.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private func row(_ m: LoadedModel, now: Date) -> some View {
        let users = manager.apps(usingNow: m.name)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(m.name).font(.body.weight(.medium))
                Text(bytes(m.sizeInMemory)).foregroundStyle(.secondary)
                Spacer()
                if let until = m.expiresAt {
                    let left = until.timeIntervalSince(now)
                    Text(left > 0 ? "frees \(until.formatted(date: .omitted, time: .shortened)) (in \(minutes(left)))"
                                  : "freeing now")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let until = m.expiresAt, until.timeIntervalSince(now) > Self.usualHold + 30 {
                Text("Held longer than Ollama's usual 5 minutes, so an app probably asked to keep it loaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if users.isEmpty {
                Text("No registered app is set to use this model.").font(.caption).foregroundStyle(.orange)
            } else {
                Text("Apps set to use it: " + users.map { $0.name + ($0.background == true ? " (background)" : "") }
                    .joined(separator: ", ") + ". Ollama doesn't say which one loaded it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var pressureBadge: some View {
        switch manager.memoryPressure {
        case .normal: Label("Pressure normal", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .warning: Label("Pressure high", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
        case .critical: Label("Pressure critical", systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }

    private func minutes(_ s: TimeInterval) -> String {
        s < 90 ? "under a minute" : "\(Int((s / 60).rounded())) min"
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .memory) }
