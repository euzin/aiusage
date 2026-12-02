import AIUsageCore
import Foundation
import Observation
import UserNotifications

enum SettingsKey {
    static let refreshMinutes = "refreshMinutes"
    static let menuBarMetric = "menuBarMetric"
    static let popoverMetric = "popoverMetric"
    static let chartMode = "chartMode"
    static let weekStart = "weekStart"
    static let currency = "currency"
    static let krwPerUSD = "krwPerUSD"
    static let dailyBudget = "dailyBudgetUSD"
    static let weeklyBudget = "weeklyBudgetUSD"
    static let checkForUpdates = "checkForUpdates"
    static func providerEnabled(_ id: String) -> String { "provider.\(id).enabled" }
    static func providerExpanded(_ id: String) -> String { "provider.\(id).expanded" }
    /// 사용자가 직접 지정한 데이터 폴더 경로. 없으면 환경 변수·기본 위치를 쓴다.
    static func providerPath(_ id: String) -> String { "provider.\(id).path" }
    /// 예산 알림을 이미 보낸 단계. 값은 "<기간 시작 epoch>:<BudgetLevel.rawValue>".
    static func budgetNotified(_ period: String) -> String { "budget.\(period).notified" }
}

enum MenuBarMetric: String, CaseIterable, Identifiable {
    case todayCost, todayTokens, weekCost, monthCost

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todayCost: String(localized: "Today's estimated cost")
        case .todayTokens: String(localized: "Today's tokens")
        case .weekCost: String(localized: "This week's estimated cost")
        case .monthCost: String(localized: "This month's estimated cost")
        }
    }
}

/// popover의 표와 그래프에 쓰는 값 종류.
enum DisplayMetric: String, CaseIterable, Identifiable {
    case cost, tokens

    var id: String { rawValue }
    var title: String { self == .cost ? String(localized: "Cost") : String(localized: "Tokens") }

    func value(_ usage: PeriodUsage) -> Double {
        self == .cost ? usage.cost : Double(usage.tokens.total)
    }

    func value(_ usage: ModelUsage) -> Double {
        self == .cost ? usage.cost : Double(usage.tokens.total)
    }

    func format(_ value: Double, _ display: CostDisplay) -> String {
        self == .cost ? display.string(value) : UsageFormat.tokens(Int(value))
    }
}

/// popover 상단 그래프 종류.
enum ChartMode: String, CaseIterable, Identifiable {
    case week, month

    var id: String { rawValue }
    var title: String { self == .week ? String(localized: "Week") : String(localized: "30 days") }
}

/// 한 주가 시작하는 요일.
enum WeekStart: String, CaseIterable, Identifiable {
    case system, monday, sunday

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "System setting")
        case .monday: String(localized: "Monday")
        case .sunday: String(localized: "Sunday")
        }
    }

    var calendar: Calendar {
        var calendar = Calendar.current
        switch self {
        case .system: break
        case .monday: calendar.firstWeekday = 2
        case .sunday: calendar.firstWeekday = 1
        }
        return calendar
    }
}

struct ProviderState {
    var snapshot: UsageSnapshot?
    var error: String?
}

/// UserDefaults에 저장된 설정을 읽는 함수 모음. View는 `@AppStorage`로, View 밖 코드는 이 함수로 읽는다.
enum AppSettings {
    static var defaults: UserDefaults { .standard }

    static var calendar: Calendar {
        (defaults.string(forKey: SettingsKey.weekStart).flatMap(WeekStart.init) ?? .system).calendar
    }

    static var costDisplay: CostDisplay {
        CostDisplay(
            currency: defaults.string(forKey: SettingsKey.currency).flatMap(CostDisplay.Currency.init) ?? .usd,
            krwPerUSD: defaults.double(forKey: SettingsKey.krwPerUSD)
        )
    }

    static func pathOverrides(ids: [String]) -> [String: URL] {
        var result: [String: URL] = [:]
        for id in ids {
            if let path = defaults.string(forKey: SettingsKey.providerPath(id)), !path.isEmpty {
                result[id] = URL(fileURLWithPath: path)
            }
        }
        return result
    }

    static let providerIDs = ["claude", "codex", "opencode", "pi"]

    /// 설정을 반영한 provider 목록과 단가 파일 오류(있으면).
    static func makeProviders(cacheDirectory: URL?) -> (providers: [any UsageProvider], pricingError: String?) {
        var pricingError: String?
        let pricing: PricingTable
        do {
            pricing = try PricingTable.standard(userFile: PricingFile.defaultURL)
        } catch {
            pricing = .standard
            pricingError = error.localizedDescription
        }
        let providers = UsageProviders.all(
            paths: .resolve(overrides: pathOverrides(ids: providerIDs)),
            calendar: calendar,
            pricing: pricing,
            cacheDirectory: cacheDirectory
        )
        return (providers, pricingError)
    }
}

/// 활성화된 provider를 조회하고 결과를 보관한다. View는 이 객체만 읽는다.
/// 로그 디렉터리에 변경이 생기면 바로 다시 조회하고, 감시가 놓친 변경은 주기 조회로 반영한다.
@MainActor
@Observable
final class UsageStore {
    private(set) var providers: [any UsageProvider] = []
    private(set) var states: [String: ProviderState] = [:]
    /// 이 Mac에서 사용 기록이 발견된 provider의 id. 조회할 때마다 다시 확인한다.
    private(set) var availableIDs: Set<String> = []
    private(set) var isRefreshing = false
    /// 사용자 단가 파일을 읽지 못한 이유. 이 값이 있으면 기본 단가표로 계산 중이다.
    private(set) var pricingError: String?
    /// 오늘 또는 이번 주 예산 중 더 높은 단계.
    private(set) var budgetLevel = BudgetLevel.none

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watcher: DirectoryWatcher?
    /// provider 목록을 다시 만들 때마다 올린다. 이전 목록으로 시작한 조회 결과를 버리는 데 쓴다.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshRequested = false
    @ObservationIgnored private var lastWatchRefresh = Date.distantPast
    @ObservationIgnored private var pendingWatchRefresh: Task<Void, Never>?

    /// 파일 변경으로 인한 재조회 사이의 최소 간격(초). 로그가 계속 쓰이는 동안 조회가 연속으로 돌지 않게 한다.
    private static let watchInterval: TimeInterval = 5

    init() {
        reloadProviders()
    }

    /// 경로·주 시작 요일·단가 파일 설정을 다시 읽어 provider를 새로 만들고 조회한다.
    func reloadProviders() {
        let made = AppSettings.makeProviders(cacheDirectory: UsageProviders.defaultCacheDirectory)
        providers = made.providers
        pricingError = made.pricingError
        availableIDs = Set(providers.filter(\.isAvailable).map(\.id))
        states = [:]
        generation += 1

        watcher = DirectoryWatcher(paths: providers.flatMap(\.watchedPaths)) { [weak self] in
            self?.filesChanged()
        }
        startTimer()
    }

    /// 갱신 주기 설정을 바꾼 뒤 호출하면 즉시 한 번 조회하고 새 주기로 다시 시작한다.
    func startTimer() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let stored = UserDefaults.standard.integer(forKey: SettingsKey.refreshMinutes)
                let minutes = stored > 0 ? stored : 5
                try? await Task.sleep(for: .seconds(minutes * 60))
            }
        }
    }

    private func filesChanged() {
        guard pendingWatchRefresh == nil else { return }
        let wait = max(0, Self.watchInterval - Date().timeIntervalSince(lastWatchRefresh))
        pendingWatchRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.pendingWatchRefresh = nil
            self.lastWatchRefresh = Date()
            await self.refresh()
        }
    }

    func isEnabled(_ provider: any UsageProvider) -> Bool {
        UserDefaults.standard.object(forKey: SettingsKey.providerEnabled(provider.id)) as? Bool ?? true
    }

    func isAvailable(_ provider: any UsageProvider) -> Bool {
        availableIDs.contains(provider.id)
    }

    /// 사용 기록이 발견됐고 설정에서 꺼지지 않은 provider.
    var enabledProviders: [any UsageProvider] {
        providers.filter { isAvailable($0) && isEnabled($0) }
    }

    /// 활성화된 provider의 합계. 조회된 값이 하나도 없으면 nil이다.
    var total: UsageSnapshot? {
        UsageSnapshot.merged(enabledProviders.compactMap { states[$0.id]?.snapshot })
    }

    func refresh() async {
        // 조회 중에 또 요청이 오면 끝난 뒤 한 번 더 조회한다(설정 변경 직후의 요청을 놓치지 않기 위해서다).
        guard !isRefreshing else {
            refreshRequested = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        repeat {
            refreshRequested = false
            await refreshOnce()
        } while refreshRequested
    }

    private func refreshOnce() async {
        let startedGeneration = generation
        availableIDs = Set(providers.filter(\.isAvailable).map(\.id))

        let now = Date()
        // provider마다 읽는 파일이 달라 동시에 조회하고, 끝나는 순서대로 화면에 반영한다.
        await withTaskGroup(of: (String, Result<UsageSnapshot, any Error>).self) { group in
            for provider in enabledProviders {
                group.addTask {
                    do {
                        return (provider.id, .success(try await provider.fetchUsage(now: now)))
                    } catch {
                        return (provider.id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                // 조회 중에 provider 목록이 바뀌었으면 이전 설정으로 계산한 값이므로 버린다.
                guard generation == startedGeneration else { continue }
                switch result {
                case .success(let snapshot):
                    states[id] = ProviderState(snapshot: snapshot, error: nil)
                case .failure(let error):
                    // 실패해도 직전 값은 남기고 오류 사유만 함께 표시한다.
                    states[id, default: ProviderState()].error = error.localizedDescription
                }
            }
        }
        if generation != startedGeneration { refreshRequested = true }
        checkBudgets()
    }

    /// 메뉴 막대에 표시할 값. 활성화된 provider의 합계다.
    func menuBarText(for metric: MenuBarMetric, display: CostDisplay) -> String {
        guard let total else { return "–" }
        switch metric {
        case .todayCost: return display.string(total.today.cost)
        case .todayTokens: return UsageFormat.tokens(total.today.tokens.total)
        case .weekCost: return display.string(total.week.cost)
        case .monthCost: return display.string(total.month.cost)
        }
    }

    // MARK: - 예산

    /// 오늘·이번 주 합계를 예산과 비교하고, 기간마다 80%·100%를 처음 넘을 때 한 번씩 알린다.
    func checkBudgets() {
        guard let total else {
            budgetLevel = .none
            return
        }
        let defaults = UserDefaults.standard
        let calendar = AppSettings.calendar
        let display = AppSettings.costDisplay
        let periods: [(name: String, spent: Double, budget: Double, start: Date, title: String)] = [
            ("day", total.today.cost, defaults.double(forKey: SettingsKey.dailyBudget),
             calendar.startOfDay(for: total.fetchedAt), String(localized: "Daily budget")),
            ("week", total.week.cost, defaults.double(forKey: SettingsKey.weeklyBudget),
             total.weekStart, String(localized: "Weekly budget")),
        ]

        var highest = BudgetLevel.none
        for period in periods {
            let level = BudgetLevel.level(spent: period.spent, budget: period.budget)
            highest = max(highest, level)
            guard level > .none else { continue }

            let key = SettingsKey.budgetNotified(period.name)
            let marker = "\(Int(period.start.timeIntervalSince1970)):"
            let stored = defaults.string(forKey: key) ?? ""
            let notified = stored.hasPrefix(marker) ? Int(stored.dropFirst(marker.count)) ?? 0 : 0
            guard level.rawValue > notified else { continue }
            defaults.set(marker + "\(level.rawValue)", forKey: key)

            let percent = Int(period.spent / period.budget * 100)
            notify(
                title: period.title,
                body: String(localized: "\(display.string(period.spent)) of \(display.string(period.budget)) used (\(percent)%)")
            )
        }
        budgetLevel = highest
    }

    private func notify(title: String, body: String) {
        // 번들 없이 실행하면(`swift run`) UNUserNotificationCenter를 쓸 수 없다.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
