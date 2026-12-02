import Foundation
import Testing
@testable import AIUsageCore

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 2 // 월요일 시작
    return c
}

private func date(_ s: String) -> Date { ClaudeLogParser.parseDate(s)! }

private func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "aiusage-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func claudeLine(id: String, timestamp: String = "2026-12-02T03:00:00.000Z", output: Int, cwd: String = "/work/alpha") -> String {
    #"{"type":"assistant","uuid":"u-\#(id)","requestId":"r-\#(id)","cwd":"\#(cwd)","timestamp":"\#(timestamp)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":\#(output)}}}"#
}

private func codexTokenCount(_ timestamp: String, input: Int, output: Int, total: Int, limits: String = "{}") -> String {
    #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":\#(output)}},"rate_limits":\#(limits)}}"#
}

@Suite struct ProviderPathsTests {
    let home = URL(fileURLWithPath: "/Users/someone")

    @Test func defaultsUseHomeDirectory() {
        let p = ProviderPaths.resolve(environment: [:], home: home)
        #expect(p.claudeRoots.map(\.path) == ["/Users/someone/.claude/projects", "/Users/someone/.config/claude/projects"])
        #expect(p.codexRoots.map(\.path) == ["/Users/someone/.codex/sessions", "/Users/someone/.codex/archived_sessions"])
        #expect(p.openCodeDatabase.path == "/Users/someone/.local/share/opencode/opencode.db")
        #expect(p.piRoots.map(\.path) == ["/Users/someone/.pi/agent/sessions"])
    }

    @Test func environmentVariablesMoveLocations() {
        let p = ProviderPaths.resolve(environment: [
            "CLAUDE_CONFIG_DIR": "/a/claude, /b/claude",
            "CODEX_HOME": "/c/codex",
            "XDG_DATA_HOME": "/d/data",
        ], home: home)
        #expect(p.claudeRoots.map(\.path) == ["/a/claude/projects", "/b/claude/projects"])
        #expect(p.codexRoots.first?.path == "/c/codex/sessions")
        #expect(p.openCodeDatabase.path == "/d/data/opencode/opencode.db")
    }

    @Test func userOverrideWinsOverEnvironment() {
        let p = ProviderPaths.resolve(
            environment: ["CLAUDE_CONFIG_DIR": "/a/claude", "CODEX_HOME": "/c/codex"],
            home: home,
            overrides: ["claude": URL(fileURLWithPath: "/x/claude"), "opencode": URL(fileURLWithPath: "/x/oc")]
        )
        #expect(p.claudeRoots.map(\.path) == ["/x/claude/projects"])
        #expect(p.codexRoots.first?.path == "/c/codex/sessions")
        #expect(p.openCodeDatabase.path == "/x/oc/opencode.db")
    }
}

@Suite struct PricingFileTests {
    @Test func openAIPrefixesDoNotShadowEachOther() {
        let t = PricingTable.standard
        #expect(t.pricing(for: "gpt-5.5")?.output == 30)
        #expect(t.pricing(for: "gpt-5.5-pro")?.output == 180)
        #expect(t.pricing(for: "gpt-5.4-mini")?.input == 0.75)
        #expect(t.pricing(for: "gpt-6.1-sol")?.cacheRead == 0.10)
        #expect(t.pricing(for: "gpt-5.3-codex-spark")?.input == 1.75)
        #expect(t.pricing(for: "codex-auto-review") == nil)
    }

    @Test func userFileAddsAndOverridesModels() throws {
        let file = try tempDirectory().appending(path: "pricing.json")
        try Data(#"""
        {"models":[
          {"prefix":"claude-opus-5-5","input":1,"output":2,"cacheRead":0.5},
          {"prefix":"my-local","input":0.5,"output":1.5,"cacheWrite5m":9}
        ]}
        """#.utf8).write(to: file)

        let table = try PricingTable.standard(userFile: file)
        #expect(table.pricing(for: "claude-opus-5-5")?.input == 1)
        #expect(table.pricing(for: "claude-sonnet-5-5")?.input == 2) // 기본값 유지
        let local = try #require(table.pricing(for: "my-local-7b"))
        #expect(local.cacheRead == 0.5) // 생략하면 input과 같다
        #expect(local.cacheWrite5m == 9)
        #expect(local.cacheWrite1h == 1.0) // 생략하면 input × 2
    }

    @Test func missingFileMeansDefaultsAndBrokenFileThrows() throws {
        let dir = try tempDirectory()
        let table = try PricingTable.standard(userFile: dir.appending(path: "none.json"))
        #expect(table.pricing(for: "claude-opus-5-5")?.input == 4)

        let broken = dir.appending(path: "broken.json")
        try Data("{ not json".utf8).write(to: broken)
        #expect(throws: (any Error).self) { try PricingTable.standard(userFile: broken) }

        // 설정 화면이 만드는 빈 틀은 그대로 읽혀야 한다.
        let template = dir.appending(path: "template.json")
        try Data(PricingFile.template.utf8).write(to: template)
        #expect(try PricingTable.standard(userFile: template).pricing(for: "claude-opus-5-5")?.input == 4)
    }
}

@Suite struct RecentDaysAndProjectTests {
    let now = date("2026-12-02T12:00:00Z")

    @Test func fillsThirtyDayArrayAndWeekProjects() {
        let entries = [
            UsageEntry(key: "a", timestamp: date("2026-12-02T01:00:00Z"), model: "m", tokens: TokenUsage(input: 1), project: "/work/alpha"),
            UsageEntry(key: "b", timestamp: date("2026-12-01T01:00:00Z"), model: "m", tokens: TokenUsage(input: 2), project: "/work/beta"),
            UsageEntry(key: "c", timestamp: date("2026-11-30T01:00:00Z"), model: "m", tokens: TokenUsage(input: 4), project: "/work/alpha"),
            UsageEntry(key: "d", timestamp: date("2026-11-03T00:00:00Z"), model: "m", tokens: TokenUsage(input: 8), project: "/work/old"),
            UsageEntry(key: "e", timestamp: date("2026-11-02T23:59:00Z"), model: "m", tokens: TokenUsage(input: 16)),
        ]
        let s = UsageAggregator.snapshot(entries: entries, now: now, calendar: utc, pricing: .standard)
        #expect(s.recentDays.count == 30)
        #expect(s.recentDays[29].tokens.input == 1)
        #expect(s.recentDays[28].tokens.input == 2)
        #expect(s.recentDays[27].tokens.input == 4)
        #expect(s.recentDays[0].tokens.input == 8)
        #expect(s.recentDays.reduce(0) { $0 + $1.tokens.input } == 15) // 30일 밖의 e는 빠진다
        // 프로젝트별 집계는 이번 주(11-30~)만 대상이다.
        #expect(s.weekByProject.mapValues(\.tokens.input) == ["/work/alpha": 5, "/work/beta": 2])
    }
}

@Suite struct DiskCacheTests {
    let now = date("2026-12-02T12:00:00Z")

    @Test func claudeProviderResumesFromSavedOffsets() async throws {
        let root = try tempDirectory()
        let cache = try tempDirectory()
        let file = root.appending(path: "sess.jsonl")
        try Data((claudeLine(id: "m1", output: 5) + "\n").utf8).write(to: file)

        let first = ClaudeCodeProvider(roots: [root], calendar: utc, cacheDirectory: cache)
        #expect(try await first.fetchUsage(now: now).today.tokens.output == 5)
        #expect(FileManager.default.fileExists(atPath: cache.appending(path: "claude.plist").path))

        // 로그 파일을 지워도 새 인스턴스가 캐시에서 값을 복원하면, 원본을 다시 읽지 않았다는 뜻이다.
        try FileManager.default.removeItem(at: file)
        let second = ClaudeCodeProvider(roots: [root], calendar: utc, cacheDirectory: cache)
        let restored = try await second.fetchUsage(now: now)
        #expect(restored.today.tokens.output == 5)
        #expect(restored.weekByProject.keys.sorted() == ["/work/alpha"])

        // 읽는 위치가 다르면 캐시를 쓰지 않는다.
        let other = try tempDirectory()
        let third = ClaudeCodeProvider(roots: [other], calendar: utc, cacheDirectory: cache)
        #expect(try await third.fetchUsage(now: now).today.tokens.output == 0)
    }

    @Test func malformedUsageLinesAreCounted() async throws {
        let root = try tempDirectory()
        let lines = [
            claudeLine(id: "m1", output: 5),
            #"{"message":{"usage": BROKEN"#,
            #"{"type":"user","message":{"role":"user","content":"plain"}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: root.appending(path: "sess.jsonl"))

        let s = try await ClaudeCodeProvider(roots: [root], calendar: utc).fetchUsage(now: now)
        #expect(s.today.tokens.output == 5)
        #expect(s.diagnostics == ProviderDiagnostics(filesScanned: 1, malformedLines: 1))
    }

    @Test func fileEntryCacheReusesStoredResultForUnchangedFile() throws {
        let root = try tempDirectory()
        let storage = try tempDirectory().appending(path: "cache.plist")
        try Data("x\n".utf8).write(to: root.appending(path: "a.jsonl"))
        let cutoff = Date(timeIntervalSinceNow: -3600)

        var parses = 0
        let parse: (URL, Data) -> ParsedFile = { _, _ in
            parses += 1
            return ParsedFile(entries: [UsageEntry(key: "k", timestamp: Date(), model: "m", tokens: TokenUsage(input: 3))])
        }

        var first = FileEntryCache(storage: storage)
        #expect(first.scan(roots: [root], ext: "jsonl", cutoff: cutoff, parse: parse).uniqueEntries().count == 1)
        var second = FileEntryCache(storage: storage)
        #expect(second.scan(roots: [root], ext: "jsonl", cutoff: cutoff, parse: parse).uniqueEntries().first?.tokens.input == 3)
        #expect(parses == 1)
    }
}

@Suite struct CodexAccuracyTests {
    let now = date("2026-12-02T12:00:00Z")

    @Test func forkedSessionCopiesAreCountedOnce() async throws {
        let root = try tempDirectory()
        let context = #"{"timestamp":"2026-12-02T01:00:00.000Z","type":"turn_context","payload":{"model":"gpt-5.5","cwd":"/work/alpha"}}"#
        let shared = codexTokenCount("2026-12-02T01:00:01.000Z", input: 100, output: 10, total: 110)
        let original = [context, shared, codexTokenCount("2026-12-02T01:00:02.000Z", input: 200, output: 20, total: 330)]
        // fork한 세션은 앞부분을 원래 시각 그대로 복사한 뒤 자기 요청을 이어 쓴다.
        let fork = [context, shared, codexTokenCount("2026-12-02T02:00:00.000Z", input: 50, output: 5, total: 165)]
        try Data((original.joined(separator: "\n") + "\n").utf8).write(to: root.appending(path: "rollout-a.jsonl"))
        try Data((fork.joined(separator: "\n") + "\n").utf8).write(to: root.appending(path: "rollout-b.jsonl"))

        let s = await CodexProvider(roots: [root], calendar: utc).fetchUsage(now: now)
        #expect(s.today.tokens.total == 110 + 220 + 55)
        #expect(s.weekByProject["/work/alpha"]?.tokens.total == 385)
        #expect(s.diagnostics.filesScanned == 2)
    }

    @Test func reportsLatestUnexpiredPlanLimits() async throws {
        let root = try tempDirectory()
        let future = Int(now.timeIntervalSince1970) + 3600
        let past = Int(now.timeIntervalSince1970) - 60
        let old = #"{"primary":{"used_percent":90.0,"window_minutes":300,"resets_at":\#(future)}}"#
        let latest = #"{"primary":{"used_percent":12.0,"window_minutes":300,"resets_at":\#(past)},"secondary":{"used_percent":34.5,"window_minutes":10080,"resets_at":\#(future)},"credits":null}"#
        let lines = [
            codexTokenCount("2026-12-02T01:00:00.000Z", input: 1, output: 1, total: 2, limits: old),
            codexTokenCount("2026-12-02T02:00:00.000Z", input: 1, output: 1, total: 4, limits: latest),
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: root.appending(path: "rollout-a.jsonl"))

        let s = await CodexProvider(roots: [root], calendar: utc).fetchUsage(now: now)
        // 가장 최근 기록만 쓰고, 그중 초기화 시각이 지난 5시간 창은 뺀다.
        #expect(s.limits == [UsageLimit(windowMinutes: 10080, usedPercent: 34.5, resetsAt: Date(timeIntervalSince1970: Double(future)))])
    }
}

@Suite struct OtherProviderDetailTests {
    let now = date("2026-12-02T12:00:00Z")

    @Test func piReadsProjectFromSessionHeader() async throws {
        let root = try tempDirectory()
        let lines = [
            #"{"type":"session","version":3,"id":"s","timestamp":"2026-12-02T01:00:00.000Z","cwd":"/work/gamma"}"#,
            #"{"type":"message","id":"m1","timestamp":"2026-12-02T01:00:01.000Z","message":{"role":"assistant","model":"gpt-5.5","usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"cost":{"total":0}}}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: root.appending(path: "s.jsonl"))
        let s = await PiProvider(roots: [root], calendar: utc).fetchUsage(now: now)
        #expect(s.today.tokens.total == 15)
        #expect(s.weekByProject.keys.sorted() == ["/work/gamma"])
    }

    @Test func openCodeFallsBackToLegacyJSONStorage() async throws {
        let dir = try tempDirectory()
        let session = dir.appending(path: "storage/message/ses_1")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let created = Int(date("2026-12-02T01:00:00Z").timeIntervalSince1970 * 1000)
        try Data(#"{"id":"msg_1","role":"assistant","modelID":"gpt-5.5","cost":0,"path":{"cwd":"/work/delta","root":"/work/delta"},"time":{"created":\#(created)},"tokens":{"input":100,"output":20,"reasoning":5,"cache":{"read":7,"write":0}}}"#.utf8)
            .write(to: session.appending(path: "msg_1.json"))
        try Data(#"{"id":"msg_0","role":"user","time":{"created":\#(created)}}"#.utf8)
            .write(to: session.appending(path: "msg_0.json"))

        let provider = OpenCodeProvider(database: dir.appending(path: "opencode.db"), calendar: utc)
        #expect(provider.isAvailable)
        let s = try await provider.fetchUsage(now: now)
        #expect(s.today.tokens == TokenUsage(input: 100, output: 25, cacheRead: 7))
        #expect(s.weekByProject.keys.sorted() == ["/work/delta"])
    }
}

@Suite struct DisplayAndExportTests {
    @Test func budgetLevels() {
        #expect(BudgetLevel.level(spent: 7.9, budget: 10) == .none)
        #expect(BudgetLevel.level(spent: 8, budget: 10) == .warning)
        #expect(BudgetLevel.level(spent: 10, budget: 10) == .exceeded)
        #expect(BudgetLevel.level(spent: 100, budget: 0) == .none) // 0은 예산 미사용
        #expect(BudgetLevel.warning < BudgetLevel.exceeded)
    }

    @Test func costDisplayConvertsCurrency() {
        #expect(CostDisplay.usd.string(12.345) == "$12.35")
        #expect(CostDisplay(currency: .krw, krwPerUSD: 1400).string(12.345) == "₩17,283")
        #expect(CostDisplay(currency: .krw, krwPerUSD: 0).string(1) == "$1.00") // 환율 미입력
    }

    @Test func exportsJSONAndCSV() throws {
        let now = date("2026-12-02T12:00:00Z")
        let snapshot = UsageAggregator.snapshot(entries: [
            UsageEntry(key: "a", timestamp: date("2026-12-02T01:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 1_000_000)),
            UsageEntry(key: "b", timestamp: date("2026-12-01T01:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 500_000)),
        ], now: now, calendar: utc, pricing: .standard)
        let results = [UsageExport.ProviderResult(id: "claude", name: "Claude Code", snapshot: snapshot)]

        let csv = UsageExport.csv(results, calendar: utc, from: "2026-12-01", to: "2026-12-02")
        #expect(csv == "date,provider,tokens,cost_usd\n2026-12-01,claude,500000,2.0000\n2026-12-02,claude,1000000,4.0000\n")
        #expect(UsageExport.csv(results, calendar: utc).split(separator: "\n").count == 31)

        let json = try JSONSerialization.jsonObject(with: UsageExport.json(results, calendar: utc)) as? [String: Any]
        let provider = try #require((json?["providers"] as? [[String: Any]])?.first)
        #expect(provider["id"] as? String == "claude")
        #expect((provider["today"] as? [String: Any])?["costUSD"] as? Double == 4)
        #expect((provider["recentDays"] as? [[String: Any]])?.last?["date"] as? String == "2026-12-02")
        #expect((provider["weekDaily"] as? [[String: Any]])?.first?["date"] as? String == "2026-11-30")
    }
}
