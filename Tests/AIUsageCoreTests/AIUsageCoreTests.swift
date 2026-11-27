import Foundation
import Testing
@testable import AIUsageCore

private func line(
    id: String = "msg_1",
    requestId: String = "req_1",
    model: String = "claude-opus-5-5",
    timestamp: String = "2026-11-27T03:00:00.000Z",
    input: Int = 10,
    output: Int = 20,
    write5m: Int = 0,
    write1h: Int = 0,
    read: Int = 0
) -> String {
    """
    {"type":"assistant","uuid":"u-\(id)","requestId":"\(requestId)","timestamp":"\(timestamp)","message":{"id":"\(id)","model":"\(model)","role":"assistant","content":[],"usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":\(write5m + write1h),"cache_read_input_tokens":\(read),"cache_creation":{"ephemeral_5m_input_tokens":\(write5m),"ephemeral_1h_input_tokens":\(write1h)}}}}
    """
}

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 2 // 월요일 시작
    return c
}

private func date(_ s: String) -> Date { ClaudeLogParser.parseDate(s)! }

@Suite struct ParserTests {
    let parser = ClaudeLogParser()

    @Test func parsesAssistantUsage() throws {
        let entry = try #require(parser.parse(Data(line(input: 2, output: 154, write1h: 12368, read: 19289).utf8)))
        #expect(entry.key == "msg_1:req_1")
        #expect(entry.model == "claude-opus-5-5")
        #expect(entry.tokens == TokenUsage(input: 2, output: 154, cacheWrite5m: 0, cacheWrite1h: 12368, cacheRead: 19289))
        #expect(entry.timestamp == date("2026-11-27T03:00:00Z"))
    }

    @Test func ignoresLinesWithoutUsage() {
        #expect(parser.parse(Data(#"{"type":"user","message":{"role":"user","content":"\"usage\" 라는 단어"}}"#.utf8)) == nil)
        #expect(parser.parse(Data("not json".utf8)) == nil)
        #expect(parser.parse(Data(line(model: "<synthetic>").utf8)) == nil)
    }

    @Test func missingTTLBreakdownCountsAsFiveMinute() throws {
        let raw = #"{"timestamp":"2026-11-27T03:00:00Z","message":{"id":"m","model":"claude-sonnet-5-5","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":500}}}"#
        let entry = try #require(parser.parse(Data(raw.utf8)))
        #expect(entry.tokens.cacheWrite5m == 500)
        #expect(entry.tokens.cacheWrite1h == 0)
    }
}

@Suite struct PricingTests {
    @Test func longestPrefixWins() {
        let table = PricingTable.anthropic
        #expect(table.pricing(for: "claude-fable-5-2")?.input == 8)
        #expect(table.pricing(for: "claude-fable-5")?.input == 10)
        #expect(table.pricing(for: "claude-opus-5-5")?.input == 4)
        #expect(table.pricing(for: "claude-opus-5")?.input == 5)
        #expect(table.pricing(for: "claude-haiku-4-5-20251001")?.output == 5)
        #expect(table.pricing(for: "gpt-unknown") == nil)
    }

    @Test func costUsesSeparateCacheRates() throws {
        let p = try #require(PricingTable.anthropic.pricing(for: "claude-opus-5-5"))
        let tokens = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        // 4 + 20 + 5(1.25x) + 8(2x) + 0.20
        #expect(abs(p.cost(of: tokens) - 37.20) < 1e-9)
    }
}

@Suite struct AggregatorTests {
    @Test func splitsByCalendarPeriods() {
        // 2026-11-27은 금요일. 주 시작(월) = 11-23, 월 시작 = 11-01.
        let now = date("2026-11-27T12:00:00Z")
        let entries = [
            UsageEntry(key: "a", timestamp: date("2026-11-27T01:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 1)),
            UsageEntry(key: "b", timestamp: date("2026-11-24T01:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 10)),
            UsageEntry(key: "c", timestamp: date("2026-11-02T01:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 100)),
            UsageEntry(key: "d", timestamp: date("2026-10-31T23:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 1000)),
            UsageEntry(key: "e", timestamp: date("2026-11-27T02:00:00Z"), model: "mystery-model", tokens: TokenUsage(input: 5)),
        ]
        let s = UsageAggregator.snapshot(entries: entries, now: now, calendar: utc, pricing: .anthropic)
        #expect(s.today.tokens.input == 6)
        #expect(s.week.tokens.input == 16)
        #expect(s.month.tokens.input == 116)
        #expect(s.unpricedModels == ["mystery-model"])
        #expect(s.month.byModel["claude-opus-5-5"]?.tokens.input == 111)
        #expect(abs(s.today.cost - 4.0 / 1_000_000) < 1e-12)
    }

    @Test func weekSpanningPreviousMonthIsIncluded() {
        // 2026-12-02는 수요일. 주 시작(월) = 11-30으로 지난달에 걸친다.
        let now = date("2026-12-02T12:00:00Z")
        let entries = [
            UsageEntry(key: "a", timestamp: date("2026-11-30T10:00:00Z"), model: "claude-opus-5-5", tokens: TokenUsage(input: 7)),
        ]
        let s = UsageAggregator.snapshot(entries: entries, now: now, calendar: utc, pricing: .anthropic)
        #expect(s.week.tokens.input == 7)
        #expect(s.month.tokens.input == 0)
    }
}

@Suite struct ClaudeCodeProviderTests {
    let root: URL
    let now = date("2026-11-27T12:00:00Z")

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "aiusage-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "proj/sess/subagents"), withIntermediateDirectories: true)
    }

    private func write(_ lines: [String], to relative: String, terminated: Bool = true) throws {
        let text = lines.joined(separator: "\n") + (terminated ? "\n" : "")
        try Data(text.utf8).write(to: root.appending(path: relative))
    }

    private func append(_ text: String, to relative: String) throws {
        let handle = try FileHandle(forWritingTo: root.appending(path: relative))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test func deduplicatesAcrossLinesAndFiles() async throws {
        try write([
            line(id: "m1", output: 5),
            line(id: "m1", output: 20), // 같은 응답의 나중 기록
            line(id: "m2", output: 1),
        ], to: "proj/sess.jsonl")
        try write([
            line(id: "m2", output: 1), // 다른 파일에 복사된 같은 응답
            line(id: "m3", output: 100),
        ], to: "proj/sess/subagents/agent-a.jsonl")

        let provider = ClaudeCodeProvider(roots: [root], calendar: utc)
        let s = try await provider.fetchUsage(now: now)
        #expect(s.today.tokens.output == 121)
        #expect(s.today.tokens.input == 30)
    }

    @Test func readsOnlyAppendedLinesOnNextFetch() async throws {
        try write([line(id: "m1", output: 5)], to: "proj/sess.jsonl")
        let provider = ClaudeCodeProvider(roots: [root], calendar: utc)
        #expect(try await provider.fetchUsage(now: now).today.tokens.output == 5)

        // 개행 없이 끝나는 줄(쓰는 중)은 완성될 때까지 집계하지 않는다.
        let next = line(id: "m2", output: 7)
        let cut = next.index(next.startIndex, offsetBy: 40)
        try append(String(next[..<cut]), to: "proj/sess.jsonl")
        #expect(try await provider.fetchUsage(now: now).today.tokens.output == 5)

        try append(String(next[cut...]) + "\n", to: "proj/sess.jsonl")
        #expect(try await provider.fetchUsage(now: now).today.tokens.output == 12)
    }

    @Test func throwsWhenLogDirectoryIsMissing() async {
        let provider = ClaudeCodeProvider(roots: [root.appending(path: "nope")], calendar: utc)
        await #expect(throws: ClaudeCodeProviderError.self) {
            _ = try await provider.fetchUsage(now: now)
        }
    }
}
