import Foundation

/// 요청 1건(또는 합산 구간)의 토큰 수.
public struct TokenUsage: Sendable, Equatable {
    public var input = 0
    public var output = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var cacheRead = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    public var total: Int { input + output + cacheWrite + cacheRead }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheWrite5m += rhs.cacheWrite5m
        lhs.cacheWrite1h += rhs.cacheWrite1h
        lhs.cacheRead += rhs.cacheRead
    }
}

/// 로그에서 읽은 API 응답 1건.
public struct UsageEntry: Sendable, Equatable {
    /// 중복 제거 키. 같은 응답이 로그에 여러 줄로 기록되므로 이 키로 1건만 남긴다.
    public var key: String
    public var timestamp: Date
    public var model: String
    public var tokens: TokenUsage

    public init(key: String, timestamp: Date, model: String, tokens: TokenUsage) {
        self.key = key
        self.timestamp = timestamp
        self.model = model
        self.tokens = tokens
    }
}

public struct ModelUsage: Sendable, Equatable {
    public var tokens = TokenUsage()
    /// API 정가 기준 추정 비용(USD). 단가표에 없는 모델은 0.
    public var cost = 0.0
}

/// 한 기간(오늘/이번 주/이번 달)의 합계.
public struct PeriodUsage: Sendable, Equatable {
    public var tokens = TokenUsage()
    public var cost = 0.0
    public var byModel: [String: ModelUsage] = [:]

    public init() {}
}

public struct UsageSnapshot: Sendable, Equatable {
    public var today = PeriodUsage()
    public var week = PeriodUsage()
    public var month = PeriodUsage()
    /// 단가표에 없어 비용이 0으로 계산된 모델 ID.
    public var unpricedModels: Set<String> = []
    public var fetchedAt: Date

    public init(fetchedAt: Date) {
        self.fetchedAt = fetchedAt
    }
}

/// AI provider 1개의 사용량 조회. provider를 추가할 때 이 프로토콜을 구현한다.
public protocol UsageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func fetchUsage(now: Date) async throws -> UsageSnapshot
}
