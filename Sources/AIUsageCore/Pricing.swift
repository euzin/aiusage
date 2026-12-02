import Foundation

/// 모델 1개의 토큰 단가. 단위는 USD / 100만 토큰.
public struct ModelPricing: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double

    /// 캐시 쓰기 단가를 주지 않으면 input 단가의 1.25배(5분 TTL), 2배(1시간 TTL)로 계산한다.
    public init(input: Double, output: Double, cacheRead: Double, cacheWrite5m: Double? = nil, cacheWrite1h: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m ?? input * 1.25
        self.cacheWrite1h = cacheWrite1h ?? input * 2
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

    /// `overrides`의 항목을 이 표 위에 덮어쓴 새 표. 접두사가 같으면 `overrides` 값을 쓴다.
    public func merging(_ overrides: PricingTable) -> PricingTable {
        let replaced = Set(overrides.rows.map(\.prefix))
        return PricingTable(rows: rows.filter { !replaced.contains($0.prefix) } + overrides.rows)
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

    /// OpenAI API 정가(2026-12-02, developers.openai.com/api/docs/pricing 의 Standard tier).
    /// - 27.2만 토큰 초과 프롬프트의 long context 단가는 반영하지 않고 short context 단가만 쓴다.
    /// - Codex·opencode·pi 로그에는 cache write 토큰이 따로 기록되지 않아 cache write 단가는 쓰이지 않는다.
    /// - `-pro` 모델은 cached input 단가가 없어 input 단가를 그대로 쓴다.
    /// - 접두사 매칭이라 `gpt-5`가 `gpt-5.x` 전체에 걸리지 않도록 세부 버전을 모두 적는다.
    public static let openAI = PricingTable(rows: [
        ("gpt-6.2-astra", ModelPricing(input: 8, output: 40, cacheRead: 0.40)),
        ("gpt-6.2-sol", ModelPricing(input: 2, output: 10, cacheRead: 0.10)),
        ("gpt-6.1-sol", ModelPricing(input: 2, output: 10, cacheRead: 0.10)),
        ("gpt-6.1-terra", ModelPricing(input: 1, output: 5, cacheRead: 0.05)),
        ("gpt-6-astra", ModelPricing(input: 10, output: 50, cacheRead: 1.00)),
        ("gpt-6-sol", ModelPricing(input: 2, output: 10, cacheRead: 0.20)),
        ("gpt-6-luna", ModelPricing(input: 0.10, output: 0.50, cacheRead: 0.01)),
        ("gpt-5.6-sol", ModelPricing(input: 5, output: 30, cacheRead: 0.50)),
        ("gpt-5.6-terra", ModelPricing(input: 2, output: 12, cacheRead: 0.20)),
        ("gpt-5.6-luna", ModelPricing(input: 0.20, output: 1.20, cacheRead: 0.02)),
        ("gpt-5.5-pro", ModelPricing(input: 30, output: 180, cacheRead: 30)),
        ("gpt-5.5", ModelPricing(input: 5, output: 30, cacheRead: 0.50)),
        ("gpt-5.4-pro", ModelPricing(input: 30, output: 180, cacheRead: 30)),
        ("gpt-5.4-mini", ModelPricing(input: 0.75, output: 4.50, cacheRead: 0.075)),
        ("gpt-5.4-nano", ModelPricing(input: 0.20, output: 1.25, cacheRead: 0.02)),
        ("gpt-5.4", ModelPricing(input: 2.50, output: 15, cacheRead: 0.25)),
        ("gpt-5.3-codex", ModelPricing(input: 1.75, output: 14, cacheRead: 0.175)),
        ("gpt-5.2-pro", ModelPricing(input: 21, output: 168, cacheRead: 21)),
        ("gpt-5.2", ModelPricing(input: 1.75, output: 14, cacheRead: 0.175)),
        ("gpt-5.1", ModelPricing(input: 1.25, output: 10, cacheRead: 0.125)),
        ("gpt-5-pro", ModelPricing(input: 15, output: 120, cacheRead: 15)),
        ("gpt-5-mini", ModelPricing(input: 0.25, output: 2, cacheRead: 0.025)),
        ("gpt-5-nano", ModelPricing(input: 0.05, output: 0.40, cacheRead: 0.005)),
    ])

    /// 모든 provider가 공통으로 쓰는 기본 단가표. 모델 ID 접두사가 겹치지 않아 한 표로 합친다.
    public static let standard = PricingTable(rows: anthropic.rows + openAI.rows)
}

// MARK: - 사용자 단가 파일

/// 사용자 단가 파일(JSON)의 형식. 기본 단가표에 없는 모델을 추가하거나 값을 바꿀 때 쓴다.
///
/// ```json
/// { "models": [ { "prefix": "my-model", "input": 1.0, "output": 2.0, "cacheRead": 0.1 } ] }
/// ```
/// 단위는 USD / 100만 토큰. `cacheRead`를 생략하면 `input`과 같은 값을 쓰고,
/// `cacheWrite5m`·`cacheWrite1h`를 생략하면 input의 1.25배·2배를 쓴다.
public struct PricingFile: Codable, Sendable {
    public struct Model: Codable, Sendable {
        public var prefix: String
        public var input: Double
        public var output: Double
        public var cacheRead: Double?
        public var cacheWrite5m: Double?
        public var cacheWrite1h: Double?
    }

    public var models: [Model]

    public var table: PricingTable {
        PricingTable(rows: models.map {
            ($0.prefix, ModelPricing(
                input: $0.input,
                output: $0.output,
                cacheRead: $0.cacheRead ?? $0.input,
                cacheWrite5m: $0.cacheWrite5m,
                cacheWrite1h: $0.cacheWrite1h
            ))
        })
    }

    /// `~/Library/Application Support/AIUsage/pricing.json`
    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "AIUsage/pricing.json")
    }

    /// 처음 만들 때 넣는 내용. 항목이 비어 있어 기본 단가표를 그대로 쓰게 된다.
    public static let template = """
    {
      "models": [
      ],
      "example": { "prefix": "my-local-model", "input": 0, "output": 0, "cacheRead": 0 }
    }

    """
}

extension PricingTable {
    /// 기본 단가표에 사용자 단가 파일을 덮어쓴 표. 파일이 없으면 기본 단가표다.
    /// 파일이 있는데 형식이 틀리면 오류를 던진다(조용히 무시하면 사용자가 값이 왜 안 바뀌는지 알 수 없다).
    public static func standard(userFile: URL) throws -> PricingTable {
        guard FileManager.default.fileExists(atPath: userFile.path) else { return .standard }
        let file = try JSONDecoder().decode(PricingFile.self, from: Data(contentsOf: userFile))
        return PricingTable.standard.merging(file.table)
    }
}
