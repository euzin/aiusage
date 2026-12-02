import Foundation

public enum UsageFormat {
    /// 1234 → "1.2K", 1_234_567 → "1.2M", 2_500_000_000 → "2.5B"
    public static func tokens(_ value: Int) -> String {
        let v = Double(value)
        switch v {
        case 1_000_000_000...: return String(format: "%.1fB", v / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", v / 1_000_000)
        case 1_000...: return String(format: "%.1fK", v / 1_000)
        default: return "\(value)"
        }
    }

    public static func cost(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }
}

/// 비용 표시 통화. 집계는 항상 USD로 하고 표시할 때만 환산한다.
public struct CostDisplay: Sendable, Equatable {
    public enum Currency: String, Sendable, CaseIterable, Identifiable {
        case usd, krw
        public var id: String { rawValue }
    }

    public var currency: Currency
    /// 1 USD당 원화. 사용자가 설정에 입력한 고정값이다(환율을 네트워크로 조회하지 않는다).
    public var krwPerUSD: Double

    public static let usd = CostDisplay(currency: .usd, krwPerUSD: 0)

    public init(currency: Currency, krwPerUSD: Double) {
        self.currency = currency
        self.krwPerUSD = krwPerUSD
    }

    /// USD 금액을 설정된 통화 문자열로 바꾼다. 환율이 0 이하면 USD로 표시한다.
    public func string(_ usd: Double) -> String {
        guard currency == .krw, krwPerUSD > 0 else { return UsageFormat.cost(usd) }
        let won = Int((usd * krwPerUSD).rounded())
        return "₩" + won.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }
}

/// 예산 대비 사용 비율이 넘은 단계.
public enum BudgetLevel: Int, Sendable, Comparable {
    case none = 0
    /// 예산의 80% 이상.
    case warning = 80
    /// 예산의 100% 이상.
    case exceeded = 100

    public static func < (lhs: BudgetLevel, rhs: BudgetLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// `budget`이 0 이하면 예산을 쓰지 않는 것으로 보고 `.none`이다.
    public static func level(spent: Double, budget: Double) -> BudgetLevel {
        guard budget > 0 else { return .none }
        let ratio = spent / budget
        if ratio >= 1 { return .exceeded }
        if ratio >= 0.8 { return .warning }
        return .none
    }
}
