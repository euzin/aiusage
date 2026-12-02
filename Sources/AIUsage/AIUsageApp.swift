import AIUsageCore
import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--print") || arguments.contains("--export") {
            CommandLineOutput.runAndExit(arguments: arguments)
        }
        AIUsageApp.main()
    }
}

struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = UsageStore()
    @State private var updates = UpdateChecker()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store, updates: updates)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // .app 번들 없이 `swift run`으로 실행해도 Dock 아이콘이 생기지 않게 한다.
        // 번들에서는 Info.plist의 LSUIElement가 같은 일을 한다.
        NSApp.setActivationPolicy(.accessory)

        // AIUSAGE_RENDER=<png 경로> 로 실행하면 popover 화면을 화면 밖 창에 그려 PNG로 저장하고 종료한다.
        // AIUSAGE_RENDER_MAX_HEIGHT=<pt> 를 함께 주면 작은 화면에서의 스크롤 동작을 확인할 수 있다.
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["AIUSAGE_RENDER"] {
            let maxHeight = environment["AIUSAGE_RENDER_MAX_HEIGHT"].flatMap(Double.init).map { CGFloat($0) }
            Task { @MainActor in
                await Self.renderPopover(to: URL(fileURLWithPath: path), maxHeight: maxHeight)
                exit(0)
            }
        }
    }

    @MainActor
    private static func renderPopover(to url: URL, maxHeight: CGFloat?) async {
        let store = UsageStore()
        while store.total == nil || store.isRefreshing {
            try? await Task.sleep(for: .milliseconds(200))
        }

        // MenuBarExtra 창과 달리 이 창에는 배경이 없어 직접 칠한다.
        let hosting = NSHostingView(rootView: PopoverView(store: store, maxHeight: maxHeight)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 420, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderBack(nil)
        // 본문 높이 측정(onGeometryChange)이 반영될 때까지 기다린다.
        try? await Task.sleep(for: .seconds(1))
        window.setContentSize(hosting.fittingSize)
        try? await Task.sleep(for: .milliseconds(300))

        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        let screen = NSScreen.main?.visibleFrame.height ?? 0
        print("popover size=\(hosting.fittingSize) visibleScreenHeight=\(screen)")
    }
}

struct MenuBarLabel: View {
    let store: UsageStore
    @AppStorage(SettingsKey.menuBarMetric) private var metric = MenuBarMetric.todayCost
    @AppStorage(SettingsKey.currency) private var currency = CostDisplay.Currency.usd
    @AppStorage(SettingsKey.krwPerUSD) private var krwPerUSD = 0.0

    var body: some View {
        HStack(spacing: 4) {
            // 메뉴 막대는 글자색을 바꿀 수 없어 예산을 넘으면 아이콘을 바꾼다.
            Image(systemName: store.budgetLevel == .exceeded ? "exclamationmark.triangle.fill" : "chart.bar.fill")
            Text(store.menuBarText(for: metric, display: CostDisplay(currency: currency, krwPerUSD: krwPerUSD)))
        }
    }
}

// MARK: - 명령줄 출력

/// UI 없이 집계 결과를 표준 출력으로 내보낸다.
///
/// - `--print`: 사람이 읽는 텍스트
/// - `--print --json`: JSON
/// - `--export csv [--from yyyy-MM-dd] [--to yyyy-MM-dd]`: 최근 30일 일별 CSV
enum CommandLineOutput {
    static func runAndExit(arguments: [String]) -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await run(arguments: arguments)
            done.signal()
        }
        done.wait()
        exit(0)
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func run(arguments: [String]) async {
        // 실행 중인 앱과 캐시 파일을 동시에 쓰지 않도록 여기서는 디스크 캐시를 쓰지 않는다.
        let made = AppSettings.makeProviders(cacheDirectory: nil)
        let calendar = AppSettings.calendar
        if let error = made.pricingError {
            FileHandle.standardError.write(Data("pricing file ignored: \(error)\n".utf8))
        }

        let now = Date()
        var results: [UsageExport.ProviderResult] = []
        var errors: [(String, String)] = []
        for provider in made.providers where provider.isAvailable {
            do {
                let snapshot = try await provider.fetchUsage(now: now)
                results.append(.init(id: provider.id, name: provider.displayName, snapshot: snapshot))
            } catch {
                errors.append((provider.displayName, error.localizedDescription))
            }
        }
        for (name, message) in errors {
            FileHandle.standardError.write(Data("[\(name)] error: \(message)\n".utf8))
        }

        if arguments.contains("--export") {
            guard value(after: "--export", in: arguments) == "csv" else {
                FileHandle.standardError.write(Data("usage: --export csv [--from yyyy-MM-dd] [--to yyyy-MM-dd]\n".utf8))
                return
            }
            let csv = UsageExport.csv(
                results, calendar: calendar,
                from: value(after: "--from", in: arguments), to: value(after: "--to", in: arguments)
            )
            print(csv, terminator: "")
        } else if arguments.contains("--json") {
            if let data = try? UsageExport.json(results, calendar: calendar) {
                print(String(decoding: data, as: UTF8.self))
            }
        } else {
            printText(results, missing: made.providers.filter { !$0.isAvailable }.map(\.displayName))
        }
    }

    private static func printText(_ results: [UsageExport.ProviderResult], missing: [String]) {
        for name in missing { print("[\(name)] not found") }
        for result in results {
            let s = result.snapshot
            print("[\(result.name)]")
            let periods = [
                ("today", s.today), ("week", s.week), ("lastWeek", s.lastWeek),
                ("lastWeekToDate", s.lastWeekToDate), ("month", s.month),
            ]
            for (label, p) in periods {
                let t = p.tokens
                print("\(label)\tinput=\(t.input) output=\(t.output) cacheWrite5m=\(t.cacheWrite5m) cacheWrite1h=\(t.cacheWrite1h) cacheRead=\(t.cacheRead) cost=\(UsageFormat.cost(p.cost))")
            }
            print("weekDaily\t" + s.weekDaily.map { UsageFormat.cost($0.cost) }.joined(separator: " "))
            print("lastWeekDaily\t" + s.lastWeekDaily.map { UsageFormat.cost($0.cost) }.joined(separator: " "))
            for limit in s.limits {
                print("limit\twindowMinutes=\(limit.windowMinutes) usedPercent=\(limit.usedPercent)")
            }
            print("diagnostics\tfilesScanned=\(s.diagnostics.filesScanned) malformedLines=\(s.diagnostics.malformedLines)")
            if !s.unpricedModels.isEmpty { print("unpriced\t\(s.unpricedModels.sorted())") }
        }
    }
}

// MARK: - 새 버전 확인

/// GitHub Releases에서 최신 버전을 조회한다. 설정에서 켠 경우에만 하루 1회 호출한다.
/// 요청에는 저장소 이름 외에 사용자 정보가 들어가지 않는다.
/// 저장소 이름은 Info.plist의 `AIUsageRepository`(`owner/name`)에서 읽고, 없으면 기능 전체가 꺼진다.
@MainActor
@Observable
final class UpdateChecker {
    private(set) var latestVersion: String?
    private(set) var lastError: String?

    let repository = Bundle.main.object(forInfoDictionaryKey: "AIUsageRepository") as? String
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    @ObservationIgnored private var loop: Task<Void, Never>?

    var isSupported: Bool { !(repository ?? "").isEmpty && currentVersion != nil }

    var hasUpdate: Bool {
        guard let latestVersion, let currentVersion else { return false }
        return latestVersion.compare(currentVersion, options: .numeric) == .orderedDescending
    }

    var releasesURL: URL? {
        repository.flatMap { URL(string: "https://github.com/\($0)/releases/latest") }
    }

    init() {
        restart()
    }

    /// 설정을 바꾼 뒤 호출한다. 꺼져 있으면 아무 요청도 보내지 않는다.
    func restart() {
        loop?.cancel()
        guard isSupported, UserDefaults.standard.bool(forKey: SettingsKey.checkForUpdates) else {
            latestVersion = nil
            return
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    private func check() async {
        guard let repository, let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return }
        struct Release: Decodable { var tag_name: String }
        do {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.data(for: request)
            let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
            latestVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}
