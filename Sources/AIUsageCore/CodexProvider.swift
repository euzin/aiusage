import Foundation

/// Codex CLI 세션 로그(rollout-*.jsonl) 1개를 `UsageEntry` 목록으로 변환한다.
///
/// - `turn_context` 줄의 `payload.model`·`payload.cwd`가 그 뒤 요청들의 모델과 작업 디렉터리다.
/// - `event_msg` / `token_count` 줄의 `info.last_token_usage`가 요청 1건의 토큰 수다.
///   같은 값이 연속으로 다시 기록되는 경우가 있어 `total_token_usage.total_tokens`가
///   직전과 같으면 건너뛴다.
/// - `input_tokens`는 cached 분을 포함하고 `output_tokens`는 reasoning 분을 포함한다.
/// - 같은 줄의 `rate_limits`에 구독 플랜 한도 사용률이 들어 있다.
public struct CodexLogParser {
    private let decoder = JSONDecoder()
    private static let tokenMarker = Data("\"token_count\"".utf8)
    private static let contextMarker = Data("\"turn_context\"".utf8)

    public init() {}

    public func parse(_ data: Data, fileID: String) -> [UsageEntry] {
        parseFile(data, fileID: fileID).entries
    }

    func parseFile(_ data: Data, fileID: String) -> ParsedFile {
        var result = ParsedFile()
        var model = "unknown"
        var project: String?
        var previousTotal: Int?

        for (index, line) in data.split(separator: 0x0A).enumerated() {
            let isToken = line.range(of: Self.tokenMarker) != nil
            guard isToken || line.range(of: Self.contextMarker) != nil else { continue }
            guard let raw = try? decoder.decode(Line.self, from: line) else {
                result.malformedLines += 1
                continue
            }

            if raw.type == "turn_context" {
                if let m = raw.payload?.model { model = m }
                if let cwd = raw.payload?.cwd { project = cwd }
                continue
            }
            guard raw.type == "event_msg", raw.payload?.type == "token_count",
                  let timestampText = raw.timestamp,
                  let timestamp = ClaudeLogParser.parseDate(timestampText)
            else { continue }

            if let limits = raw.payload?.rate_limits?.snapshot(observedAt: timestamp) {
                result.limits = limits
            }

            guard let info = raw.payload?.info, let last = info.last_token_usage else { continue }
            let total = info.total_token_usage?.total_tokens
            if let total, total == previousTotal { continue }
            previousTotal = total

            let input = last.input_tokens ?? 0
            let output = last.output_tokens ?? 0
            let cached = min(last.cached_input_tokens ?? 0, input)
            // 세션을 fork하면 이전 이벤트가 원래 시각 그대로 새 파일에 복사된다.
            // 시각과 누적 토큰 수가 같으면 같은 요청이므로 파일이 달라도 key가 같게 만든다.
            let key = total.map { "codex:\(timestampText):\($0):\(input):\(output)" } ?? "codex:\(fileID):\(index)"
            result.entries.append(UsageEntry(
                key: key,
                timestamp: timestamp,
                model: model,
                tokens: TokenUsage(input: input - cached, output: output, cacheRead: cached),
                project: project
            ))
        }
        return result
    }

    private struct Line: Decodable {
        var timestamp: String?
        var type: String?
        var payload: Payload?
    }

    private struct Payload: Decodable {
        var type: String?
        var model: String?
        var cwd: String?
        var info: Info?
        var rate_limits: RateLimits?
    }

    private struct Info: Decodable {
        var total_token_usage: Usage?
        var last_token_usage: Usage?
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var cached_input_tokens: Int?
        var output_tokens: Int?
        var total_tokens: Int?
    }

    private struct RateLimits: Decodable {
        var primary: Window?
        var secondary: Window?

        func snapshot(observedAt: Date) -> LimitSnapshot? {
            let limits = [primary, secondary].compactMap { window -> UsageLimit? in
                guard let window, let percent = window.used_percent, let minutes = window.window_minutes else { return nil }
                return UsageLimit(
                    windowMinutes: minutes,
                    usedPercent: percent,
                    resetsAt: window.resets_at.map { Date(timeIntervalSince1970: $0) }
                )
            }
            return limits.isEmpty ? nil : LimitSnapshot(observedAt: observedAt, limits: limits)
        }
    }

    private struct Window: Decodable {
        var used_percent: Double?
        var window_minutes: Int?
        /// epoch 초.
        var resets_at: Double?
    }
}

/// Codex CLI가 `~/.codex/sessions`, `~/.codex/archived_sessions`에 남기는 세션 로그를 집계한다.
public actor CodexProvider: UsageProvider {
    public nonisolated let id = "codex"
    public nonisolated let displayName = "Codex"

    private let roots: [URL]
    private let calendar: Calendar
    private let pricing: PricingTable
    private let parser = CodexLogParser()
    private var cache: FileEntryCache

    public static var defaultRoots: [URL] { ProviderPaths.resolve().codexRoots }

    public init(
        roots: [URL] = CodexProvider.defaultRoots,
        calendar: Calendar = .current,
        pricing: PricingTable = .standard,
        cacheDirectory: URL? = nil
    ) {
        self.roots = roots
        self.calendar = calendar
        self.pricing = pricing
        self.cache = FileEntryCache(storage: cacheDirectory?.appending(path: "codex.plist"))
    }

    public nonisolated var isAvailable: Bool {
        roots.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    public nonisolated var watchedPaths: [URL] { roots }

    public func fetchUsage(now: Date) -> UsageSnapshot {
        let cutoff = UsageAggregator.windowStart(now: now, calendar: calendar)
        let parser = parser
        let files = cache.scan(roots: roots, ext: "jsonl", cutoff: cutoff) { url, data in
            parser.parseFile(data, fileID: url.lastPathComponent)
        }
        var snapshot = UsageAggregator.snapshot(entries: files.uniqueEntries(), now: now, calendar: calendar, pricing: pricing)
        snapshot.diagnostics = files.diagnostics
        snapshot.limits = Self.currentLimits(files.compactMap(\.limits), now: now)
        return snapshot
    }

    /// 가장 최근에 기록된 한도 상태에서 아직 초기화되지 않은 창만 남긴다.
    /// 초기화 시각이 지난 창은 그 뒤 사용량을 로그로 알 수 없어 표시하지 않는다.
    static func currentLimits(_ snapshots: [LimitSnapshot], now: Date) -> [UsageLimit] {
        guard let latest = snapshots.max(by: { $0.observedAt < $1.observedAt }) else { return [] }
        return latest.limits.filter { ($0.resetsAt ?? .distantPast) > now }
    }
}
