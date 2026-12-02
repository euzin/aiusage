import Foundation

public enum ClaudeCodeProviderError: LocalizedError {
    case logDirectoryNotFound([URL])

    public var errorDescription: String? {
        switch self {
        case .logDirectoryNotFound(let roots):
            String(localized: "Claude Code log directory not found: \(roots.map(\.path).joined(separator: ", "))")
        }
    }
}

/// Claude Code가 로컬에 남기는 세션 로그(`<root>/**/*.jsonl`)를 읽어 사용량을 집계한다.
/// 네트워크 호출과 인증 정보 접근은 하지 않는다.
public actor ClaudeCodeProvider: UsageProvider {
    public nonisolated let id = "claude"
    public nonisolated let displayName = "Claude Code"

    private let roots: [URL]
    private let calendar: Calendar
    private let pricing: PricingTable
    private let parser = ClaudeLogParser()

    /// 파일별로 마지막으로 읽은 바이트 위치. 다음 조회 때 그 뒤에 추가된 부분만 읽는다.
    private var offsets: [String: UInt64] = [:]
    /// 중복 제거 키 → 항목. 집계 구간(이번 달·이번 주)에 속한 항목만 보관한다.
    private var entries: [String: UsageEntry] = [:]
    /// 사용량 줄로 보이는데 JSON 해석에 실패한 줄 수(누적).
    private var malformedLines = 0
    /// 마지막 조회에서 읽기 대상이 된 파일 수.
    private var filesScanned = 0

    /// 디스크에 저장하는 상태. 앱을 다시 켰을 때 이미 읽은 부분을 다시 읽지 않게 한다.
    private struct Stored: Codable {
        var version: Int
        /// 읽는 위치가 바뀌면 캐시를 버리기 위해 roots 경로를 함께 저장한다.
        var scope: [String]
        var offsets: [String: UInt64]
        var entries: [String: UsageEntry]
        var malformedLines: Int
    }

    /// 저장 형식이나 parser 출력이 바뀌면 올린다.
    private static let storedVersion = 1
    private let storage: URL?
    private var needsSave = false

    public static var defaultRoots: [URL] { ProviderPaths.resolve().claudeRoots }

    public init(
        roots: [URL] = ClaudeCodeProvider.defaultRoots,
        calendar: Calendar = .current,
        pricing: PricingTable = .standard,
        cacheDirectory: URL? = nil
    ) {
        self.roots = roots
        self.calendar = calendar
        self.pricing = pricing
        self.storage = cacheDirectory?.appending(path: "claude.plist")
        if let storage, let stored: Stored = DiskCache.read(storage),
           stored.version == Self.storedVersion, stored.scope == roots.map(\.path) {
            offsets = stored.offsets
            entries = stored.entries
            malformedLines = stored.malformedLines
        }
    }

    public nonisolated var watchedPaths: [URL] { roots }

    public nonisolated var isAvailable: Bool {
        roots.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func fetchUsage(now: Date) throws -> UsageSnapshot {
        let cutoff = UsageAggregator.windowStart(now: now, calendar: calendar)
        let before = entries.count
        entries = entries.filter { $0.value.timestamp >= cutoff }
        if entries.count != before { needsSave = true }
        filesScanned = 0

        let fm = FileManager.default
        let existing = roots.filter { fm.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { throw ClaudeCodeProviderError.logDirectoryNotFound(roots) }

        for root in existing {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { continue }
            // 서브에이전트 로그(<session>/subagents/*.jsonl)도 하위 디렉터리 순회로 함께 읽힌다.
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                let values = try? url.resourceValues(forKeys: Set(keys))
                readNewLines(
                    of: url,
                    size: UInt64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate ?? now,
                    cutoff: cutoff
                )
            }
        }

        if needsSave, let storage {
            DiskCache.write(
                Stored(version: Self.storedVersion, scope: roots.map(\.path), offsets: offsets, entries: entries, malformedLines: malformedLines),
                to: storage
            )
            needsSave = false
        }

        var snapshot = UsageAggregator.snapshot(entries: entries.values, now: now, calendar: calendar, pricing: pricing)
        snapshot.diagnostics = ProviderDiagnostics(filesScanned: filesScanned, malformedLines: malformedLines)
        return snapshot
    }

    private func readNewLines(of url: URL, size: UInt64, modified: Date, cutoff: Date) {
        let path = url.path
        var offset = offsets[path] ?? 0

        // 한 번도 읽지 않은 파일의 수정 시각이 집계 구간 이전이면 구간 내 항목이 있을 수 없다.
        if offsets[path] == nil, modified < cutoff { return }
        if modified >= cutoff { filesScanned += 1 }
        // 파일이 줄어들었으면(교체·잘림) 처음부터 다시 읽는다.
        if size < offset { offset = 0 }
        guard size > offset else { return }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd(),
              // 마지막 개행까지만 처리한다. 쓰는 중인 마지막 줄은 다음 조회 때 읽는다.
              let lastNewline = data.lastIndex(of: 0x0A)
        else { return }

        let complete = data[data.startIndex...lastNewline]
        offsets[path] = offset + UInt64(complete.count)
        needsSave = true

        for line in complete.split(separator: 0x0A) {
            let parsed: UsageEntry?
            do {
                parsed = try parser.parseChecked(Data(line))
            } catch {
                malformedLines += 1
                continue
            }
            guard let entry = parsed, entry.timestamp >= cutoff else { continue }
            // 같은 응답이 스트리밍 중간 상태로 여러 번 기록될 수 있어 output 토큰이 더 큰 쪽을 남긴다.
            if let old = entries[entry.key], old.tokens.output > entry.tokens.output { continue }
            entries[entry.key] = entry
        }
    }
}
