import AppKit
import SwiftUI

/// A check's full output, with search, and what changed since the run before.
struct OutputSheet: View {
    let request: OutputRequest
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var earlier: String?
    @State private var search = ""
    @State private var compare = false
    @State private var changesOnly = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(request.title).font(.headline)
                Spacer()
                if earlier != nil {
                    Toggle("Compare with the run before", isOn: $compare)
                    if compare { Toggle("Only changes", isOn: $changesOnly) }
                }
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            .padding(12)
            if compare {
                Text("Lines that differ only in numbers (times, counts) count as unchanged. "
                     + "+ is new in this run, − was in the run before.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            Divider()
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shownLines) { line in
                        Text(line.marker + line.text)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(line.kind == .removed ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .background(line.kind.color)
                    }
                }
                .textSelection(.enabled)
                .padding(.vertical, 8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            Divider()
            HStack {
                Text("\(shownLines.count) line\(shownLines.count == 1 ? "" : "s")" + (search.isEmpty ? "" : " matching"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: request.path)])
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        // Smaller than the window's own minimum (860 × 560), so the sheet always fits inside it.
        .frame(minWidth: 600, idealWidth: 780, minHeight: 400, idealHeight: 520)
        .task {
            text = Self.read(request.path) ?? "The output file is gone: \(request.path)"
            earlier = request.earlierPath.flatMap(Self.read)
        }
    }

    private var allLines: [OutputLine] {
        let now = text.components(separatedBy: "\n")
        guard compare, let earlier else {
            return now.enumerated().map { OutputLine(id: $0.offset, text: $0.element, kind: .same) }
        }
        return OutputLine.compare(earlier.components(separatedBy: "\n"), now)
    }

    private var shownLines: [OutputLine] {
        var lines = allLines
        if compare && changesOnly { lines = lines.filter { $0.kind != .same } }
        if !search.isEmpty { lines = lines.filter { $0.text.localizedCaseInsensitiveContains(search) } }
        return lines
    }

    static func read(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

struct OutputLine: Identifiable, Equatable {
    enum Kind {
        case same, added, removed
        var color: Color {
            switch self {
            case .same: return .clear
            case .added: return .green.opacity(0.15)
            case .removed: return .red.opacity(0.12)
            }
        }
    }
    var id: Int
    var text: String
    var kind: Kind

    var marker: String {
        switch kind {
        case .same: return "  "
        case .added: return "+ "
        case .removed: return "− "
        }
    }

    /// Numbers masked, so a line whose only change is a time or a count compares as the same.
    static func shape(_ line: String) -> String {
        line.replacingOccurrences(of: #"\d+([.,:]\d+)*"#, with: "#", options: .regularExpression)
    }

    /// Both runs merged in order: unchanged lines once (as they are now), removed and added lines marked.
    static func compare(_ old: [String], _ new: [String]) -> [OutputLine] {
        let diff = new.map(shape).difference(from: old.map(shape))
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [OutputLine] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count && removed.contains(i) {
                out.append(OutputLine(id: out.count, text: old[i], kind: .removed)); i += 1
            } else if j < new.count && inserted.contains(j) {
                out.append(OutputLine(id: out.count, text: new[j], kind: .added)); j += 1
            } else if i < old.count && j < new.count {
                out.append(OutputLine(id: out.count, text: new[j], kind: .same)); i += 1; j += 1
            } else if j < new.count {
                out.append(OutputLine(id: out.count, text: new[j], kind: .added)); j += 1
            } else {
                out.append(OutputLine(id: out.count, text: old[i], kind: .removed)); i += 1
            }
        }
        return out
    }
}
