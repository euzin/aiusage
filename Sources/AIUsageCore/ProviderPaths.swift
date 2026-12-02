import Foundation

/// provider별로 사용 기록을 읽을 위치.
///
/// 우선순위는 (1) 사용자가 설정에서 직접 지정한 폴더, (2) 각 도구가 쓰는 환경 변수, (3) 도구의 기본 위치다.
/// Finder에서 실행한 앱은 셸의 환경 변수를 받지 못하므로, 환경 변수로 위치를 바꿔 쓰는 사용자는
/// 설정에서 폴더를 직접 지정해야 한다.
public struct ProviderPaths: Sendable, Equatable {
    /// Claude Code 세션 로그 디렉터리(`projects`) 후보.
    public var claudeRoots: [URL]
    /// Codex 세션 로그 디렉터리(`sessions`, `archived_sessions`).
    public var codexRoots: [URL]
    /// opencode SQLite 파일.
    public var openCodeDatabase: URL
    /// pi 세션 로그 디렉터리.
    public var piRoots: [URL]

    /// - Parameters:
    ///   - overrides: provider id → 사용자가 지정한 데이터 폴더.
    ///     claude는 `projects`가 들어 있는 폴더(`~/.claude`), codex는 `~/.codex`,
    ///     opencode는 `opencode.db`가 들어 있는 폴더, pi는 `sessions`가 들어 있는 폴더(`~/.pi/agent`)다.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        overrides: [String: URL] = [:]
    ) -> ProviderPaths {
        func env(_ name: String) -> URL? {
            guard let value = environment[name], !value.isEmpty else { return nil }
            return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        }
        let xdgConfig = env("XDG_CONFIG_HOME") ?? home.appending(path: ".config")
        let xdgData = env("XDG_DATA_HOME") ?? home.appending(path: ".local/share")

        let claudeRoots: [URL]
        if let dir = overrides["claude"] {
            claudeRoots = [dir.appending(path: "projects")]
        } else if let value = environment["CLAUDE_CONFIG_DIR"], !value.isEmpty {
            // 쉼표로 여러 디렉터리를 줄 수 있다.
            claudeRoots = value.split(separator: ",").map {
                let path = ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
                return URL(fileURLWithPath: path).appending(path: "projects")
            }
        } else {
            claudeRoots = [home.appending(path: ".claude/projects"), xdgConfig.appending(path: "claude/projects")]
        }

        let codexHome = overrides["codex"] ?? env("CODEX_HOME") ?? home.appending(path: ".codex")
        let openCodeDir = overrides["opencode"] ?? xdgData.appending(path: "opencode")
        let piDir = overrides["pi"] ?? home.appending(path: ".pi/agent")

        return ProviderPaths(
            claudeRoots: claudeRoots,
            codexRoots: [codexHome.appending(path: "sessions"), codexHome.appending(path: "archived_sessions")],
            openCodeDatabase: openCodeDir.appending(path: "opencode.db"),
            piRoots: [piDir.appending(path: "sessions")]
        )
    }
}

public enum UsageProviders {
    /// 앱이 지원하는 모든 provider. 실제 표시 여부는 각 provider의 `isAvailable`로 정한다.
    public static func all(
        paths: ProviderPaths = .resolve(),
        calendar: Calendar = .current,
        pricing: PricingTable = .standard,
        cacheDirectory: URL? = nil
    ) -> [any UsageProvider] {
        [
            ClaudeCodeProvider(roots: paths.claudeRoots, calendar: calendar, pricing: pricing, cacheDirectory: cacheDirectory),
            CodexProvider(roots: paths.codexRoots, calendar: calendar, pricing: pricing, cacheDirectory: cacheDirectory),
            OpenCodeProvider(database: paths.openCodeDatabase, calendar: calendar, pricing: pricing, cacheDirectory: cacheDirectory),
            PiProvider(roots: paths.piRoots, calendar: calendar, pricing: pricing, cacheDirectory: cacheDirectory),
        ]
    }

    /// 파싱 결과 캐시를 두는 기본 위치(`~/Library/Caches/AIUsage`).
    public static var defaultCacheDirectory: URL { DiskCache.defaultDirectory }
}
