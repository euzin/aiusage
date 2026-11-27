import Foundation

public enum ClaudeCodeProviderError: LocalizedError {
    case logDirectoryNotFound([URL])

    public var errorDescription: String? {
        switch self {
        case .logDirectoryNotFound(let roots):
            "Claude Code 로그 디렉터리가 없습니다: " + roots.map(\.path).joined(separator: ", ")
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

    public static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appending(path: ".claude/projects"),
            home.appending(path: ".config/claude/projects"),
        ]
    }

    public init(
        roots: [URL] = ClaudeCodeProvider.defaultRoots,
        calendar: Calendar = .current,
        pricing: PricingTable = .anthropic
    ) {
        self.roots = roots
        self.calendar = calendar
        self.pricing = pricing
    }

    public func fetchUsage(now: Date) throws -> UsageSnapshot {
        let cutoff = UsageAggregator.windowStart(now: now, calendar: calendar)
        entries = entries.filter { $0.value.timestamp >= cutoff }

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

        return UsageAggregator.snapshot(entries: entries.values, now: now, calendar: calendar, pricing: pricing)
    }

    private func readNewLines(of url: URL, size: UInt64, modified: Date, cutoff: Date) {
        let path = url.path
        var offset = offsets[path] ?? 0

        // 한 번도 읽지 않은 파일의 수정 시각이 집계 구간 이전이면 구간 내 항목이 있을 수 없다.
        if offsets[path] == nil, modified < cutoff { return }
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

        for line in complete.split(separator: 0x0A) {
            guard let entry = parser.parse(Data(line)), entry.timestamp >= cutoff else { continue }
            // 같은 응답이 스트리밍 중간 상태로 여러 번 기록될 수 있어 output 토큰이 더 큰 쪽을 남긴다.
            if let old = entries[entry.key], old.tokens.output > entry.tokens.output { continue }
            entries[entry.key] = entry
        }
    }
}
