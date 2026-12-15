import CryptoKit
import Foundation

/// A model as `GET /api/tags` lists it. `digest` is the bare hex id `ollama list` shows the start of.
struct InstalledModel: Identifiable, Equatable {
    var name: String
    var digest: String
    var size: Int64
    var modifiedAt: Date?
    var id: String { name }
    var shortDigest: String { String(digest.prefix(12)) }
}

/// A model in memory, as `GET /api/ps` lists it.
struct LoadedModel: Equatable {
    var name: String
    var expiresAt: Date?
    var sizeInMemory: Int64
    var digest: String = ""
}

/// What ollama.com says about an installed model.
enum RemoteStatus: Equatable {
    case upToDate
    case updateAvailable(remoteId: String)
    case unknown(String)
}

enum OllamaError: LocalizedError {
    case unreachable
    case http(Int, String)
    case bad(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: return "Ollama isn't running at 127.0.0.1:11434."
        case .http(let code, let body): return "Ollama answered \(code): \(body.prefix(200))"
        case .bad(let why): return why
        }
    }
}

/// Talks to the shared Ollama server. This client never generates text, so it never loads a model
/// or changes how long one stays in memory. Pulls, copies and deletes happen only when the user
/// confirms them in the app.
enum Ollama {
    /// `LOCAL_AI_MANAGER_OLLAMA` points the manager alone at a stand-in server (scripts/screenshots uses it to
    /// show mock models). It's the manager's own setting: Ollama and the apps never read it.
    static let base: URL = {
        if let custom = ProcessInfo.processInfo.environment["LOCAL_AI_MANAGER_OLLAMA"], let url = URL(string: custom) {
            return url
        }
        return URL(string: "http://127.0.0.1:11434")!
    }()

    /// Long timeouts: a pull can pause between progress lines while Ollama verifies a large file.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 600
        c.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: c)
    }()

    // MARK: Local server

    private static func getJSON(_ path: String, timeout: TimeInterval = 5) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.timeoutInterval = timeout
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw OllamaError.unreachable }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw OllamaError.http(code, String(decoding: data, as: UTF8.self)) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OllamaError.bad("Ollama gave an unexpected answer to \(path).")
        }
        return obj
    }

    private static func send(_ method: String, _ path: String, body: [String: Any], timeout: TimeInterval = 120) async throws {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw OllamaError.unreachable }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw OllamaError.http(code, String(decoding: data, as: UTF8.self)) }
    }

    static func version() async throws -> String {
        try await getJSON("api/version")["version"] as? String ?? "?"
    }

    static func tags() async throws -> [InstalledModel] {
        let list = try await getJSON("api/tags")["models"] as? [[String: Any]] ?? []
        return list.compactMap { m in
            guard let name = m["name"] as? String else { return nil }
            return InstalledModel(name: name,
                                  digest: (m["digest"] as? String ?? "").replacingOccurrences(of: "sha256:", with: ""),
                                  size: (m["size"] as? NSNumber)?.int64Value ?? 0,
                                  modifiedAt: parseDate(m["modified_at"] as? String))
        }.sorted { $0.name < $1.name }
    }

    static func ps() async throws -> [LoadedModel] {
        let list = try await getJSON("api/ps")["models"] as? [[String: Any]] ?? []
        return list.compactMap { m in
            guard let name = m["name"] as? String else { return nil }
            return LoadedModel(name: name, expiresAt: parseDate(m["expires_at"] as? String),
                               sizeInMemory: (m["size"] as? NSNumber)?.int64Value ?? 0,
                               digest: String((m["digest"] as? String ?? "").replacingOccurrences(of: "sha256:", with: "").prefix(12)))
        }
    }

    /// `ollama cp`: the new name shares the same files, so it costs almost no disk space.
    static func copy(from source: String, to destination: String) async throws {
        try await send("POST", "api/copy", body: ["source": source, "destination": destination])
    }

    static func delete(_ name: String) async throws {
        try await send("DELETE", "api/delete", body: ["model": name])
    }

    /// `ollama pull`, reporting progress as (status, fraction done when known).
    static func pull(_ name: String, progress: @escaping @Sendable (String, Double?) -> Void) async throws {
        var req = URLRequest(url: base.appendingPathComponent("api/pull"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        let bytes: URLSession.AsyncBytes, resp: URLResponse
        do { (bytes, resp) = try await session.bytes(for: req) } catch { throw OllamaError.unreachable }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        var sawSuccess = false
        for try await line in bytes.lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let err = obj["error"] as? String { throw OllamaError.bad("The download failed: \(err)") }
            let status = obj["status"] as? String ?? ""
            if status == "success" { sawSuccess = true }
            var fraction: Double?
            if let total = (obj["total"] as? NSNumber)?.doubleValue, total > 0 {
                fraction = ((obj["completed"] as? NSNumber)?.doubleValue ?? 0) / total
            }
            progress(status, fraction)
        }
        guard code == 200 else { throw OllamaError.http(code, "the download was refused") }
        guard sawSuccess else { throw OllamaError.bad("The download ended before Ollama reported success.") }
    }

    // MARK: Updates

    /// Compares an installed model with ollama.com without downloading it.
    ///
    /// A tag on ollama.com can be a list of variants (for example a llama.cpp one and an MLX one for
    /// Apple chips). The installed model is up to date when its digest is the tag itself or one of
    /// the tag's variants. The tag's id, the sha256 of what the registry sends, is the id
    /// ollama.com shows on the model's page.
    static func remoteStatus(of name: String, localDigest: String) async -> RemoteStatus {
        guard let ref = ModelReference(name) else { return .unknown("can't read the model's name") }
        guard ref.host == "registry.ollama.ai" else { return .unknown("updates are only checked for ollama.com models") }
        var req = URLRequest(url: URL(string: "https://\(ref.host)/v2/\(ref.namespace)/\(ref.repository)/manifests/\(ref.tag)")!)
        req.timeoutInterval = 20
        req.setValue("application/vnd.ollama.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json",
                     forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return .unknown("ollama.com no longer has this model") }
            guard code == 200 else { return .unknown("ollama.com answered \(code)") }
            let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if id == localDigest { return .upToDate }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if let variants = obj?["manifests"] as? [[String: Any]] {
                let digests = variants.compactMap { ($0["digest"] as? String)?.replacingOccurrences(of: "sha256:", with: "") }
                if digests.contains(localDigest) { return .upToDate }
            }
            return .updateAvailable(remoteId: String(id.prefix(12)))
        } catch {
            return .unknown("couldn't reach ollama.com")
        }
    }

    /// The Ollama version Homebrew would install now.
    static func latestHomebrewVersion() async -> String? {
        var req = URLRequest(url: URL(string: "https://formulae.brew.sh/api/formula/ollama.json")!)
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let versions = obj["versions"] as? [String: Any] else { return nil }
        return versions["stable"] as? String
    }

    // MARK: Helpers

    private static let isoFormatter = ISO8601DateFormatter()

    /// Ollama writes nanoseconds, which ISO8601DateFormatter can't read: drop the fraction.
    static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return isoFormatter.date(from: trimmed)
    }

    /// The model's page on ollama.com (its tags), or nil for models from elsewhere.
    static func pageURL(of name: String) -> URL? {
        guard let ref = ModelReference(name), ref.host == "registry.ollama.ai" else { return nil }
        let path = ref.namespace == "library" ? "library/\(ref.repository)" : "\(ref.namespace)/\(ref.repository)"
        return URL(string: "https://ollama.com/\(path)/tags")
    }

    /// Ollama's release notes for a version.
    static func releaseNotesURL(_ version: String) -> URL? {
        URL(string: "https://github.com/ollama/ollama/releases/tag/v\(version)")
    }
}

/// "gemma4:12b" → registry.ollama.ai / library / gemma4 / 12b.
struct ModelReference {
    var host = "registry.ollama.ai"
    var namespace = "library"
    var repository: String
    var tag = "latest"

    init?(_ name: String) {
        var rest = name
        if let colon = rest.lastIndex(of: ":"), !rest[colon...].contains("/") {
            tag = String(rest[rest.index(after: colon)...])
            rest = String(rest[..<colon])
        }
        let parts = rest.split(separator: "/").map(String.init)
        switch parts.count {
        case 1: repository = parts[0]
        case 2: namespace = parts[0]; repository = parts[1]
        case 3: host = parts[0]; namespace = parts[1]; repository = parts[2]
        default: return nil
        }
    }
}

/// Compares dotted version numbers: "0.41.2" > "0.40.21".
func versionIsNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    let y = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}
