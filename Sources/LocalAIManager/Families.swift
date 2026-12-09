import Foundation

// Model families: a watch list you write yourself ("Gemma: gemma*"), checked against the models
// ollama.com lists, to get told when a new model in the family appears there.
//
// Nothing anywhere says "this model is the next version of that one" (ollama.com's library has no
// machine-readable list, Ollama's own metadata names the architecture, not the lineage, and
// Hugging Face's lineage tags are too inconsistent to filter on), so the family is what you say it
// is: name patterns. The manager only reads ollama.com's public library page; it never downloads a model.

/// One family: a name for you and name patterns. `*` matches anything, `?` one character.
struct ModelFamily: Codable, Identifiable, Equatable, Hashable {
    var name: String
    var patterns: [String]
    var id: String { name }

    func matches(_ libraryName: String) -> Bool {
        patterns.contains { Families.glob($0, matches: libraryName) }
    }
}

/// A model in ollama.com's library, as its library page shows it.
struct LibraryModel: Equatable, Identifiable {
    var name: String
    var summary: String = ""
    /// When ollama.com last changed any of its tags.
    var updated: Date?
    /// Sizes you can download ("4b", "e4b", "26b"). Empty for a cloud-only model.
    var sizes: [String] = []
    var capabilities: [String] = []
    /// ollama.com runs it in its cloud (it may also have sizes you can download).
    var cloud = false

    var id: String { name }
    /// Only runs on ollama.com's servers: nothing to download.
    var cloudOnly: Bool { cloud && sizes.isEmpty }
    var url: URL? { URL(string: "https://ollama.com/library/\(name)") }
}

/// What the manager has already shown you, per family. Kept in watch-state.json.
struct FamilyState: Codable, Equatable {
    /// The patterns the names below were collected with. When they change, whatever the new
    /// patterns match today counts as known, so widening a family doesn't flag old models as new.
    var patterns: [String] = []
    /// Models already known in the family.
    var known: [String] = []
    /// Models that appeared since, with when the manager first saw them, until you mark them seen.
    var new: [String: Date] = [:]
}

struct FamiliesRead {
    var families: [ModelFamily]
    var error: String?
}

enum Families {
    static let file = Paths.folder.appendingPathComponent("watch.json")
    static let stateFile = Paths.folder.appendingPathComponent("watch-state.json")
    /// ollama.com's whole library, newest first.
    static let libraryURL = URL(string: "https://ollama.com/library?sort=newest")!
    /// A real library page lists hundreds of models. Fewer means the page changed and wasn't understood.
    static let minimumLibrarySize = 50
    /// ollama.com hasn't changed a model for this long: it may be left behind.
    static let staleAfter: TimeInterval = 365 * 86400

    // MARK: watch.json

    /// The families in watch.json. A missing file is an empty list, not an error.
    static func load(from url: URL = file) -> FamiliesRead {
        guard let data = try? Data(contentsOf: url) else { return FamiliesRead(families: []) }
        return parse(data)
    }

    static func parse(_ data: Data) -> FamiliesRead {
        struct Root: Decodable { var families: [ModelFamily] }
        do {
            return FamiliesRead(families: try JSONDecoder().decode(Root.self, from: data).families)
        } catch {
            return FamiliesRead(families: [], error: "watch.json can't be read: \(Registry.describe(error)).")
        }
    }

    static func save(_ families: [ModelFamily], to url: URL = file) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let out = try e.encode(["families": families])
        try (out + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    /// Patterns typed as "gemma*, medgemma*": split on commas and spaces, lowercased, no repeats.
    static func patterns(from text: String) -> [String] {
        var out: [String] = []
        for p in text.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        where !p.isEmpty && !out.contains(p) { out.append(p) }
        return out
    }

    // MARK: watch-state.json

    static func loadState(from url: URL = stateFile) -> [String: FamilyState] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([String: FamilyState].self, from: data)) ?? [:]
    }

    static func saveState(_ state: [String: FamilyState], to url: URL = stateFile) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let out = try? e.encode(state) else { return }
        try? (out + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    // MARK: Matching

    /// Shell-style matching, ignoring case: `*` is anything, `?` one character.
    static func glob(_ pattern: String, matches name: String) -> Bool {
        let p = Array(pattern.lowercased()), s = Array(name.lowercased())
        var pi = 0, si = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == s[si]) {
                pi += 1; si += 1
            } else if pi < p.count && p[pi] == "*" {
                star = pi; mark = si; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; si = mark
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// The family's models in the library, newest change first.
    static func members(of family: ModelFamily, in library: [LibraryModel]) -> [LibraryModel] {
        library.filter { family.matches($0.name) }
            .sorted { ($0.updated ?? .distantPast, $1.name) > ($1.updated ?? .distantPast, $0.name) }
    }

    /// The name a model has in ollama.com's library ("gemma4:12b" → "gemma4"), or nil for one from elsewhere.
    static func libraryName(of model: String) -> String? {
        guard let ref = ModelReference(model), ref.host == "registry.ollama.ai", ref.namespace == "library" else { return nil }
        return ref.repository
    }

    /// A family to suggest for an installed model: its name up to the version number.
    /// "gemma4:12b" → Gemma, "gemma*"; "llama3.2" → Llama, "llama*"; "qwen3-coder" → Qwen, "qwen*".
    static func suggestion(for model: String) -> ModelFamily? {
        guard let name = libraryName(of: model) else { return nil }
        let first = name.split(separator: "-").first.map(String.init) ?? name
        let stem = String(first.prefix { !$0.isNumber }).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        let base = stem.count >= 3 ? stem : name
        return ModelFamily(name: base.prefix(1).uppercased() + base.dropFirst(), patterns: ["\(base)*"])
    }

    /// Families to suggest: one for each installed ollama.com model no family covers yet.
    static func suggestions(installed: [String], families: [ModelFamily]) -> [(model: String, family: ModelFamily)] {
        var out: [(String, ModelFamily)] = []
        for model in installed {
            guard let name = libraryName(of: model), !families.contains(where: { $0.matches(name) }),
                  let s = suggestion(for: model), !out.contains(where: { $0.1 == s }),
                  !families.contains(where: { $0.name.lowercased() == s.name.lowercased() }) else { continue }
            out.append((model, s))
        }
        return out
    }

    // MARK: What's new

    /// Brings the state up to date with the library. Returns the models that are new since the last
    /// check, per family name. A family seen for the first time, or whose patterns changed, takes
    /// what it matches today as known: only models that appear after that count as new.
    static func update(_ state: inout [String: FamilyState], families: [ModelFamily], library: [LibraryModel],
                       now: Date = Date()) -> [String: [String]] {
        var found: [String: [String]] = [:]
        for family in families {
            let names = members(of: family, in: library).map(\.name)
            var s = state[family.name] ?? FamilyState()
            if s.patterns != family.patterns {
                s.patterns = family.patterns
                s.known = Array(Set(s.known).union(names).subtracting(s.new.keys)).sorted()
            } else {
                for name in names where !s.known.contains(name) && s.new[name] == nil {
                    s.new[name] = now
                    found[family.name, default: []].append(name)
                }
            }
            state[family.name] = s
        }
        for name in state.keys where !families.contains(where: { $0.name == name }) { state[name] = nil }
        return found
    }

    /// Marks a new model as seen (nil: every new model in the family).
    static func markSeen(_ model: String?, in family: String, state: inout [String: FamilyState]) {
        guard var s = state[family] else { return }
        let names = model.map { [$0] } ?? Array(s.new.keys)
        for name in names where s.new.removeValue(forKey: name) != nil { s.known.append(name) }
        s.known.sort()
        state[family] = s
    }

    // MARK: Is the page still understood?

    /// Parts of the page that couldn't be read for any model, though the models themselves were found.
    /// Each means ollama.com changed that part of its page: what depends on it isn't shown.
    static func warnings(about library: [LibraryModel]) -> [String] {
        var out: [String] = []
        if !library.contains(where: { $0.updated != nil }) {
            out.append("No dates could be read, so when ollama.com last changed each model isn't shown.")
        }
        if !sizesReadable(in: library) {
            out.append("No sizes could be read, so sizes and “cloud only” aren't shown.")
        }
        if !library.contains(where: { !$0.summary.isEmpty }) {
            out.append("No descriptions could be read.")
        }
        guard !out.isEmpty else { return [] }
        return ["ollama.com's library page has partly changed."] + out
    }

    /// Whether the page's sizes were read at all. If not, no model can be told to be cloud only.
    static func sizesReadable(in library: [LibraryModel]) -> Bool {
        library.contains { !$0.sizes.isEmpty }
    }

    /// Models your families already knew that are missing from the library just read.
    static func missingKnown(_ state: [String: FamilyState], families: [ModelFamily], library: [LibraryModel]) -> (missing: [String], known: Int) {
        let names = Set(library.map(\.name))
        let known = Set(families.flatMap { f in state[f.name].map { $0.known + Array($0.new.keys) } ?? [] })
        return (known.subtracting(names).sorted(), known.count)
    }

    /// ollama.com almost never removes models. When most of those your families knew are gone at once,
    /// the page's model names changed (and the "new" ones are the old ones renamed), so the read is refused.
    static func renamedError(_ state: [String: FamilyState], families: [ModelFamily], library: [LibraryModel]) -> String? {
        let (missing, known) = missingKnown(state, families: families, library: library)
        guard missing.count >= 2, missing.count * 2 >= known else { return nil }
        let list = missing.prefix(4).joined(separator: ", ") + (missing.count > 4 ? "…" : "")
        return "\(missing.count) of the \(known) models your families knew are missing from ollama.com's library page (\(list)), so the page has probably changed how it names models. Nothing was marked new; the last list read is shown."
    }

    // MARK: ollama.com

    /// Reads ollama.com's library page. Returns why when it can't, including when the page no longer
    /// looks like it did, so a change on ollama.com shows up as a message instead of silence.
    static func fetchLibrary() async -> Result<[LibraryModel], FetchError> {
        var req = URLRequest(url: libraryURL)
        req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            return .failure(FetchError("Couldn't reach ollama.com."))
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { return .failure(FetchError("ollama.com answered \(code).")) }
        let models = parseLibrary(String(decoding: data, as: UTF8.self))
        guard models.count >= minimumLibrarySize else {
            return .failure(FetchError("ollama.com's library page has changed and couldn't be read (found \(models.count) models). Families can't be checked until the manager is updated."))
        }
        return .success(models)
    }

    struct FetchError: Error, Equatable {
        var message: String
        init(_ message: String) { self.message = message }
    }

    /// The models on an ollama.com listing page: its library page or its search page.
    static func parseLibrary(_ html: String) -> [LibraryModel] {
        var out: [LibraryModel] = []
        for item in html.components(separatedBy: "<li").dropFirst() {
            guard let name = first(#"href="/library/([a-z0-9._-]+)""#, in: item),
                  !out.contains(where: { $0.name == name }) else { continue }
            var m = LibraryModel(name: name)
            m.summary = all(#"<p(?:\s[^>]*)?>([\s\S]*?)</p>"#, in: item).map(plainText).first { !$0.isEmpty } ?? ""
            for badge in all(#"<span\s+class="inline-flex items-center rounded-md[^"]*">([^<]+)</span>"#, in: item) {
                let b = plainText(badge).lowercased()
                if b == "cloud" { m.cloud = true }
                else if b.range(of: #"^(e|\d+x)?\d+(\.\d+)?[mbt]$"#, options: .regularExpression) != nil { m.sizes.append(b) }
                else if !b.isEmpty { m.capabilities.append(b) }
            }
            m.updated = all(#"title="(?:Updated )?([^"]+)""#, in: item).lazy.compactMap(parseDate).first
            out.append(m)
        }
        return out
    }

    private static let dateFormatters: [DateFormatter] = ["MMM d, yyyy h:mm a 'UTC'", "MMMM d, yyyy", "MMM d, yyyy"].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }

    static func parseDate(_ s: String) -> Date? {
        dateFormatters.lazy.compactMap { $0.date(from: s) }.first
    }

    private static func first(_ pattern: String, in text: String) -> String? { all(pattern, in: text).first }

    private static func all(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : nil
        }
    }

    /// Text without tags, entities decoded, spaces collapsed.
    static func plainText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        for (entity, char) in [("&#39;", "'"), ("&quot;", "\""), ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
