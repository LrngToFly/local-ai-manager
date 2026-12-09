import AppKit
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var manager: Manager
    @State private var filter = 0

    private var events: [HistoryEvent] {
        manager.history.reversed().filter { e in
            switch filter {
            case 1: return e.kind != .test
            case 2: return e.kind == .test
            default: return true
            }
        }
    }

    private var days: [(Date, [HistoryEvent])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: events) { cal.startOfDay(for: $0.at) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.at > $1.at }) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $filter) {
                    Text("Everything").tag(0)
                    Text("Model and Ollama versions").tag(1)
                    Text("Tests").tag(2)
                }
                .frame(width: 340)
                Spacer()
                Text("Check output: \(manager.outputsSize.files) files, \(bytes(manager.outputsSize.bytes)) (the newest \(Outputs.keepPerApp) per app are kept)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Show Log File") { NSWorkspace.shared.activateFileViewerSelecting([Paths.history]) }
            }
            .padding(12)
            Divider()
            if events.isEmpty {
                Spacer()
                Text("Nothing logged yet.").foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    ForEach(days, id: \.0) { day, items in
                        Section(day.formatted(date: .complete, time: .omitted)) {
                            ForEach(items) { HistoryRow(event: $0) }
                        }
                    }
                }
            }
        }
    }
}

struct HistoryRow: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var nav: Navigation
    let event: HistoryEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Spacer()
            if let file = event.outputFile, FileManager.default.fileExists(atPath: file) {
                Button("Output") {
                    if event.kind == .test { nav.showOutput(of: event, manager: manager) }
                    else { nav.output = OutputRequest(title: title, path: file) }
                }
                .controlSize(.small)
            }
            Text(event.at.formatted(date: .omitted, time: .shortened))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 3)
    }

    private var who: String {
        switch event.by {
        case "outside": return " (noticed; changed outside the manager)"
        default: return ""
        }
    }

    private var title: String {
        let m = event.model ?? "?"
        switch event.kind {
        case .firstSeen: return "\(m) version \(event.to ?? "?") was installed when the manager started keeping track"
        case .modelAdded: return "\(m) was installed: version \(event.to ?? "?")\(who)"
        case .modelChanged: return "\(m) updated: \(event.from ?? "?") → \(event.to ?? "?")\(who)"
        case .modelRemoved: return "\(m) was removed\(who)"
        case .ollamaChanged:
            if event.from == nil { return "Ollama \(event.to ?? "?") was installed when the manager started keeping track" }
            return "Ollama updated: \(event.from ?? "?") → \(event.to ?? "?")\(who)"
        case .backupMade: return "Kept \(m) (version \(event.to ?? "?")) as a backup"
        case .backupRemoved: return "Backup \(m) removed\(who)"
        case .rolledBack: return "\(m) went back: \(event.from ?? "?") → \(event.to ?? "?")"
        case .updateFailed: return "Update of \(event.model ?? "Ollama") didn't finish"
        case .usageRecording:
            return "\(event.appName ?? event.app ?? "?"): " + (event.summary ?? "usage recording")
        case .modelChosen:
            let to = event.to ?? "?"
            let how = event.summary == nil ? "switched to \(to)" : "went back to its default, \(to)"
            return "\(event.appName ?? event.app ?? "?") \(how)" + (event.from.map { " (was \($0))" } ?? "")
        case .test:
            let tried = event.trial == true ? " tried \(m)," : ""
            var s = "\(event.appName ?? event.app ?? "?"):\(tried) \(resultWord(event.result).lowercased())"
            if let sec = event.seconds { s += " in \(formatDuration(sec))" }
            if event.automatic == true { s += " (while you were away)" }
            return s
        }
    }

    private var detail: String? {
        switch event.kind {
        case .test:
            var parts: [String] = []
            if let d = event.digests, !d.isEmpty {
                parts.append(d.keys.sorted().map { "\($0) \(d[$0]!)" }.joined(separator: ", "))
            }
            if let o = event.ollama { parts.append("Ollama \(o)") }
            var text = parts.isEmpty ? "" : "Tested with " + parts.joined(separator: ", ")
            if let m = event.metrics { text += (text.isEmpty ? "" : "\n") + metricsLine(m, before: nil) }
            if let s = event.summary { text += (text.isEmpty ? "" : "\n") + s }
            if event.modelReport == "missing" { text += (text.isEmpty ? "" : "\n") + "Its output didn't say which model it used." }
            return text.isEmpty ? nil : text
        case .usageRecording, .modelChosen:
            return nil
        default:
            return event.summary
        }
    }

    @ViewBuilder private var icon: some View {
        switch event.kind {
        case .test: resultIcon(event.result)
        case .modelChanged, .ollamaChanged: Image(systemName: "arrow.up.circle.fill").foregroundStyle(.blue)
        case .firstSeen, .modelAdded: Image(systemName: "plus.circle.fill").foregroundStyle(.blue)
        case .modelRemoved, .backupRemoved: Image(systemName: "trash.circle").foregroundStyle(.secondary)
        case .backupMade: Image(systemName: "archivebox").foregroundStyle(.secondary)
        case .rolledBack: Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(.orange)
        case .updateFailed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .modelChosen: Image(systemName: "arrow.triangle.swap").foregroundStyle(.blue)
        case .usageRecording: Image(systemName: "chart.bar.doc.horizontal").foregroundStyle(.purple)
        }
    }
}
