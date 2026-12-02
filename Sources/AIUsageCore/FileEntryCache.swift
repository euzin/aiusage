import Foundation

/// 로그 파일 1개를 파싱한 결과.
struct ParsedFile: Codable, Sendable {
    var entries: [UsageEntry] = []
    /// 사용량 줄로 보이는데 JSON 해석에 실패한 줄 수.
    var malformedLines = 0
    /// 파일에 기록된 가장 최근 한도 상태(Codex만).
    var limits: LimitSnapshot?
}

/// 파일 단위 파싱 결과를 보관한다. 크기나 수정 시각이 바뀐 파일만 다시 파싱한다.
/// 줄 사이에 상태가 이어지는 로그(Codex의 현재 모델 등)는 파일 전체를 다시 읽어야 해서
/// Claude Code처럼 추가분만 읽는 방식을 쓰지 않는다.
///
/// `storage`를 주면 결과를 디스크에 저장해, 앱을 다시 켰을 때 바뀌지 않은 파일을 다시 파싱하지 않는다.
struct FileEntryCache {
    private struct Cached: Codable {
        var size: Int
        var modified: Date
        var parsed: ParsedFile
    }

    private struct Stored: Codable {
        var version: Int
        var files: [String: Cached]
    }

    /// 저장 형식이나 parser 출력이 바뀌면 올린다. 값이 다른 캐시 파일은 버린다.
    private static let version = 1

    private var cached: [String: Cached] = [:]
    private let storage: URL?

    init(storage: URL? = nil) {
        self.storage = storage
        if let storage, let stored: Stored = DiskCache.read(storage), stored.version == Self.version {
            cached = stored.files
        }
    }

    /// `roots` 아래에서 확장자가 `ext`이고 `cutoff` 이후에 수정된 파일의 파싱 결과를 모두 반환한다.
    mutating func scan(
        roots: [URL],
        ext: String,
        cutoff: Date,
        parse: (URL, Data) -> ParsedFile
    ) -> [ParsedFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        var next: [String: Cached] = [:]
        var changed = false

        for root in roots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in enumerator where url.pathExtension == ext {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      let modified = values.contentModificationDate, modified >= cutoff
                else { continue }
                let size = values.fileSize ?? 0

                if let old = cached[url.path], old.size == size, old.modified == modified {
                    next[url.path] = old
                } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                    next[url.path] = Cached(size: size, modified: modified, parsed: parse(url, data))
                    changed = true
                }
            }
        }

        // 지워졌거나 집계 구간을 벗어난 파일은 여기서 빠진다.
        if next.count != cached.count { changed = true }
        cached = next
        if changed, let storage {
            DiskCache.write(Stored(version: Self.version, files: cached), to: storage)
        }
        return next.values.map(\.parsed)
    }
}

/// 캐시 파일 읽기·쓰기. 실패해도 다음 조회에서 원본 로그를 다시 읽으면 되므로 오류는 무시한다.
enum DiskCache {
    static func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(T.self, from: data)
    }

    static func write(_ value: some Encodable, to url: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// `~/Library/Caches/AIUsage`
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches")
        return base.appending(path: "AIUsage")
    }
}

extension Sequence<ParsedFile> {
    /// 여러 파일의 항목을 중복 제거 키로 합친다. 같은 키가 여러 파일에 있으면 1건만 남긴다.
    func uniqueEntries() -> [UsageEntry] {
        var byKey: [String: UsageEntry] = [:]
        for file in self {
            for entry in file.entries { byKey[entry.key] = entry }
        }
        return Array(byKey.values)
    }

    var diagnostics: ProviderDiagnostics {
        reduce(into: ProviderDiagnostics()) {
            $0.filesScanned += 1
            $0.malformedLines += $1.malformedLines
        }
    }
}
