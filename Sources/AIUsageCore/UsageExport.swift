import Foundation

/// 집계 결과를 다른 프로그램이 읽을 수 있는 형식으로 내보낸다. 금액은 항상 USD다.
public enum UsageExport {
    public struct ProviderResult: Sendable {
        public var id: String
        public var name: String
        public var snapshot: UsageSnapshot

        public init(id: String, name: String, snapshot: UsageSnapshot) {
            self.id = id
            self.name = name
            self.snapshot = snapshot
        }
    }

    // MARK: JSON

    private struct Document: Encodable {
        var generatedAt: Date
        var providers: [Provider]
    }

    private struct Provider: Encodable {
        var id: String
        var name: String
        var today: Period
        var week: Period
        var lastWeek: Period
        var lastWeekToDate: Period
        var month: Period
        var weekDaily: [Day]
        var lastWeekDaily: [Day]
        var recentDays: [Day]
        var weekByProject: [String: Amount]
        var limits: [UsageLimit]
        var unpricedModels: [String]
        var filesScanned: Int
        var malformedLines: Int
    }

    private struct Amount: Encodable {
        var tokens: Int
        var costUSD: Double
    }

    private struct Period: Encodable {
        var tokens: TokenUsage
        var totalTokens: Int
        var costUSD: Double
        var byModel: [String: Amount]

        init(_ p: PeriodUsage) {
            tokens = p.tokens
            totalTokens = p.tokens.total
            costUSD = p.cost
            byModel = p.byModel.mapValues { Amount(tokens: $0.tokens.total, costUSD: $0.cost) }
        }
    }

    private struct Day: Encodable {
        /// `yyyy-MM-dd` (집계에 쓴 달력의 타임존 기준).
        var date: String
        var tokens: Int
        var costUSD: Double
    }

    public static func json(_ results: [ProviderResult], calendar: Calendar) throws -> Data {
        let providers = results.map { r -> Provider in
            let s = r.snapshot
            let lastWeekStart = calendar.date(byAdding: .weekOfYear, value: -1, to: s.weekStart) ?? s.weekStart
            return Provider(
                id: r.id,
                name: r.name,
                today: Period(s.today),
                week: Period(s.week),
                lastWeek: Period(s.lastWeek),
                lastWeekToDate: Period(s.lastWeekToDate),
                month: Period(s.month),
                weekDaily: days(s.weekDaily, from: s.weekStart, calendar: calendar),
                lastWeekDaily: days(s.lastWeekDaily, from: lastWeekStart, calendar: calendar),
                recentDays: days(s.recentDays, from: recentStart(s, calendar: calendar), calendar: calendar),
                weekByProject: s.weekByProject.mapValues { Amount(tokens: $0.tokens.total, costUSD: $0.cost) },
                limits: s.limits,
                unpricedModels: s.unpricedModels.sorted(),
                filesScanned: s.diagnostics.filesScanned,
                malformedLines: s.diagnostics.malformedLines
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let generatedAt = results.first?.snapshot.fetchedAt ?? Date()
        return try encoder.encode(Document(generatedAt: generatedAt, providers: providers))
    }

    // MARK: CSV

    /// 최근 30일의 일별 합계. 열은 `date,provider,tokens,cost_usd`다.
    /// `from`·`to`(둘 다 포함, `yyyy-MM-dd`)를 주면 그 범위의 날짜만 남긴다. 30일보다 오래된 날짜는 데이터가 없다.
    public static func csv(_ results: [ProviderResult], calendar: Calendar, from: String? = nil, to: String? = nil) -> String {
        var lines = ["date,provider,tokens,cost_usd"]
        for r in results {
            for day in days(r.snapshot.recentDays, from: recentStart(r.snapshot, calendar: calendar), calendar: calendar) {
                if let from, day.date < from { continue }
                if let to, day.date > to { continue }
                lines.append("\(day.date),\(r.id),\(day.tokens),\(String(format: "%.4f", day.costUSD))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: 날짜

    private static func recentStart(_ s: UsageSnapshot, calendar: Calendar) -> Date {
        UsageAggregator.recentStart(now: s.fetchedAt, calendar: calendar)
    }

    private static func days(_ values: [ModelUsage], from start: Date, calendar: Calendar) -> [Day] {
        values.enumerated().map { index, usage in
            let date = calendar.date(byAdding: .day, value: index, to: start) ?? start
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return Day(
                date: String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
                tokens: usage.tokens.total,
                costUSD: usage.cost
            )
        }
    }
}
