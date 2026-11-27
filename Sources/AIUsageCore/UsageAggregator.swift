import Foundation

public enum UsageAggregator {
    /// 집계에 필요한 가장 이른 시각. 이번 달 1일과 이번 주 시작일 중 빠른 쪽이다.
    /// (월초에는 이번 주가 지난달에 걸칠 수 있다.)
    public static func windowStart(now: Date, calendar: Calendar) -> Date {
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return min(month, week)
    }

    /// 오늘/이번 주/이번 달은 `calendar`의 타임존과 주 시작 요일 기준 달력 단위다.
    public static func snapshot(
        entries: some Sequence<UsageEntry>,
        now: Date,
        calendar: Calendar,
        pricing: PricingTable
    ) -> UsageSnapshot {
        let dayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? dayStart
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? dayStart

        var snapshot = UsageSnapshot(fetchedAt: now)
        for entry in entries {
            let t = entry.timestamp
            guard t >= min(weekStart, monthStart), t <= now else { continue }

            let price = pricing.pricing(for: entry.model)
            if price == nil { snapshot.unpricedModels.insert(entry.model) }
            let cost = price?.cost(of: entry.tokens) ?? 0

            if t >= dayStart { add(entry, cost, to: &snapshot.today) }
            if t >= weekStart { add(entry, cost, to: &snapshot.week) }
            if t >= monthStart { add(entry, cost, to: &snapshot.month) }
        }
        return snapshot
    }

    private static func add(_ entry: UsageEntry, _ cost: Double, to period: inout PeriodUsage) {
        period.tokens += entry.tokens
        period.cost += cost
        period.byModel[entry.model, default: ModelUsage()].tokens += entry.tokens
        period.byModel[entry.model, default: ModelUsage()].cost += cost
    }
}
