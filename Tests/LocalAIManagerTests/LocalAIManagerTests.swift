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
