import AppKit
import SwiftUI

/// The Families page: the families you watch, what's new in each on ollama.com, and every model
/// each one matches, with when ollama.com last changed it.
struct FamiliesView: View {
    @EnvironmentObject var manager: Manager
    @State private var editing: FamilyEditRequest?
    @State private var checking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let err = manager.familiesError {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if let err = manager.libraryError {
                    Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !manager.libraryWarnings.isEmpty {
                    Label(manager.libraryWarnings.joined(separator: " "), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                suggestions
                if manager.families.isEmpty {
                    Text("You aren't watching any family yet.").foregroundStyle(.secondary)
                }
                ForEach(manager.families) { family in
                    FamilyCard(family: family) { editing = FamilyEditRequest(family: family) }
                }
            }
            .padding(16)
        }
        .sheet(item: $editing) { FamilyEditor(request: $0) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Model Families").font(.title2.bold())
                Spacer()
                Button {
                    checking = true
                    Task { await manager.checkFamilies(); checking = false }
                } label: {
                    if checking { ProgressView().controlSize(.small) } else { Text("Check ollama.com") }
                }
                .disabled(checking)
                Button("Add Family…") { editing = FamilyEditRequest(family: nil) }
            }
            Text("""
            Get told when ollama.com adds a model whose name fits a family you watch. Patterns use * for \
            anything: gemma* matches gemma5 and gemma4n; *gemma* also matches medgemma. Checked with the \
            update check, every 6 hours. Nothing is downloaded.
            """)
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let at = manager.libraryChecked {
                Text("ollama.com read \(at.formatted(.relative(presentation: .named))) · \(manager.library.count) models in its library")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        let list = Families.suggestions(installed: manager.mainModels.map(\.name), families: manager.families)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(list, id: \.model) { item in
                    HStack {
                        Image(systemName: "lightbulb").foregroundStyle(.yellow)
                        Text("\(item.model) isn't in a family. Watch \(item.family.name) (\(item.family.patterns.joined(separator: ", ")))?")
                        Spacer()
                        Button("Edit First…") { editing = FamilyEditRequest(family: item.family, isNew: true) }
                        Button("Watch") { manager.saveFamily(item.family) }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.08)))
        }
    }
}

struct FamilyCard: View {
    @EnvironmentObject var manager: Manager
    let family: ModelFamily
    var edit: () -> Void
    @State private var confirmRemove = false
    @State private var showAll = false

    var body: some View {
        let members = Families.members(of: family, in: manager.library)
        let new = manager.newInFamilies[family.name] ?? []
        let newNames = Set(new.map(\.name))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(family.name).font(.title3.bold())
                Text(family.patterns.joined(separator: ", "))
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Button("Edit…", action: edit)
                Button("Stop Watching…") { confirmRemove = true }
            }

            if !new.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("New on ollama.com", systemImage: "sparkles").font(.headline).foregroundStyle(.orange)
                        Spacer()
                        if new.count > 1 { Button("Mark All Seen") { manager.markSeen(nil, in: family.name) } }
                    }
                    ForEach(new, id: \.name) { item in
                        LibraryRow(model: manager.libraryModel(item.name) ?? LibraryModel(name: item.name),
                                   note: "Found \(item.since.formatted(date: .abbreviated, time: .omitted))") {
                            Button("Mark Seen") { manager.markSeen(item.name, in: family.name) }
                        }
                    }
                    Text("To try one, download a size that fits in memory with “ollama pull <name>:<size>” in Terminal, then try it with an app's check from the app's page.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
            }

            if manager.library.isEmpty {
                Text(manager.libraryError == nil ? "Reading ollama.com…" : "ollama.com's list isn't available, so the family's models can't be shown.")
                    .foregroundStyle(.secondary)
            } else if members.isEmpty {
                Text("No model on ollama.com matches these patterns.").foregroundStyle(.secondary)
            } else {
                let rest = members.filter { !newNames.contains($0.name) }
                let shown = showAll ? rest : Array(rest.prefix(6))
                VStack(spacing: 0) {
                    ForEach(shown) { m in
                        LibraryRow(model: m, note: nil) { EmptyView() }
                        if m.id != shown.last?.id { Divider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                if rest.count > 6 {
                    Button(showAll ? "Show Fewer" : "Show All \(rest.count)") { showAll.toggle() }.buttonStyle(.link)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
        .confirmationDialog("Stop watching \(family.name)?", isPresented: $confirmRemove) {
            Button("Stop Watching", role: .destructive) { manager.removeFamily(family) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's removed from watch.json. No model is removed.")
        }
    }
}

/// One model of ollama.com's library: name, what it is, sizes, when it last changed, and whether it's installed.
struct LibraryRow<Trailing: View>: View {
    @EnvironmentObject var manager: Manager
    let model: LibraryModel
    let note: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let installed = manager.mainModels.filter { Families.libraryName(of: $0.name) == model.name }.map(\.name)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let url = model.url { Link(model.name, destination: url).font(.body.weight(.medium)) }
                    else { Text(model.name).font(.body.weight(.medium)) }
                    if !installed.isEmpty { Badge(text: "installed: \(installed.joined(separator: ", "))", color: .green) }
                    if model.cloudOnly && Families.sizesReadable(in: manager.library) {
                        Badge(text: "cloud only", color: .secondary)
                    }
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                if !model.summary.isEmpty {
                    Text(model.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 12) {
                    if !model.sizes.isEmpty { Text("Sizes: " + model.sizes.joined(separator: ", ")) }
                    if !model.capabilities.isEmpty { Text(model.capabilities.joined(separator: " · ")) }
                    updatedText
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .padding(8)
    }

    @ViewBuilder private var updatedText: some View {
        if let d = model.updated {
            if Date().timeIntervalSince(d) > Families.staleAfter {
                Text("Not updated since \(d.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.orange)
            } else {
                Text("Updated \(d.formatted(date: .abbreviated, time: .omitted))")
            }
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

struct FamilyEditRequest: Identifiable {
    var family: ModelFamily?
    /// A suggestion being edited: saving adds it.
    var isNew = false
    let id = UUID()
}

/// Adds or edits a family, showing what its patterns match on ollama.com as you type.
struct FamilyEditor: View {
    @EnvironmentObject var manager: Manager
    @Environment(\.dismiss) private var dismiss
    let request: FamilyEditRequest
    @State private var name = ""
    @State private var patternsText = ""

    var body: some View {
        let patterns = Families.patterns(from: patternsText)
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let draft = ModelFamily(name: trimmed, patterns: patterns)
        let original = request.isNew ? nil : request.family?.name
        let clash = manager.families.contains { $0.name.lowercased() == trimmed.lowercased() && $0.name != original }
        let matches = Families.members(of: draft, in: manager.library)
        VStack(alignment: .leading, spacing: 12) {
            Text(original == nil ? "Watch a Family" : "Edit \(original!)").font(.title3.bold())
            Form {
                TextField("Name", text: $name, prompt: Text("Gemma"))
                TextField("Patterns", text: $patternsText, prompt: Text("gemma*, medgemma*"))
            }
            Text("Separate patterns with commas. * matches anything, ? one character. Case doesn't matter.")
                .font(.caption).foregroundStyle(.secondary)
            if clash { Text("There's already a family called \(trimmed).").foregroundStyle(.red).font(.callout) }
            GroupBox(manager.library.isEmpty ? "ollama.com hasn't been read yet" : "Matches on ollama.com today (\(matches.count))") {
                ScrollView {
                    Text(matches.isEmpty ? "None" : matches.map(\.name).joined(separator: ", "))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 70)
            }
            Text("The models it matches today count as known. You're told about models that appear after.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if manager.saveFamily(draft, replacing: original) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || patterns.isEmpty || clash)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            name = request.family?.name ?? ""
            patternsText = request.family?.patterns.joined(separator: ", ") ?? ""
        }
    }
}
