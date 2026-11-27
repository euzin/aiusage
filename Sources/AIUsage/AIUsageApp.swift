import AIUsageCore
import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--print") {
            printUsageAndExit()
        }
        AIUsageApp.main()
    }

    /// `AIUsage --print`: UI 없이 집계 결과만 출력한다. 집계값 검증용.
    private static func printUsageAndExit() -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let s = try await ClaudeCodeProvider().fetchUsage(now: Date())
                for (label, p) in [("today", s.today), ("week", s.week), ("month", s.month)] {
                    let t = p.tokens
                    print("\(label)\tinput=\(t.input) output=\(t.output) cacheWrite5m=\(t.cacheWrite5m) cacheWrite1h=\(t.cacheWrite1h) cacheRead=\(t.cacheRead) cost=\(UsageFormat.cost(p.cost))")
                }
                if !s.unpricedModels.isEmpty { print("unpriced\t\(s.unpricedModels.sorted())") }
            } catch {
                print("error\t\(error.localizedDescription)")
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}

struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = UsageStore(providers: [ClaudeCodeProvider()])

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // .app 번들 없이 `swift run`으로 실행해도 Dock 아이콘이 생기지 않게 한다.
        // 번들에서는 Info.plist의 LSUIElement가 같은 일을 한다.
        NSApp.setActivationPolicy(.accessory)

        // AIUSAGE_DEBUG=1 로 실행하면 status item 창이 실제로 만들어졌는지 stderr에 출력한다.
        if ProcessInfo.processInfo.environment["AIUSAGE_DEBUG"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                for window in NSApp.windows {
                    let line = "window class=\(window.className) visible=\(window.isVisible) frame=\(window.frame) screen=\(window.screen?.frame ?? .zero)\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
        }
    }
}

struct MenuBarLabel: View {
    let store: UsageStore
    @AppStorage(SettingsKey.menuBarMetric) private var metric = MenuBarMetric.todayCost

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "chart.bar.fill")
            Text(store.menuBarText(for: metric))
        }
    }
}
