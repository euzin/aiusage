import Foundation
import SQLite3
import Testing
@testable import AIUsageCore

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 2 // 월요일 시작
    return c
}

private func date(_ s: String) -> Date { ClaudeLogParser.parseDate(s)! }

private func entry(_ key: String, _ timestamp: String, input: Int, model: String = "claude-opus-5-5", cost: Double? = nil) -> UsageEntry {
    UsageEntry(key: key, timestamp: date(timestamp), model: model, tokens: TokenUsage(input: input), reportedCost: cost)
}

private func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "aiusage-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct WeekComparisonTests {
    // 2026-12-02는 수요일. 이번 주 = 11-30(월)~, 전주 = 11-23(월)~11-29(일).
    let now = date("2026-12-02T12:00:00Z")

    @Test func splitsThisWeekAndLastWeekByDay() {
        let s = UsageAggregator.snapshot(entries: [
            entry("a", "2026-11-30T10:00:00Z", input: 1), // 이번 주 월
            entry("b", "2026-12-02T09:00:00Z", input: 2), // 이번 주 수
            entry("c", "2026-11-23T00:00:00Z", input: 10), // 전주 월 (경계 포함)
            entry("d", "2026-11-25T11:59:00Z", input: 20), // 전주 수, 같은 시각 이전
            entry("e", "2026-11-25T12:01:00Z", input: 40), // 전주 수, 같은 시각 이후
            entry("f", "2026-11-29T23:59:00Z", input: 80), // 전주 일
            entry("g", "2026-11-22T23:59:00Z", input: 1000), // 전전주. 이번 달이라 month에만 들어간다.
        ], now: now, calendar: utc, pricing: .standard)

        #expect(s.week.tokens.input == 3)
        #expect(s.lastWeek.tokens.input == 150)
        #expect(s.lastWeekToDate.tokens.input == 30)
        #expect(s.weekDaily.map(\.tokens.input) == [1, 0, 2, 0, 0, 0, 0])
        #expect(s.lastWeekDaily.map(\.tokens.input) == [10, 0, 60, 0, 0, 0, 80])
        #expect(s.month.tokens.input == 2)
        #expect(s.weekStart == date("2026-11-30T00:00:00Z"))
    }

    @Test func windowStartCoversLastWeek() {
        // 최근 30일(오늘 포함)의 첫 날이 전주 시작(11-23)과 이번 달 1일보다 이르다.
        #expect(UsageAggregator.windowStart(now: now, calendar: utc) == date("2026-11-03T00:00:00Z"))
        #expect(UsageAggregator.windowStart(now: date("2026-11-27T12:00:00Z"), calendar: utc) == date("2026-10-29T00:00:00Z"))
        // 31일인 달의 말일에는 이번 달 1일이 가장 이르다.
        #expect(UsageAggregator.windowStart(now: date("2026-12-31T12:00:00Z"), calendar: utc) == date("2026-12-01T00:00:00Z"))
    }

    @Test func reportedCostOverridesPricingTable() {
        let s = UsageAggregator.snapshot(entries: [
            entry("a", "2026-12-02T01:00:00Z", input: 1_000_000, cost: 0.5),
            entry("b", "2026-12-02T01:00:00Z", input: 1_000_000, cost: 0), // 0이면 단가표로 계산
            entry("c", "2026-12-02T01:00:00Z", input: 1_000_000, model: "local-model", cost: 0),
        ], now: now, calendar: utc, pricing: .standard)
        #expect(abs(s.today.cost - 4.5) < 1e-9)
        #expect(s.unpricedModels == ["local-model"])
    }

    @Test func mergeSumsEveryPeriod() throws {
        let a = UsageAggregator.snapshot(entries: [entry("a", "2026-12-02T01:00:00Z", input: 1), entry("b", "2026-11-24T01:00:00Z", input: 10)],
                                         now: now, calendar: utc, pricing: .standard)
        let b = UsageAggregator.snapshot(entries: [entry("c", "2026-12-01T01:00:00Z", input: 100, model: "gpt-5.5")],
                                         now: now, calendar: utc, pricing: .standard)
        let merged = try #require(UsageSnapshot.merged([a, b]))
        #expect(merged.today.tokens.input == 1)
        #expect(merged.week.tokens.input == 101)
        #expect(merged.lastWeek.tokens.input == 10)
        #expect(merged.weekDaily.map(\.tokens.input) == [0, 100, 1, 0, 0, 0, 0])
        #expect(merged.week.byModel.keys.sorted() == ["claude-opus-5-5", "gpt-5.5"])
        #expect(UsageSnapshot.merged([]) == nil)
    }
}

@Suite struct CodexTests {
    private func tokenCount(_ timestamp: String, input: Int, cached: Int, output: Int, total: Int) -> String {
        #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"reasoning_output_tokens":1,"total_tokens":\#(input + output)}},"rate_limits":{}}}"#
    }

    private var log: String {
        [
            #"{"timestamp":"2026-12-02T01:00:00.000Z","type":"session_meta","payload":{"id":"s1","model_provider":"openai"}}"#,
            #"{"timestamp":"2026-12-02T01:00:01.000Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-5.5"}}"#,
            #"{"timestamp":"2026-12-02T01:00:02.000Z","type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            tokenCount("2026-12-02T01:00:03.000Z", input: 1000, cached: 400, output: 50, total: 1050),
            tokenCount("2026-12-02T01:00:04.000Z", input: 1000, cached: 400, output: 50, total: 1050), // 같은 값 재기록
            #"{"timestamp":"2026-12-02T01:00:05.000Z","type":"response_item","payload":{"type":"message","content":"\"token_count\" 라는 단어"}}"#,
            #"{"timestamp":"2026-12-02T01:00:06.000Z","type":"turn_context","payload":{"turn_id":"t2","model":"gpt-5.6-sol"}}"#,
            tokenCount("2026-12-02T01:00:07.000Z", input: 2000, cached: 0, output: 10, total: 3060),
        ].joined(separator: "\n") + "\n"
    }

    @Test func parsesTokenCountsWithModelFromTurnContext() {
        let entries = CodexLogParser().parse(Data(log.utf8), fileID: "f")
        #expect(entries.count == 2)
        #expect(entries[0].model == "gpt-5.5")
        // input_tokens는 cached 분을 포함하므로 뺀다.
        #expect(entries[0].tokens == TokenUsage(input: 600, output: 50, cacheRead: 400))
        #expect(entries[1].model == "gpt-5.6-sol")
        #expect(entries[1].tokens == TokenUsage(input: 2000, output: 10))
        #expect(entries[0].key != entries[1].key)
    }

    @Test func providerReadsNestedSessionFilesAndReparsesOnChange() async throws {
        let root = try tempDirectory()
        let dir = root.appending(path: "2026/12/02")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "rollout-a.jsonl")
        try Data(log.utf8).write(to: file)

        let provider = CodexProvider(roots: [root], calendar: utc)
        #expect(provider.isAvailable)
        let now = date("2026-12-02T12:00:00Z")
        let first = await provider.fetchUsage(now: now)
        #expect(first.today.tokens.total == 3060)
        // gpt-5.5: 600*5 + 50*30 + 400*0.5, gpt-5.6-sol: 2000*5 + 10*30 (USD / 100만 토큰)
        #expect(abs(first.today.cost - (4700 + 10300) / 1_000_000.0) < 1e-12)

        let more = log + tokenCount("2026-12-02T02:00:00.000Z", input: 5, cached: 0, output: 5, total: 3070) + "\n"
        try Data(more.utf8).write(to: file)
        #expect(await provider.fetchUsage(now: now).today.tokens.total == 3070)

        #expect(!CodexProvider(roots: [root.appending(path: "nope")]).isAvailable)
    }
}

@Suite struct PiTests {
    @Test func parsesAssistantUsageWithReportedCost() throws {
        let line = #"{"type":"message","id":"m1","parentId":"p","timestamp":"2026-12-02T01:00:00.000Z","message":{"role":"assistant","content":[],"provider":"openai-codex","model":"gpt-5.5","usage":{"input":10,"output":20,"cacheRead":30,"cacheWrite":40,"totalTokens":100,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0.25}}}}"#
        let entry = try #require(PiLogParser().parse(Data(line.utf8)))
        #expect(entry.key == "pi:m1")
        #expect(entry.model == "gpt-5.5")
        #expect(entry.tokens == TokenUsage(input: 10, output: 20, cacheWrite5m: 40, cacheRead: 30))
        #expect(entry.reportedCost == 0.25)
    }

    @Test func ignoresUserAndEmptyUsageLines() {
        let parser = PiLogParser()
        let user = #"{"type":"message","id":"m0","timestamp":"2026-12-02T01:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"\"usage\""}]}}"#
        let failed = #"{"type":"message","id":"m2","timestamp":"2026-12-02T01:00:00.000Z","message":{"role":"assistant","model":"gpt-5.5","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"cost":{"total":0}},"errorMessage":"x"}}"#
        #expect(parser.parse(Data(user.utf8)) == nil)
        #expect(parser.parse(Data(failed.utf8)) == nil)
    }
}

@Suite struct OpenCodeTests {
    /// opencode의 `message` 테이블 중 provider가 읽는 컬럼만 가진 임시 DB를 만든다.
    private func makeDatabase(rows: [(id: String, created: Date, data: String)]) throws -> URL {
        let url = try tempDirectory().appending(path: "opencode.db")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, "CREATE TABLE message (id text PRIMARY KEY, time_created integer NOT NULL, data text NOT NULL)", nil, nil, nil) == SQLITE_OK)
        for row in rows {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_prepare_v2(db, "INSERT INTO message (id, time_created, data) VALUES (?1, ?2, ?3)", -1, &statement, nil) == SQLITE_OK)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, row.id, -1, transient)
            sqlite3_bind_int64(statement, 2, Int64(row.created.timeIntervalSince1970 * 1000))
            sqlite3_bind_text(statement, 3, row.data, -1, transient)
            try #require(sqlite3_step(statement) == SQLITE_DONE)
        }
        return url
    }

    @Test func readsAssistantMessagesWithinWindow() async throws {
        let assistant = #"{"role":"assistant","modelID":"gpt-5.5","providerID":"openai","cost":0,"tokens":{"total":40603,"input":1333,"output":300,"reasoning":58,"cache":{"write":0,"read":38912}}}"#
        let db = try makeDatabase(rows: [
            ("m1", date("2026-12-02T01:00:00Z"), assistant),
            ("m2", date("2026-12-02T01:00:01Z"), #"{"role":"user"}"#),
            ("m3", date("2026-11-25T01:00:00Z"), assistant), // 전주
            ("m4", date("2026-10-01T01:00:00Z"), assistant), // 집계 구간 밖
        ])
        let provider = OpenCodeProvider(database: db, calendar: utc)
        #expect(provider.isAvailable)

        let s = try await provider.fetchUsage(now: date("2026-12-02T12:00:00Z"))
        // reasoning은 output에 합산한다.
        #expect(s.today.tokens == TokenUsage(input: 1333, output: 358, cacheRead: 38912))
        #expect(s.week.tokens.total == 40603)
        #expect(s.lastWeek.tokens.total == 40603)
        #expect(s.month.tokens.total == 40603)
    }

    @Test func missingTableIsReportedAsError() async throws {
        let empty = try tempDirectory().appending(path: "opencode.db")
        var db: OpaquePointer?
        try #require(sqlite3_open(empty.path, &db) == SQLITE_OK)
        sqlite3_exec(db, "CREATE TABLE other (id text PRIMARY KEY)", nil, nil, nil)
        sqlite3_close(db)

        await #expect(throws: OpenCodeProviderError.self) {
            _ = try await OpenCodeProvider(database: empty, calendar: utc).fetchUsage(now: Date())
        }
    }
}
