import Foundation

/// pi coding agent 세션 로그(JSONL)를 `UsageEntry`로 변환한다.
/// `type`이 `message`이고 `message.role`이 `assistant`인 줄의 `message.usage`만 대상이다.
/// 파일 첫 부분의 `type: session` 줄에 작업 디렉터리(`cwd`)가 있다.
public struct PiLogParser {
    private let decoder = JSONDecoder()
    private static let usageMarker = Data("\"usage\"".utf8)
    private static let sessionMarker = Data("\"session\"".utf8)

    public init() {}

    /// 줄 1개를 변환한다. 사용량 줄이 아니면 nil이다.
    public func parse(_ line: Data, project: String? = nil) -> UsageEntry? {
        (try? parseChecked(line, project: project)) ?? nil
    }

    /// `parse`와 같지만 JSON 해석에 실패하면 오류를 던진다.
    func parseChecked(_ line: Data, project: String?) throws -> UsageEntry? {
        guard line.range(of: Self.usageMarker) != nil else { return nil }
        let raw = try decoder.decode(Line.self, from: line)
        guard raw.type == "message",
              let id = raw.id,
              let message = raw.message, message.role == "assistant",
              let usage = message.usage,
              let timestamp = raw.timestamp.flatMap(ClaudeLogParser.parseDate)
        else { return nil }

        let tokens = TokenUsage(
            input: usage.input ?? 0,
            output: usage.output ?? 0,
            cacheWrite5m: usage.cacheWrite ?? 0,
            cacheRead: usage.cacheRead ?? 0
        )
        // 오류로 끝난 응답은 usage가 전부 0으로 기록된다.
        guard tokens.total > 0 else { return nil }

        return UsageEntry(
            key: "pi:\(id)",
            timestamp: timestamp,
            model: message.model ?? "unknown",
            tokens: tokens,
            reportedCost: usage.cost?.total,
            project: project
        )
    }

    func parseFile(_ data: Data) -> ParsedFile {
        var result = ParsedFile()
        var project: String?
        for line in data.split(separator: 0x0A) {
            if project == nil, line.range(of: Self.sessionMarker) != nil,
               let header = try? decoder.decode(Line.self, from: line), header.type == "session" {
                project = header.cwd
                continue
            }
            do {
                if let entry = try parseChecked(Data(line), project: project) { result.entries.append(entry) }
            } catch {
                result.malformedLines += 1
            }
        }
        return result
    }

    private struct Line: Decodable {
        var type: String?
        var id: String?
        var timestamp: String?
        var cwd: String?
        var message: Message?
    }

    private struct Message: Decodable {
        var role: String?
        var model: String?
        var usage: Usage?
    }

    private struct Usage: Decodable {
        var input: Int?
        var output: Int?
        var cacheRead: Int?
        var cacheWrite: Int?
        var cost: Cost?
    }

    private struct Cost: Decodable {
        var total: Double?
    }
}

/// pi coding agent가 `~/.pi/agent/sessions`에 남기는 세션 로그를 집계한다.
public actor PiProvider: UsageProvider {
    public nonisolated let id = "pi"
    public nonisolated let displayName = "pi"

    private let roots: [URL]
    private let calendar: Calendar
    private let pricing: PricingTable
    private let parser = PiLogParser()
    private var cache: FileEntryCache

    public static var defaultRoots: [URL] { ProviderPaths.resolve().piRoots }

    public init(
        roots: [URL] = PiProvider.defaultRoots,
        calendar: Calendar = .current,
        pricing: PricingTable = .standard,
        cacheDirectory: URL? = nil
    ) {
        self.roots = roots
        self.calendar = calendar
        self.pricing = pricing
        self.cache = FileEntryCache(storage: cacheDirectory?.appending(path: "pi.plist"))
    }

    public nonisolated var isAvailable: Bool {
        roots.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    public nonisolated var watchedPaths: [URL] { roots }

    public func fetchUsage(now: Date) -> UsageSnapshot {
        let cutoff = UsageAggregator.windowStart(now: now, calendar: calendar)
        let parser = parser
        let files = cache.scan(roots: roots, ext: "jsonl", cutoff: cutoff) { _, data in parser.parseFile(data) }
        var snapshot = UsageAggregator.snapshot(entries: files.uniqueEntries(), now: now, calendar: calendar, pricing: pricing)
        snapshot.diagnostics = files.diagnostics
        return snapshot
    }
}
