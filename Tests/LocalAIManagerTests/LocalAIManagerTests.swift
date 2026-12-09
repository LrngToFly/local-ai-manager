import Foundation
import XCTest
@testable import LocalAIManager

/// Points every file the manager uses at a temporary folder before anything reads `Paths`,
/// so the tests never touch the real apps.json, log or usage files.
enum TestFolder {
    static let url: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAIManagerTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setenv("LOCAL_AI_MANAGER_APPS", dir.appendingPathComponent("apps.json").path, 1)
        precondition(Paths.folder.standardizedFileURL == dir.standardizedFileURL, "Paths was read before the test folder was set")
        return dir
    }()
}

final class RegistryTests: XCTestCase {
    override func setUp() { _ = TestFolder.url }

    func testPathsUseTheTestFolder() {
        XCTAssertTrue(Paths.registry.path.hasPrefix(TestFolder.url.path))
        XCTAssertTrue(Usage.folder.path.hasPrefix(TestFolder.url.path))
    }

    func testOneBadEntryDoesNotHideTheOthers() {
        let json = """
        {"apps": [
          {"id": "good", "name": "Good", "folder": "/tmp", "models": ["m:1"]},
          {"id": "no-name", "folder": "/tmp", "models": []},
          {"id": "good", "name": "Again", "folder": "/tmp", "models": []},
          42
        ]}
        """
        let read = Registry.parse(Data(json.utf8))
        XCTAssertNil(read.fileError)
        XCTAssertEqual(read.apps?.map(\.id), ["good"])
        XCTAssertEqual(read.skipped.count, 3)
        XCTAssertTrue(read.skipped[0].contains("no-name") && read.skipped[0].contains("\"name\""))
        XCTAssertTrue(read.skipped[1].contains("same id"))
    }

    func testInvalidFileKeepsNoList() {
        let read = Registry.parse(Data("{\"apps\": [".utf8))
        XCTAssertNil(read.apps)
        XCTAssertNotNil(read.fileError)
        XCTAssertNotNil(Registry.parse(Data("[]".utf8)).fileError)
    }

    func testEditKeepsFieldsTheManagerDoesNotKnow() throws {
        let file = TestFolder.url.appendingPathComponent("edit-apps.json")
        let json = """
        {"apps": [{"id": "a", "name": "A", "folder": "/tmp", "models": ["m:1"], "background": true, "extra": {"x": 1}},
                  {"id": "b", "name": "B", "folder": "/tmp", "models": [], "future": "kept"}],
         "comment": "kept too"}
        """
        try Data(json.utf8).write(to: file)
        try Registry.edit("a", at: file) { entry in
            entry["models"] = Registry.models(entry["models"] as? [String] ?? [], choosing: "m:2")
            entry["model"] = "m:2"
        }
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let apps = root["apps"] as! [[String: Any]]
        XCTAssertEqual(root["comment"] as? String, "kept too")
        XCTAssertEqual(apps[0]["models"] as? [String], ["m:1", "m:2"])
        XCTAssertEqual(apps[0]["model"] as? String, "m:2")
        XCTAssertEqual(apps[0]["background"] as? Bool, true)
        XCTAssertEqual((apps[0]["extra"] as? [String: Any])?["x"] as? Int, 1)
        XCTAssertEqual(apps[1]["future"] as? String, "kept")

        try Registry.edit("a", at: file) { $0.removeValue(forKey: "model") }
        let after = Registry.parse(try Data(contentsOf: file)).apps!
        XCTAssertNil(after[0].model)
        XCTAssertEqual(after[0].currentModel, "m:1")
        XCTAssertThrowsError(try Registry.edit("missing", at: file) { _ in })
    }

    func testChoosingAModelKeepsTheDefaultFirst() {
        XCTAssertEqual(Registry.models(["gemma4:12b"], choosing: "qwen3:8b"), ["gemma4:12b", "qwen3:8b"])
        XCTAssertEqual(Registry.models(["gemma4:12b", "qwen3:8b"], choosing: "qwen3:8b"), ["gemma4:12b", "qwen3:8b"])
        XCTAssertEqual(Registry.models([], choosing: "x"), ["x"])
    }

    func testProblems() {
        var app = RegisteredApp(id: "Bad_Id", name: "X", folder: "/nowhere", models: ["a"], model: "b", check: " ")
        let p = Registry.problems(of: app, installed: ["a"], folderExists: false)
        XCTAssertTrue(p.contains { $0.contains("lowercase") })
        XCTAssertTrue(p.contains { $0.contains("isn't in its models list") })
        XCTAssertTrue(p.contains { $0.contains("b isn't installed") })
        XCTAssertTrue(p.contains { $0.contains("no check command") })
        XCTAssertTrue(p.contains { $0.contains("folder wasn't found") })
        app = RegisteredApp(id: "good-app", name: "X", folder: "/tmp", models: ["a"], check: "true")
        XCTAssertEqual(Registry.problems(of: app, installed: ["a"], folderExists: true), [])
        XCTAssertEqual(Registry.problems(of: app, installed: nil, folderExists: true), [])
    }
}

final class UsageTests: XCTestCase {
    override func setUp() { _ = TestFolder.url }

    func testCleanLinesHaveNoProblems() {
        let line = #"{"v":1,"day":"2026-12-08","model":"gemma4:12b","numCtx":8192,"promptTokens":812,"outputTokens":240,"seconds":9.4,"loadSeconds":0.1,"tokensPerSecond":null}"#
        XCTAssertEqual(Usage.problems(in: line + "\n"), [])
    }

    func testLinesWithMoreThanNumbersAreFlagged() {
        let text = """
        {"v":1,"day":"2026-12-08T10:22:00","model":"m","promptTokens":1,"outputTokens":2,"title":"My secret doc"}
        {"v":1,"day":"2026-12-08","model":"m","promptTokens":"many","outputTokens":2}
        not json
        """
        let p = Usage.problems(in: text)
        XCTAssertTrue(p.contains { $0.contains("\"title\"") })
        XCTAssertTrue(p.contains { $0.contains("plain date") })
        XCTAssertTrue(p.contains { $0.contains("\"promptTokens\" isn't a number") })
        XCTAssertTrue(p.contains { $0.contains("valid JSON") })
    }

    func testFinishSummarizesDeletesAndKeepsTheLargestSingleRequest() throws {
        let id = "finish-test"
        try Usage.start(id, days: 3)
        let lines = """
        {"v":1,"day":"2026-12-07","model":"m","numCtx":1000,"promptTokens":900,"outputTokens":10,"seconds":2,"loadSeconds":3,"tokensPerSecond":20}
        {"v":1,"day":"2026-12-08","model":"m","numCtx":1000,"promptTokens":100,"outputTokens":500,"seconds":1,"loadSeconds":0.01,"tokensPerSecond":30}

        """
        try Data(lines.utf8).write(to: Usage.linesFile(id))
        let made = try Usage.finish(id, appName: "Finish", started: Date(), ended: Date())
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(made[0].requests, 2)
        XCTAssertEqual(made[0].coldLoads, 1)
        XCTAssertEqual(made[0].largestRequest, 910)
        XCTAssertEqual(made[0].largestShareOfContext ?? 0, 0.91, accuracy: 0.0001)
        XCTAssertEqual(made[0].daily?.map(\.day), ["2026-12-07", "2026-12-08"])
        XCTAssertNil(Usage.capture(of: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Usage.linesFile(id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Usage.endingFile(id).path))
        XCTAssertTrue(Usage.summaries().contains { $0.app == id })
        try Usage.deleteSummaries(of: id)
        XCTAssertFalse(Usage.summaries().contains { $0.app == id })
    }

    func testOldSummariesWithoutLargestRequestStillWork() {
        var s = Usage.summarize([], app: "a", appName: "A", model: "m", firstDay: "2026-12-01", lastDay: "2026-12-01", days: 1)
        s.largestRequest = nil
        s.promptMax = 300; s.outputMax = 100; s.contextSize = 1000
        XCTAssertEqual(s.largestShareOfContext ?? 0, 0.4, accuracy: 0.0001)
    }

    func testDamagedSummariesAreSetAsideNotOverwritten() throws {
        try Data("not json".utf8).write(to: Usage.summariesFile)
        XCTAssertEqual(Usage.summaries().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: Usage.summariesFile.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: Usage.folder.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("summaries.damaged-") })
    }
}

@MainActor
final class CheckOutputTests: XCTestCase {
    func testModelReport() {
        let installed = ["gemma4:12b", "gemma4:12b-prev", "qwen3:8b", "llama3:latest"]
        XCTAssertEqual(Manager.modelReport("AI check: gemma4:12b on Ollama 0.40.21", requested: "gemma4:12b", installed: installed).0, "matched")
        let other = Manager.modelReport("Checking gemma4:12b with made-up samples", requested: "qwen3:8b", installed: installed)
        XCTAssertEqual(other.0, "other")
        XCTAssertEqual(other.1, "gemma4:12b")
        XCTAssertEqual(Manager.modelReport("All good.", requested: "qwen3:8b", installed: installed).0, "missing")
        // A backup name isn't the model itself.
        XCTAssertEqual(Manager.modelReport("model gemma4:12b-prev", requested: "gemma4:12b", installed: ["gemma4:12b"]).0, "missing")
        // ":latest" may be left out.
        XCTAssertEqual(Manager.modelReport("model llama3 (from LOCAL_AI_MODEL)", requested: "llama3:latest", installed: installed).0, "matched")
        // Trying another model: the output may mention the usual one too.
        XCTAssertEqual(Manager.modelReport("qwen3:8b (was gemma4:12b last time)", requested: "qwen3:8b", installed: installed).0, "matched")
    }

    func testWarningsAndSummaryLine() {
        XCTAssertTrue(Manager.hasWarnings("ok\n2 warnings\n"))
        XCTAssertTrue(Manager.hasWarnings("WARN slow\n"))
        XCTAssertFalse(Manager.hasWarnings("0 warnings\nAll good.\n"))
        XCTAssertEqual(Manager.summaryLine("PASS a\n16 of 16 passed. Median 2s\nSaved: x\n"), "16 of 16 passed. Median 2s")
        XCTAssertEqual(Manager.summaryLine("just this\n"), "just this")
        XCTAssertNil(Manager.summaryLine(""))
    }

    func testVersionsAndNames() {
        XCTAssertTrue(versionIsNewer("0.41.2", than: "0.40.21"))
        XCTAssertFalse(versionIsNewer("0.40.21", than: "0.40.21"))
        XCTAssertFalse(versionIsNewer("0.9", than: "0.10"))
        let r = ModelReference("gemma4:12b")!
        XCTAssertEqual([r.host, r.namespace, r.repository, r.tag], ["registry.ollama.ai", "library", "gemma4", "12b"])
        let n = ModelReference("someone/thing")!
        XCTAssertEqual([n.namespace, n.repository, n.tag], ["someone", "thing", "latest"])
        XCTAssertEqual(Ollama.pageURL(of: "gemma4:12b")?.absoluteString, "https://ollama.com/library/gemma4/tags")
        XCTAssertNil(Ollama.pageURL(of: "hf.co/a/b:q4"))
        XCTAssertTrue(Manager.isBackup("gemma4:12b-prev"))
        XCTAssertTrue(Manager.isBackup("gemma4:12b-updating"))
        XCTAssertEqual(Manager.holdingName(of: "llama3"), "llama3:latest-updating")
    }

    func testOlderTestsWithoutAModelUseTheOneTheyLogged() {
        var e = HistoryEvent(kind: .test, digests: ["gemma4:12b": "c7597fc90b86"])
        XCTAssertEqual(e.testedModel, "gemma4:12b")
        e.digests = ["a": "1", "b": "2"]
        XCTAssertNil(e.testedModel)
        e.model = "qwen3:8b"
        XCTAssertEqual(e.testedModel, "qwen3:8b")
    }

    func testCompareIgnoresNumbersAndMarksChanges() {
        let old = ["Check", "speed: 7.2 s", "case A ok", "done"]
        let new = ["Check", "speed: 9.8 s", "case B ok", "done"]
        let merged = OutputLine.compare(old, new)
        XCTAssertEqual(merged.filter { $0.kind == .same }.map(\.text), ["Check", "speed: 9.8 s", "done"])
        XCTAssertEqual(merged.filter { $0.kind == .removed }.map(\.text), ["case A ok"])
        XCTAssertEqual(merged.filter { $0.kind == .added }.map(\.text), ["case B ok"])
    }

    func testPruneKeepsTheNewestPerApp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...5 { try Data().write(to: dir.appendingPathComponent("my-app-2026-12-0\(i)-120000.txt")) }
        for i in 1...2 { try Data().write(to: dir.appendingPathComponent("other-2026-12-0\(i)-120000.txt")) }
        try Data().write(to: dir.appendingPathComponent("notes.txt"))
        Outputs.prune(keep: 3, in: dir)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(left, ["my-app-2026-12-03-120000.txt", "my-app-2026-12-04-120000.txt", "my-app-2026-12-05-120000.txt",
                              "notes.txt", "other-2026-12-01-120000.txt", "other-2026-12-02-120000.txt"])
    }

    func testOutputBufferCleansAcrossChunks() {
        let b = OutputBuffer { _ in }
        let text = "\u{1B}[32mgreen\u{1B}[0m ✅ done\r\nnext"
        let data = Data(text.utf8)
        // Split in the middle of the colour code and of the emoji.
        for chunk in [data[0..<3], data[3..<14], data[14..<17], data[17...]] { b.append(Data(chunk)) }
        XCTAssertEqual(b.text, "green ✅ done\nnext")
    }
}

final class CheckRunnerTests: XCTestCase {
    private func run(_ command: String, env: [String: String] = [:], cancelAfter: Double? = nil) async -> CheckRunner.Outcome {
        let r = CheckRunner()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("run-\(UUID().uuidString).txt")
        if let cancelAfter {
            DispatchQueue.global().asyncAfter(deadline: .now() + cancelAfter) { r.cancel() }
        }
        return await r.run(command, in: FileManager.default.temporaryDirectory, outputFile: out, environment: env) { _ in }
    }

    private func running(_ pattern: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", pattern]
        p.standardOutput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func testExitCodeOutputAndEnvironment() async {
        let o = await run("echo \"model=$LOCAL_AI_MODEL usage=$LOCAL_AI_USAGE\"; exit 3",
                          env: ["LOCAL_AI_MODEL": "m:1", "LOCAL_AI_USAGE": "off"])
        XCTAssertEqual(o.exitCode, 3)
        XCTAssertTrue(o.output.contains("model=m:1 usage=off"))
        XCTAssertFalse(o.cancelled)
        XCTAssertFalse(o.leftovers)
    }

    func testStopReachesWhatTheCheckStarted() async {
        let start = Date()
        let o = await run("sh -c 'sleep 4171'; echo after", cancelAfter: 1.5)
        XCTAssertTrue(o.cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5 + CheckRunner.grace - 1,
                          "Stop should end the check with SIGTERM, without waiting for the child or for SIGKILL")
        XCTAssertFalse(o.output.contains("after"))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(running("sleep 4171"), "the check's child process is still running")
    }

    func testProcessesLeftRunningAreStopped() async {
        let start = Date()
        let o = await run("(sleep 4172 &); echo started")
        XCTAssertEqual(o.exitCode, 0)
        XCTAssertTrue(o.leftovers)
        XCTAssertTrue(o.output.contains("started"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2 + CheckRunner.grace - 1, "SIGTERM should be enough")
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(running("sleep 4172"))
    }

    func testExitCodeOfAKilledProcess() {
        XCTAssertEqual(CheckRunner.exitCode(0), 0)
        XCTAssertEqual(CheckRunner.exitCode(3 << 8), 3)
        XCTAssertEqual(CheckRunner.exitCode(15), 128 + 15)
    }
}

final class FamilyTests: XCTestCase {
    override func setUp() { _ = TestFolder.url }

    func testFilesUseTheTestFolder() {
        XCTAssertTrue(Families.file.path.hasPrefix(TestFolder.url.path))
        XCTAssertTrue(Families.stateFile.path.hasPrefix(TestFolder.url.path))
    }

    func testGlob() {
        XCTAssertTrue(Families.glob("gemma*", matches: "gemma4"))
        XCTAssertTrue(Families.glob("gemma*", matches: "Gemma"))
        XCTAssertFalse(Families.glob("gemma*", matches: "medgemma2"))
        XCTAssertTrue(Families.glob("*gemma*", matches: "medgemma2"))
        XCTAssertTrue(Families.glob("qwen?", matches: "qwen3"))
        XCTAssertFalse(Families.glob("qwen?", matches: "qwen3-coder"))
        XCTAssertTrue(Families.glob("llama3.*", matches: "llama3.2"))
        XCTAssertFalse(Families.glob("llama", matches: "llama3"))
    }

    func testPatternsFromText() {
        XCTAssertEqual(Families.patterns(from: " Gemma*, medgemma*  gemma* "), ["gemma*", "medgemma*"])
        XCTAssertEqual(Families.patterns(from: " , "), [])
    }

    func testSuggestions() {
        XCTAssertEqual(Families.suggestion(for: "gemma4:12b"), ModelFamily(name: "Gemma", patterns: ["gemma*"]))
        XCTAssertEqual(Families.suggestion(for: "llama3.2"), ModelFamily(name: "Llama", patterns: ["llama*"]))
        XCTAssertEqual(Families.suggestion(for: "qwen3-coder:30b"), ModelFamily(name: "Qwen", patterns: ["qwen*"]))
        XCTAssertEqual(Families.suggestion(for: "gpt-oss:20b"), ModelFamily(name: "Gpt", patterns: ["gpt*"]))
        XCTAssertNil(Families.suggestion(for: "hf.co/someone/thing:q4"))
        XCTAssertNil(Families.suggestion(for: "someone/thing"))
        let watched = [ModelFamily(name: "Gemma", patterns: ["gemma*"])]
        let s = Families.suggestions(installed: ["gemma4:12b", "gemma3:4b", "qwen3:8b", "qwen3:4b"], families: watched)
        XCTAssertEqual(s.map(\.model), ["qwen3:8b"])
    }

    func testFirstCheckKnowsEverythingThenFlagsNewModels() {
        let family = ModelFamily(name: "Gemma", patterns: ["gemma*"])
        var state: [String: FamilyState] = [:]
        let day1 = [LibraryModel(name: "gemma3"), LibraryModel(name: "gemma4"), LibraryModel(name: "qwen3")]
        XCTAssertEqual(Families.update(&state, families: [family], library: day1), [:])
        XCTAssertEqual(state["Gemma"]?.known, ["gemma3", "gemma4"])

        let day2 = day1 + [LibraryModel(name: "gemma5"), LibraryModel(name: "medgemma2")]
        XCTAssertEqual(Families.update(&state, families: [family], library: day2), ["Gemma": ["gemma5"]])
        XCTAssertEqual(Array(state["Gemma"]!.new.keys), ["gemma5"])
        // Told once: the next check doesn't report it again.
        XCTAssertEqual(Families.update(&state, families: [family], library: day2), [:])

        // Widening the patterns doesn't flag old models, and keeps what's still new.
        let wider = ModelFamily(name: "Gemma", patterns: ["gemma*", "*gemma*"])
        XCTAssertEqual(Families.update(&state, families: [wider], library: day2), [:])
        XCTAssertEqual(state["Gemma"]?.known, ["gemma3", "gemma4", "medgemma2"])
        XCTAssertNotNil(state["Gemma"]?.new["gemma5"])

        Families.markSeen("gemma5", in: "Gemma", state: &state)
        XCTAssertEqual(state["Gemma"]?.new, [:])
        XCTAssertEqual(state["Gemma"]?.known, ["gemma3", "gemma4", "gemma5", "medgemma2"])

        // A family no longer watched loses its state.
        _ = Families.update(&state, families: [], library: day2)
        XCTAssertNil(state["Gemma"])
    }

    func testWatchFile() throws {
        let file = TestFolder.url.appendingPathComponent("watch-test.json")
        XCTAssertEqual(Families.load(from: file).families, [])
        XCTAssertNil(Families.load(from: file).error)
        let list = [ModelFamily(name: "Gemma", patterns: ["gemma*"])]
        try Families.save(list, to: file)
        XCTAssertEqual(Families.load(from: file).families, list)
        XCTAssertNotNil(Families.parse(Data("{\"families\": [{\"name\": 1}]}".utf8)).error)

        let stateFile = TestFolder.url.appendingPathComponent("watch-state-test.json")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let state = ["Gemma": FamilyState(patterns: ["gemma*"], known: ["gemma4"], new: ["gemma5": date])]
        Families.saveState(state, to: stateFile)
        XCTAssertEqual(Families.loadState(from: stateFile), state)
    }

    /// The two layouts ollama.com uses: its library page and its search page.
    func testParsesOllamaListings() {
        let library = """
        <ul><li class="flex items-baseline border-b py-6">
          <a href="/library/medgemma2" class="group w-full space-y-5">
            <div title="medgemma2" class="flex flex-col"><h2><span class="group-hover:underline truncate">medgemma2</span></h2>
              <p class="max-w-lg break-words text-neutral-800 text-md">Google&#39;s most advanced open model for health AI.</p></div>
            <span  class="inline-flex items-center rounded-md bg-indigo-50 px-2 py-0.5 text-xs">vision</span>
            <span  class="inline-flex items-center rounded-md bg-[#ddf4ff] px-2 py-0.5 text-xs">e4b</span>
            <span  class="inline-flex items-center rounded-md bg-[#ddf4ff] px-2 py-0.5 text-xs">26b</span>
            <p class="flex"><span class="flex items-center"><svg><path d="M3 16"></path></svg><span >30.5K</span></span>
              <span class="flex items-center" title="Dec 3, 2026 7:01 AM UTC"><span >6 days ago</span></span></p>
          </a></li>
        <li class="flex"><a href="/library/kimi-k3.1-pro"><p class="x">Big.</p>
            <span  class="inline-flex items-center rounded-md bg-indigo-50 px-2">tools</span>
            <span  class="inline-flex items-center rounded-md bg-cyan-50 px-2">cloud</span></a></li>
        <li class="other"><a href="/blog">not a model</a></li></ul>
        """
        let a = Families.parseLibrary(library)
        XCTAssertEqual(a.map(\.name), ["medgemma2", "kimi-k3.1-pro"])
        XCTAssertEqual(a[0].summary, "Google's most advanced open model for health AI.")
        XCTAssertEqual(a[0].sizes, ["e4b", "26b"])
        XCTAssertEqual(a[0].capabilities, ["vision"])
        XCTAssertFalse(a[0].cloudOnly)
        XCTAssertEqual(a[0].updated, ISO8601DateFormatter().date(from: "2026-12-03T07:01:00Z"))
        XCTAssertTrue(a[1].cloudOnly)
        XCTAssertNil(a[1].updated)

        let search = """
        <li  class="border-t"><a href="/library/gemma4" class="group grid">
          <h2 title="gemma4"><span >gemma4</span></h2>
          <span class="flex-none" title="Updated October 12, 2026">1mo</span>
          <span  class="inline-flex items-center rounded-md bg-indigo-50 px-2">thinking</span>
          <span  class="inline-flex items-center rounded-md bg-cyan-50 px-2">cloud</span>
          <span  class="inline-flex items-center rounded-md bg-[#ddf4ff] px-2">12b</span>
          <p class="mt-1">Gemma 4 models.</p></a></li>
        """
        let b = Families.parseLibrary(search)
        XCTAssertEqual(b.first?.name, "gemma4")
        XCTAssertEqual(b.first?.updated, ISO8601DateFormatter().date(from: "2026-10-12T00:00:00Z"))
        XCTAssertEqual(b.first?.summary, "Gemma 4 models.")
        XCTAssertTrue(b.first?.cloud == true && b.first?.cloudOnly == false)
    }

    func testWarnsAboutPartsOfThePageThatCantBeRead() {
        let good = [LibraryModel(name: "a", summary: "A.", updated: Date(), sizes: ["4b"]),
                    LibraryModel(name: "b", cloud: true)]
        XCTAssertEqual(Families.warnings(about: good), [])
        XCTAssertTrue(Families.sizesReadable(in: good))

        let bare = [LibraryModel(name: "a", cloud: true), LibraryModel(name: "b")]
        let w = Families.warnings(about: bare)
        XCTAssertEqual(w.count, 4)
        XCTAssertTrue(w[0].contains("partly changed"))
        XCTAssertTrue(w.contains { $0.contains("dates") })
        XCTAssertTrue(w.contains { $0.contains("sizes") })
        XCTAssertFalse(Families.sizesReadable(in: bare))
    }

    func testRenamedModelsAreRefusedNotFlaggedAsNew() {
        let family = ModelFamily(name: "Gemma", patterns: ["gemma*"])
        let state = ["Gemma": FamilyState(patterns: ["gemma*"], known: ["gemma", "gemma2", "gemma3", "gemma4"],
                                          new: ["gemma3n": Date()])]
        let renamed = ["gemma-v1", "gemma-v2", "gemma-v3", "gemma-v4", "gemma-v3n"].map { LibraryModel(name: $0) }
        let why = Families.renamedError(state, families: [family], library: renamed)
        XCTAssertNotNil(why)
        XCTAssertTrue(why!.contains("5 of the 5"))

        // A real launch: new models arrive and the known ones are still there.
        let launch = (["gemma", "gemma2", "gemma3", "gemma3n", "gemma4"] + (1...8).map { "gemma5-\($0)" }).map { LibraryModel(name: $0) }
        XCTAssertNil(Families.renamedError(state, families: [family], library: launch))
        // ollama.com retiring one old model is normal.
        XCTAssertNil(Families.renamedError(state, families: [family], library: Array(launch.dropFirst())))
        // Nothing known yet (a family just added): nothing to compare.
        XCTAssertNil(Families.renamedError([:], families: [family], library: renamed))
    }

    func testMembersNewestFirst() {
        let lib = [LibraryModel(name: "gemma2", updated: Date(timeIntervalSince1970: 1)),
                   LibraryModel(name: "gemma4", updated: Date(timeIntervalSince1970: 3)),
                   LibraryModel(name: "gemma3", updated: Date(timeIntervalSince1970: 2)),
                   LibraryModel(name: "llama3", updated: Date(timeIntervalSince1970: 9))]
        let m = Families.members(of: ModelFamily(name: "G", patterns: ["gemma*"]), in: lib)
        XCTAssertEqual(m.map(\.name), ["gemma4", "gemma3", "gemma2"])
        XCTAssertEqual(Families.libraryName(of: "gemma4:12b"), "gemma4")
        XCTAssertNil(Families.libraryName(of: "someone/gemma4"))
    }
}
