import AIUsageCore
import AppKit
import SwiftUI

struct PopoverView: View {
    let store: UsageStore
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsKey.popoverMetric) private var metric = DisplayMetric.cost
    @AppStorage(SettingsKey.chartMode) private var chartMode = ChartMode.week
    @AppStorage(SettingsKey.currency) private var currency = CostDisplay.Currency.usd
    @AppStorage(SettingsKey.krwPerUSD) private var krwPerUSD = 0.0
    @State private var contentHeight: CGFloat = 240

    /// popover 전체 높이 상한. nil이면 메뉴 막대·Dock을 뺀 화면 높이를 쓴다.
    var maxHeight: CGFloat?

    /// 본문이 차지할 수 있는 최대 높이. 전체 높이 상한에서 하단 버튼 줄과 여백을 뺀다.
    private var maxContentHeight: CGFloat {
        let limit = maxHeight ?? NSScreen.main?.visibleFrame.height ?? 800
        return max(160, limit - 90)
    }

    var body: some View {
        VStack(spacing: 0) {
            // MenuBarExtra 창은 내용이 화면보다 길어지면 아래쪽이 화면 밖으로 나가 잘린다.
            // 본문 높이를 측정해 화면 높이 이내로 창 크기를 정하고, 넘치는 부분은 스크롤한다.
            ScrollView {
                content
                    .padding(14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, maxContentHeight))

            Divider()
            footer
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(width: 420)
    }

    private var content: some View {
        let display = CostDisplay(currency: currency, krwPerUSD: krwPerUSD)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AI Usage").font(.headline)
                Spacer()
                Picker("Chart range", selection: $chartMode) {
                    ForEach(ChartMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
                Picker("Displayed value", selection: $metric) {
                    ForEach(DisplayMetric.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }

            if store.enabledProviders.isEmpty {
                Text(store.availableIDs.isEmpty
                    ? "No usage records were found on this Mac. If a tool stores its data elsewhere, choose its folder in Settings."
                    : "Turn on a provider in Settings.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let total = store.total {
                switch chartMode {
                case .week: WeekComparison(snapshot: total, metric: metric, display: display)
                case .month: RecentTrend(snapshot: total, metric: metric, display: display)
                }
                Divider()
                ProviderTable(store: store, total: total, metric: metric, display: display)

                ForEach(store.enabledProviders, id: \.id) { provider in
                    if let limits = store.states[provider.id]?.snapshot?.limits, !limits.isEmpty {
                        LimitRows(name: provider.displayName, limits: limits)
                    }
                }

                ForEach(store.enabledProviders, id: \.id) { provider in
                    // 집계 구간에 사용 기록이 없는 provider는 상세를 접을 내용이 없어 표에만 둔다.
                    if let snapshot = store.states[provider.id]?.snapshot,
                       snapshot.month.tokens.total + snapshot.week.tokens.total + snapshot.lastWeek.tokens.total > 0 {
                        ProviderDetail(id: provider.id, name: provider.displayName, snapshot: snapshot, display: display)
                    }
                }

                if !total.unpricedModels.isEmpty {
                    Text("No price registered (counted as $0): \(total.unpricedModels.sorted().joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if store.isRefreshing {
                ProgressView().controlSize(.small)
            }

            ForEach(store.enabledProviders, id: \.id) { provider in
                if let error = store.states[provider.id]?.error {
                    Text("\(provider.displayName): \(error)")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            Button {
                Task { await store.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(store.isRefreshing)

            if let fetchedAt = store.total?.fetchedAt {
                Text(fetchedAt, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Settings…") {
                // Dock 아이콘이 없는 앱은 활성화하지 않으면 설정 창이 다른 창 뒤에 열린다.
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .controlSize(.small)
    }
}

// MARK: - 이번 주 / 전주 비교

private struct WeekComparison: View {
    let snapshot: UsageSnapshot
    let metric: DisplayMetric
    let display: CostDisplay

    var body: some View {
        let thisWeek = metric.value(snapshot.week)
        let lastToDate = metric.value(snapshot.lastWeekToDate)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 0) {
                StatView(title: "This week", value: metric.format(thisWeek, display), note: Self.change(from: lastToDate, to: thisWeek), prominent: true)
                StatView(title: "Last week to date", value: metric.format(lastToDate, display))
                StatView(title: "Last week total", value: metric.format(metric.value(snapshot.lastWeek), display))
            }
            WeekBars(snapshot: snapshot, metric: metric, display: display)
        }
    }

    /// "▲ 12% vs. last week to date". 전주 값이 0이면 비율을 계산할 수 없어 nil이다.
    static func change(from previous: Double, to current: Double) -> String? {
        guard previous > 0 else { return nil }
        let percent = (current - previous) / previous * 100
        let arrow = percent >= 0 ? "▲" : "▼"
        return String(localized: "\(arrow) \(Int(abs(percent).rounded()))% vs. last week to date")
    }
}

private struct StatView: View {
    let title: LocalizedStringKey
    let value: String
    var note: String?
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(prominent ? .title2.weight(.semibold) : .title3)
                .monospacedDigit()
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 요일별 막대 2개(전주·이번 주). 두 계열은 같은 축을 쓴다.
private struct WeekBars: View {
    let snapshot: UsageSnapshot
    let metric: DisplayMetric
    let display: CostDisplay

    private static let plotHeight: CGFloat = 64
    private static let barWidth: CGFloat = 12
    private static let previousColor = Color.secondary.opacity(0.45)

    var body: some View {
        let current = snapshot.weekDaily.map { metric.value($0) }
        let previous = snapshot.lastWeekDaily.map { metric.value($0) }
        let peak = max(current.max() ?? 0, previous.max() ?? 0)
        let calendar = AppSettings.calendar
        let days = (0..<7).map { calendar.date(byAdding: .day, value: $0, to: snapshot.weekStart) ?? snapshot.weekStart }
        let today = calendar.startOfDay(for: snapshot.fetchedAt)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                legend(Self.previousColor, "Last week")
                legend(Color.accentColor, "This week")
                Spacer()
                Text("Daily max \(metric.format(peak, display))")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    let label = days[i].formatted(.dateTime.weekday(.abbreviated))
                    let isFuture = days[i] > today
                    VStack(spacing: 3) {
                        HStack(alignment: .bottom, spacing: 2) {
                            bar(previous[i], peak: peak, color: Self.previousColor)
                            bar(isFuture ? 0 : current[i], peak: peak, color: .accentColor)
                        }
                        .frame(height: Self.plotHeight, alignment: .bottom)
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(.separator).frame(height: 1)
                        }
                        Text(label)
                            .font(.caption2)
                            .fontWeight(days[i] == today ? .semibold : .regular)
                            .foregroundStyle(days[i] == today ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .help(isFuture
                        ? Text("\(label): last week \(metric.format(previous[i], display))")
                        : Text("\(label): last week \(metric.format(previous[i], display)), this week \(metric.format(current[i], display))"))
                }
            }
        }
    }

    private func bar(_ value: Double, peak: Double, color: Color) -> some View {
        ChartBar(value: value, peak: peak, plotHeight: Self.plotHeight, color: color)
            .frame(width: Self.barWidth)
    }

    private func legend(_ color: Color, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }
}

/// 아래쪽이 기준선에 붙고 위쪽만 둥근 막대 1개.
private struct ChartBar: View {
    let value: Double
    let peak: Double
    let plotHeight: CGFloat
    let color: Color

    var body: some View {
        // 값이 있는데 0px로 그려지지 않게 최소 2px를 준다.
        let height = peak > 0 && value > 0 ? max(2, value / peak * plotHeight) : 0
        UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
            .fill(color)
            .frame(height: height)
    }
}

// MARK: - 최근 30일

/// 최근 30일 일별 막대. 마지막 막대가 오늘이다.
private struct RecentTrend: View {
    let snapshot: UsageSnapshot
    let metric: DisplayMetric
    let display: CostDisplay

    private static let plotHeight: CGFloat = 64

    var body: some View {
        let values = snapshot.recentDays.map { metric.value($0) }
        let total = values.reduce(0, +)
        let peak = values.max() ?? 0
        let calendar = AppSettings.calendar
        let today = calendar.startOfDay(for: snapshot.fetchedAt)
        let days = values.indices.map {
            calendar.date(byAdding: .day, value: $0 - (values.count - 1), to: today) ?? today
        }
        let dayFormat = Date.FormatStyle.dateTime.month(.abbreviated).day()

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 0) {
                StatView(title: "Last 30 days", value: metric.format(total, display), prominent: true)
                StatView(title: "Daily average", value: metric.format(total / Double(values.count), display))
                StatView(title: "Daily max", value: metric.format(peak, display))
            }

            VStack(spacing: 3) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(values.indices, id: \.self) { i in
                        ChartBar(value: values[i], peak: peak, plotHeight: Self.plotHeight, color: .accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.plotHeight, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help("\(days[i].formatted(dayFormat)): \(metric.format(values[i], display))")
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.separator).frame(height: 1)
                }
                HStack {
                    Text(days.first?.formatted(dayFormat) ?? "")
                    Spacer()
                    Text(days[days.count / 2].formatted(dayFormat))
                    Spacer()
                    Text("Today")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - provider별 표

private struct ProviderTable: View {
    let store: UsageStore
    let total: UsageSnapshot
    let metric: DisplayMetric
    let display: CostDisplay

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow {
                Text("Provider").gridColumnAlignment(.leading)
                Text("Today")
                Text("This week")
                Text("Last week")
                Text("This month")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(store.enabledProviders, id: \.id) { provider in
                row(provider.displayName, store.states[provider.id]?.snapshot)
            }

            if store.enabledProviders.count > 1 {
                Divider()
                row(String(localized: "Total"), total).fontWeight(.semibold)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ name: String, _ snapshot: UsageSnapshot?) -> some View {
        GridRow {
            Text(name).lineLimit(1)
            if let snapshot {
                Text(metric.format(metric.value(snapshot.today), display))
                Text(metric.format(metric.value(snapshot.week), display))
                Text(metric.format(metric.value(snapshot.lastWeek), display))
                Text(metric.format(metric.value(snapshot.month), display))
            } else {
                // 아직 조회 전이거나 조회에 실패한 provider.
                ForEach(0..<4, id: \.self) { _ in Text("–").foregroundStyle(.secondary) }
            }
        }
        .monospacedDigit()
    }
}

// MARK: - 구독 플랜 한도

/// 로그에 기록된 구독 플랜 한도 사용률. 창(5시간·주간 등)마다 한 줄이다.
private struct LimitRows: View {
    let name: String
    let limits: [UsageLimit]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(name) plan limits").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                ForEach(limits, id: \.windowMinutes) { limit in
                    GridRow {
                        Text(Self.windowName(limit.windowMinutes))
                        ProgressView(value: min(max(limit.usedPercent, 0), 100), total: 100)
                        Text("\(Int(limit.usedPercent.rounded()))%")
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                        if let resetsAt = limit.resetsAt {
                            Text("resets \(resetsAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("")
                        }
                    }
                }
            }
            .font(.caption)
        }
    }

    /// 300 → "5-hour window", 10080 → "Weekly window".
    static func windowName(_ minutes: Int) -> String {
        if minutes == 7 * 24 * 60 { return String(localized: "Weekly window") }
        if minutes % (24 * 60) == 0 { return String(localized: "\(minutes / (24 * 60))-day window") }
        if minutes % 60 == 0 { return String(localized: "\(minutes / 60)-hour window") }
        return String(localized: "\(minutes)-minute window")
    }
}

// MARK: - provider 상세

private struct ProviderDetail: View {
    let name: String
    let snapshot: UsageSnapshot
    let display: CostDisplay
    /// 펼침 상태를 저장해 두어 popover를 다시 열어도 유지한다.
    @AppStorage private var expanded: Bool

    init(id: String, name: String, snapshot: UsageSnapshot, display: CostDisplay) {
        self.name = name
        self.snapshot = snapshot
        self.display = display
        _expanded = AppStorage(wrappedValue: false, SettingsKey.providerExpanded(id))
    }

    var body: some View {
        DisclosureGroup("\(name) details", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tokens").foregroundStyle(.secondary)
                TokenBreakdown(snapshot: snapshot)
                Text("This month by model").foregroundStyle(.secondary)
                UsageList(rows: snapshot.month.byModel.map { ($0.key, $0.key, $0.value) }, display: display,
                          emptyText: "No usage this month")
                if !snapshot.weekByProject.isEmpty {
                    Text("This week by project").foregroundStyle(.secondary)
                    // 경로의 마지막 폴더 이름만 보여 주고 전체 경로는 마우스를 올리면 보인다.
                    UsageList(rows: snapshot.weekByProject.map { (($0.key as NSString).lastPathComponent, $0.key, $0.value) },
                              display: display, limit: 5, emptyText: "")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
        .font(.caption)
    }
}

private struct TokenBreakdown: View {
    let snapshot: UsageSnapshot

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 2) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("Today")
                Text("This week")
                Text("Last week")
            }
            .foregroundStyle(.secondary)
            row("Input", \.input)
            row("Output", \.output)
            row("Cache write", \.cacheWrite)
            row("Cache read", \.cacheRead)
        }
    }

    private func row(_ label: String, _ value: KeyPath<TokenUsage, Int>) -> some View {
        GridRow {
            Text(label)
            Text(UsageFormat.tokens(snapshot.today.tokens[keyPath: value]))
            Text(UsageFormat.tokens(snapshot.week.tokens[keyPath: value]))
            Text(UsageFormat.tokens(snapshot.lastWeek.tokens[keyPath: value]))
        }
        .monospacedDigit()
    }
}

/// 이름·토큰·비용 3열 목록. 비용이 큰 순서로 정렬한다.
private struct UsageList: View {
    /// (표시 이름, 마우스를 올렸을 때 보일 전체 이름, 값)
    let rows: [(label: String, full: String, usage: ModelUsage)]
    let display: CostDisplay
    /// 0보다 크면 상위 `limit`개만 표시한다.
    var limit = 0
    let emptyText: LocalizedStringKey

    var body: some View {
        let sorted = rows.sorted {
            ($0.usage.cost, $0.usage.tokens.total, $1.full) > ($1.usage.cost, $1.usage.tokens.total, $0.full)
        }
        let shown = limit > 0 ? Array(sorted.prefix(limit)) : sorted
        if shown.isEmpty {
            Text(emptyText).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(shown, id: \.full) { row in
                    GridRow {
                        // 긴 이름은 가운데를 줄여 한 줄로 표시한다.
                        Text(row.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(row.full)
                            .gridColumnAlignment(.leading)
                        Text(UsageFormat.tokens(row.usage.tokens.total))
                        Text(display.string(row.usage.cost))
                    }
                    .monospacedDigit()
                }
            }
        }
    }
}
