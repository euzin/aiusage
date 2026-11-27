import AIUsageCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let store: UsageStore
    @AppStorage(SettingsKey.refreshMinutes) private var refreshMinutes = 5
    @AppStorage(SettingsKey.menuBarMetric) private var metric = MenuBarMetric.todayCost
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    var body: some View {
        Form {
            Section("Provider") {
                ForEach(store.providers, id: \.id) { provider in
                    ProviderToggle(provider: provider, store: store)
                }
            }

            Section("표시") {
                Picker("메뉴 막대 값", selection: $metric) {
                    ForEach(MenuBarMetric.allCases) { Text($0.title).tag($0) }
                }
                Picker("갱신 주기", selection: $refreshMinutes) {
                    Text("1분").tag(1)
                    Text("5분").tag(5)
                    Text("15분").tag(15)
                }
                .onChange(of: refreshMinutes) { store.startTimer() }
            }

            Section {
                Toggle("로그인 시 자동 실행", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.red)
                }
            } footer: {
                Text("추정 비용은 Anthropic API 정가로 환산한 값입니다. 구독 플랜의 실제 청구액과 다릅니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            // .app 번들이 아닌 `swift run` 실행에서는 등록이 실패한다.
            launchError = "자동 실행 설정 실패: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct ProviderToggle: View {
    let provider: any UsageProvider
    let store: UsageStore
    @AppStorage private var enabled: Bool

    init(provider: any UsageProvider, store: UsageStore) {
        self.provider = provider
        self.store = store
        _enabled = AppStorage(wrappedValue: true, SettingsKey.providerEnabled(provider.id))
    }

    var body: some View {
        Toggle(provider.displayName, isOn: $enabled)
            .onChange(of: enabled) {
                Task { await store.refresh() }
            }
    }
}
