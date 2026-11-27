import AIUsageCore
import Foundation
import Observation

enum SettingsKey {
    static let refreshMinutes = "refreshMinutes"
    static let menuBarMetric = "menuBarMetric"
    static func providerEnabled(_ id: String) -> String { "provider.\(id).enabled" }
}

enum MenuBarMetric: String, CaseIterable, Identifiable {
    case todayCost, todayTokens, weekCost, monthCost

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todayCost: "오늘 추정 비용"
        case .todayTokens: "오늘 토큰 수"
        case .weekCost: "이번 주 추정 비용"
        case .monthCost: "이번 달 추정 비용"
        }
    }
}

struct ProviderState {
    var snapshot: UsageSnapshot?
    var error: String?
}

/// 활성화된 provider를 주기적으로 조회하고 결과를 보관한다. View는 이 객체만 읽는다.
@MainActor
@Observable
final class UsageStore {
    let providers: [any UsageProvider]
    private(set) var states: [String: ProviderState] = [:]
    private(set) var isRefreshing = false

    @ObservationIgnored private var loop: Task<Void, Never>?

    init(providers: [any UsageProvider]) {
        self.providers = providers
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

    func isEnabled(_ provider: any UsageProvider) -> Bool {
        UserDefaults.standard.object(forKey: SettingsKey.providerEnabled(provider.id)) as? Bool ?? true
    }

    var enabledProviders: [any UsageProvider] {
        providers.filter(isEnabled)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let now = Date()
        for provider in enabledProviders {
            do {
                let snapshot = try await provider.fetchUsage(now: now)
                states[provider.id] = ProviderState(snapshot: snapshot, error: nil)
            } catch {
                // 실패해도 직전 값은 남기고 오류 사유만 함께 표시한다.
                states[provider.id, default: ProviderState()].error = error.localizedDescription
            }
        }
    }

    /// 메뉴 막대에 표시할 값. 활성화된 provider의 합계다.
    func menuBarText(for metric: MenuBarMetric) -> String {
        let snapshots = enabledProviders.compactMap { states[$0.id]?.snapshot }
        guard !snapshots.isEmpty else { return "–" }
        switch metric {
        case .todayCost: return UsageFormat.cost(snapshots.reduce(0) { $0 + $1.today.cost })
        case .todayTokens: return UsageFormat.tokens(snapshots.reduce(0) { $0 + $1.today.tokens.total })
        case .weekCost: return UsageFormat.cost(snapshots.reduce(0) { $0 + $1.week.cost })
        case .monthCost: return UsageFormat.cost(snapshots.reduce(0) { $0 + $1.month.cost })
        }
    }
}
