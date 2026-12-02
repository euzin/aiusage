import AIUsageCore
import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let store: UsageStore
    let updates: UpdateChecker
    @AppStorage(SettingsKey.refreshMinutes) private var refreshMinutes = 5
    @AppStorage(SettingsKey.menuBarMetric) private var metric = MenuBarMetric.todayCost
    @AppStorage(SettingsKey.weekStart) private var weekStart = WeekStart.system
    @AppStorage(SettingsKey.currency) private var currency = CostDisplay.Currency.usd
    @AppStorage(SettingsKey.krwPerUSD) private var krwPerUSD = 0.0
    @AppStorage(SettingsKey.dailyBudget) private var dailyBudget = 0.0
    @AppStorage(SettingsKey.weeklyBudget) private var weeklyBudget = 0.0
    @AppStorage(SettingsKey.checkForUpdates) private var checkForUpdates = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    var body: some View {
        Form {
            Section {
                ForEach(store.providers, id: \.id) { provider in
                    ProviderRow(provider: provider, store: store)
                }
            } header: {
                Text("Providers")
            } footer: {
                Text("Only providers with usage records on this Mac can be turned on. If a tool stores its data somewhere else, choose its data folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Display") {
                Picker("Menu bar value", selection: $metric) {
                    ForEach(MenuBarMetric.allCases) { Text($0.title).tag($0) }
                }
                Picker("Refresh interval", selection: $refreshMinutes) {
                    Text("1 minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                }
                .onChange(of: refreshMinutes) { store.startTimer() }
                Picker("Week starts on", selection: $weekStart) {
                    ForEach(WeekStart.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: weekStart) { store.reloadProviders() }
                Picker("Currency", selection: $currency) {
                    Text("USD ($)").tag(CostDisplay.Currency.usd)
                    Text("KRW (₩)").tag(CostDisplay.Currency.krw)
                }
                if currency == .krw {
                    TextField("KRW per 1 USD", value: $krwPerUSD, format: .number)
                }
            }

            Section {
                TextField("Daily budget (USD)", value: $dailyBudget, format: .number)
                TextField("Weekly budget (USD)", value: $weeklyBudget, format: .number)
            } header: {
                Text("Budget")
            } footer: {
                Text("A notification is sent once at 80% and once at 100% of each budget. Enter 0 to turn a budget off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onChange(of: dailyBudget) { store.checkBudgets() }
            .onChange(of: weeklyBudget) { store.checkBudgets() }

            Section {
                LabeledContent("Custom pricing file") {
                    HStack {
                        Button("Open…") { openPricingFile() }
                        Button("Reload") { store.reloadProviders() }
                    }
                }
                if let error = store.pricingError {
                    Text("The pricing file could not be read, so built-in prices are used: \(error)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Pricing")
            } footer: {
                Text("Estimated cost converts token counts at each model's list API price. It differs from what a subscription plan actually charges. Add or override models in the pricing file, then press Reload.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.red)
                }
                if updates.isSupported {
                    Toggle("Check for new versions daily", isOn: $checkForUpdates)
                        .onChange(of: checkForUpdates) { updates.restart() }
                    if updates.hasUpdate, let version = updates.latestVersion, let url = updates.releasesURL {
                        Link("Version \(version) is available", destination: url)
                    }
                }
            } footer: {
                Text("AIUsage only reads local log files. It makes no network requests unless the version check above is turned on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 400, maxHeight: 760)
    }

    /// 사용자 단가 파일이 없으면 빈 틀을 만들고 Finder에서 보여 준다.
    private func openPricingFile() {
        let url = PricingFile.defaultURL
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(PricingFile.template.utf8).write(to: url)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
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
            launchError = String(localized: "Could not change launch at login: \(error.localizedDescription)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct ProviderRow: View {
    let provider: any UsageProvider
    let store: UsageStore
    @AppStorage private var enabled: Bool
    @AppStorage private var customPath: String

    init(provider: any UsageProvider, store: UsageStore) {
        self.provider = provider
        self.store = store
        _enabled = AppStorage(wrappedValue: true, SettingsKey.providerEnabled(provider.id))
        _customPath = AppStorage(wrappedValue: "", SettingsKey.providerPath(provider.id))
    }

    var body: some View {
        let available = store.isAvailable(provider)
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $enabled) {
                LabeledContent(provider.displayName) {
                    Text(available ? "Found" : "No usage records")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!available)
            .onChange(of: enabled) {
                Task { await store.refresh() }
            }

            HStack(spacing: 6) {
                Text(customPath.isEmpty ? String(localized: "Default location") : customPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(customPath)
                Spacer()
                Button("Choose…") { chooseFolder() }
                if !customPath.isEmpty {
                    Button("Reset") {
                        customPath = ""
                        store.reloadProviders()
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .controlSize(.small)

            if let diagnostics = store.states[provider.id]?.snapshot?.diagnostics {
                // 값이 0으로 나올 때 로그를 못 찾은 것인지 해석을 못 한 것인지 구분하는 정보다.
                Text("\(diagnostics.filesScanned) files read · \(diagnostics.malformedLines) unreadable lines")
                    .font(.caption)
                    .foregroundStyle(diagnostics.malformedLines > 0 ? .orange : .secondary)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.message = String(localized: "Choose the data folder of \(provider.displayName)")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        customPath = url.path
        store.reloadProviders()
    }
}
