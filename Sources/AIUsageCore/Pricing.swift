import Foundation

/// 모델 1개의 토큰 단가. 단위는 USD / 100만 토큰.
public struct ModelPricing: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double

    /// 캐시 쓰기 단가는 input 단가의 1.25배(5분 TTL), 2배(1시간 TTL)다.
    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = input * 1.25
        self.cacheWrite1h = input * 2
    }

    public func cost(of t: TokenUsage) -> Double {
        (Double(t.input) * input
            + Double(t.output) * output
            + Double(t.cacheRead) * cacheRead
            + Double(t.cacheWrite5m) * cacheWrite5m
            + Double(t.cacheWrite1h) * cacheWrite1h) / 1_000_000
    }
}

public struct PricingTable: Sendable {
    /// (모델 ID 접두사, 단가). 조회 시 가장 긴 접두사가 일치하는 항목을 쓴다.
    /// 접두사 매칭이라 `claude-haiku-4-5-20251001` 같은 날짜 접미사 ID도 처리된다.
    private let rows: [(prefix: String, pricing: ModelPricing)]

    public init(rows: [(prefix: String, pricing: ModelPricing)]) {
        self.rows = rows.sorted { $0.prefix.count > $1.prefix.count }
    }

    public func pricing(for model: String) -> ModelPricing? {
        rows.first { model.hasPrefix($0.prefix) }?.pricing
    }

    /// Anthropic API 정가(2026-11 기준). 구독 플랜 사용자는 실제로 이 금액을 내지 않으며,
    /// 같은 사용량을 API로 썼을 때의 환산 금액이다.
    /// Haiku 5.5는 프롬프트 10만 토큰 초과 구간 단가가 따로 있지만 여기서는 기본 구간 단가만 쓴다.
    public static let anthropic = PricingTable(rows: [
        ("claude-fable-5-2", ModelPricing(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", ModelPricing(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-fable-5-1", ModelPricing(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-mythos-5-1", ModelPricing(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-fable-5", ModelPricing(input: 10, output: 50, cacheRead: 1.00)),
        ("claude-mythos-5", ModelPricing(input: 10, output: 50, cacheRead: 1.00)),
        ("claude-opus-5-5", ModelPricing(input: 4, output: 20, cacheRead: 0.20)),
        ("claude-opus-5", ModelPricing(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-8", ModelPricing(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-7", ModelPricing(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-6", ModelPricing(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-sonnet-5-5", ModelPricing(input: 2, output: 10, cacheRead: 0.10)),
        ("claude-sonnet-5", ModelPricing(input: 2, output: 10, cacheRead: 0.20)),
        ("claude-sonnet-4-6", ModelPricing(input: 3, output: 15, cacheRead: 0.30)),
        ("claude-haiku-5-5", ModelPricing(input: 0.10, output: 0.50, cacheRead: 0.01)),
        ("claude-haiku-4-5", ModelPricing(input: 1, output: 5, cacheRead: 0.10)),
    ])
}
