import Foundation

/// Claude Code 세션 로그(JSONL)의 한 줄을 `UsageEntry`로 변환한다.
/// `message.usage`가 있는 assistant 줄만 대상이고, 나머지 줄은 nil을 반환한다.
public struct ClaudeLogParser {
    private let decoder = JSONDecoder()
    private static let usageMarker = Data("\"usage\"".utf8)

    public init() {}

    public func parse(_ line: Data) -> UsageEntry? {
        (try? parseChecked(line)) ?? nil
    }

    /// `parse`와 같지만 JSON 해석에 실패하면 오류를 던진다.
    func parseChecked(_ line: Data) throws -> UsageEntry? {
        // 대부분의 줄(user, attachment 등)은 usage가 없으므로 JSON 디코딩 전에 걸러낸다.
        guard line.range(of: Self.usageMarker) != nil else { return nil }
        let raw = try decoder.decode(Line.self, from: line)
        guard let message = raw.message,
              let usage = message.usage,
              let model = message.model, model != "<synthetic>",
              let timestamp = raw.timestamp.flatMap(Self.parseDate)
        else { return nil }

        // message.id가 없으면 줄 단위 uuid로 대체한다. 둘 다 없으면 중복 여부를 알 수 없어 버린다.
        let key: String
        if let id = message.id {
            key = "\(id):\(raw.requestId ?? "")"
        } else if let uuid = raw.uuid {
            key = uuid
        } else {
            return nil
        }

        let cacheCreation = usage.cache_creation_input_tokens ?? 0
        let write1h = usage.cache_creation?.ephemeral_1h_input_tokens ?? 0
        // TTL별 내역이 없는 구버전 로그는 전량 5분 TTL로 계산한다.
        let write5m = usage.cache_creation?.ephemeral_5m_input_tokens ?? max(0, cacheCreation - write1h)

        return UsageEntry(
            key: key,
            timestamp: timestamp,
            model: model,
            tokens: TokenUsage(
                input: usage.input_tokens ?? 0,
                output: usage.output_tokens ?? 0,
                cacheWrite5m: write5m,
                cacheWrite1h: write1h,
                cacheRead: usage.cache_read_input_tokens ?? 0
            ),
            project: raw.cwd
        )
    }

    static func parseDate(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(string, strategy: .iso8601)
    }

    private struct Line: Decodable {
        var uuid: String?
        var timestamp: String?
        var requestId: String?
        var cwd: String?
        var message: Message?
    }

    private struct Message: Decodable {
        var id: String?
        var model: String?
        var usage: Usage?
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var output_tokens: Int?
        var cache_creation_input_tokens: Int?
        var cache_read_input_tokens: Int?
        var cache_creation: CacheCreation?
    }

    private struct CacheCreation: Decodable {
        var ephemeral_5m_input_tokens: Int?
        var ephemeral_1h_input_tokens: Int?
    }
}
