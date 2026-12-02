import Foundation

public enum UsageAggregator {
    /// 집계에 필요한 가장 이른 시각. 이번 달 1일, 전주 시작일, 29일 전 0시 중 가장 빠른 쪽이다.
    public static func windowStart(now: Date, calendar: Calendar) -> Date {
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return min(month, lastWeekStart(now: now, calendar: calendar), recentStart(now: now, calendar: calendar))
    }

    static func lastWeekStart(now: Date, calendar: Calendar) -> Date {
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return calendar.date(byAdding: .weekOfYear, value: -1, to: week) ?? week
    }

    /// `recentDays`의 첫 날 0시.
    static func recentStart(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(UsageSnapshot.recentDayCount - 1), to: today) ?? today
    }

    /// 오늘/이번 주/전주/이번 달은 `calendar`의 타임존과 주 시작 요일 기준 달력 단위다.
    public static func snapshot(
        entries: some Sequence<UsageEntry>,
        now: Date,
        calendar: Calendar,
        pricing: PricingTable
    ) -> UsageSnapshot {
        let dayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? dayStart
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? dayStart
        let lastWeekStart = lastWeekStart(now: now, calendar: calendar)
        let recentStart = recentStart(now: now, calendar: calendar)
        // 전주의 같은 요일·같은 시각.
        let lastWeekNow = calendar.date(byAdding: .weekOfYear, value: -1, to: now) ?? weekStart
        let earliest = min(lastWeekStart, monthStart, recentStart)

        var snapshot = UsageSnapshot(fetchedAt: now, weekStart: weekStart)
        for entry in entries {
            let t = entry.timestamp
            guard t >= earliest, t <= now else { continue }

            var usage = ModelUsage()
            usage.tokens = entry.tokens
            if let reported = entry.reportedCost, reported > 0 {
                usage.cost = reported
            } else if let price = pricing.pricing(for: entry.model) {
                usage.cost = price.cost(of: entry.tokens)
            } else {
                snapshot.unpricedModels.insert(entry.model)
            }

            if t >= dayStart { add(usage, model: entry.model, to: &snapshot.today) }
            if t >= monthStart { add(usage, model: entry.model, to: &snapshot.month) }
            if t >= recentStart {
                snapshot.recentDays[dayIndex(of: t, from: recentStart, calendar: calendar, count: UsageSnapshot.recentDayCount)] += usage
            }
            if t >= weekStart {
                add(usage, model: entry.model, to: &snapshot.week)
                snapshot.weekDaily[dayIndex(of: t, from: weekStart, calendar: calendar, count: 7)] += usage
                if let project = entry.project {
                    snapshot.weekByProject[project, default: ModelUsage()] += usage
                }
            } else if t >= lastWeekStart {
                add(usage, model: entry.model, to: &snapshot.lastWeek)
                snapshot.lastWeekDaily[dayIndex(of: t, from: lastWeekStart, calendar: calendar, count: 7)] += usage
                if t <= lastWeekNow { add(usage, model: entry.model, to: &snapshot.lastWeekToDate) }
            }
        }
        return snapshot
    }

    private static func dayIndex(of t: Date, from start: Date, calendar: Calendar, count: Int) -> Int {
        let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: t)).day ?? 0
        return min(max(days, 0), count - 1)
    }

    private static func add(_ usage: ModelUsage, model: String, to period: inout PeriodUsage) {
        period.tokens += usage.tokens
        period.cost += usage.cost
        period.byModel[model, default: ModelUsage()] += usage
    }
}
