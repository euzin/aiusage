import Foundation
import SQLite3

public enum OpenCodeProviderError: LocalizedError {
    case sqlite(String)

    public var errorDescription: String? {
        switch self {
        case .sqlite(let message): String(localized: "opencode database query failed: \(message)")
        }
    }
}

/// opencode의 assistant 메시지에 기록된 토큰 수를 집계한다.
///
/// - 현재 버전은 `opencode.db`(SQLite)의 `message` 테이블에 저장한다. DB는 읽기 전용으로 열고 SELECT만 실행한다.
/// - DB가 없으면 구버전 저장 방식인 `storage/message/<session>/<id>.json` 파일을 읽는다.
///   (구버전 형식은 이 저장소의 테스트 fixture로만 확인했다.)
public actor OpenCodeProvider: UsageProvider {
    public nonisolated let id = "opencode"
    public nonisolated let displayName = "opencode"

    private let database: URL
    private let legacyRoot: URL
    private let calendar: Calendar
    private let pricing: PricingTable
    private let decoder = JSONDecoder()
    private var legacyCache: FileEntryCache

    public static var defaultDatabase: URL { ProviderPaths.resolve().openCodeDatabase }

    public init(
        database: URL = OpenCodeProvider.defaultDatabase,
        calendar: Calendar = .current,
        pricing: PricingTable = .standard,
        cacheDirectory: URL? = nil
    ) {
        self.database = database
        self.legacyRoot = database.deletingLastPathComponent().appending(path: "storage/message")
        self.calendar = calendar
        self.pricing = pricing
        self.legacyCache = FileEntryCache(storage: cacheDirectory?.appending(path: "opencode-legacy.plist"))
    }

    private nonisolated var hasDatabase: Bool { FileManager.default.fileExists(atPath: database.path) }

    public nonisolated var isAvailable: Bool {
        hasDatabase || FileManager.default.fileExists(atPath: legacyRoot.path)
    }

    /// SQLite는 WAL 파일에 먼저 쓰므로 DB 파일이 아니라 DB가 들어 있는 디렉터리를 감시한다.
    public nonisolated var watchedPaths: [URL] { [database.deletingLastPathComponent()] }

    public func fetchUsage(now: Date) throws -> UsageSnapshot {
        let cutoff = UsageAggregator.windowStart(now: now, calendar: calendar)
        let entries: [UsageEntry]
        var diagnostics = ProviderDiagnostics()

        if hasDatabase {
            (entries, diagnostics) = try readDatabase(since: cutoff)
        } else {
            let decoder = decoder
            let files = legacyCache.scan(roots: [legacyRoot], ext: "json", cutoff: cutoff) { url, data in
                var parsed = ParsedFile()
                do {
                    let id = url.deletingPathExtension().lastPathComponent
                    if let entry = try Self.entry(id: id, created: nil, data: data, decoder: decoder) {
                        parsed.entries.append(entry)
                    }
                } catch {
                    parsed.malformedLines += 1
                }
                return parsed
            }
            entries = files.uniqueEntries()
            diagnostics = files.diagnostics
        }

        var snapshot = UsageAggregator.snapshot(entries: entries, now: now, calendar: calendar, pricing: pricing)
        snapshot.diagnostics = diagnostics
        return snapshot
    }

    private func readDatabase(since cutoff: Date) throws -> ([UsageEntry], ProviderDiagnostics) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw OpenCodeProviderError.sqlite(db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed")
        }
        // opencode가 쓰는 중이면 잠깐 기다린다.
        sqlite3_busy_timeout(db, 2000)

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT id, time_created, data FROM message WHERE time_created >= ?1"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw OpenCodeProviderError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        // time_created는 epoch 밀리초다.
        sqlite3_bind_int64(statement, 1, Int64(cutoff.timeIntervalSince1970 * 1000))

        var entries: [UsageEntry] = []
        var diagnostics = ProviderDiagnostics()
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else {
                throw OpenCodeProviderError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
            guard let idText = sqlite3_column_text(statement, 0),
                  let blob = sqlite3_column_blob(statement, 2)
            else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 2)))
            let created = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 1)) / 1000)
            diagnostics.filesScanned += 1
            do {
                if let entry = try Self.entry(id: String(cString: idText), created: created, data: data, decoder: decoder) {
                    entries.append(entry)
                }
            } catch {
                diagnostics.malformedLines += 1
            }
        }
        return (entries, diagnostics)
    }

    /// 메시지 JSON 1건을 변환한다. user 메시지와 토큰이 0인 메시지는 nil이고, JSON 해석에 실패하면 오류를 던진다.
    /// `created`가 nil이면(구버전 파일) JSON의 `time.created`를 쓴다.
    static func entry(id: String, created: Date?, data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> UsageEntry? {
        let message = try decoder.decode(Message.self, from: data)
        guard message.role == "assistant", let t = message.tokens,
              let timestamp = created ?? message.time?.created.map({ Date(timeIntervalSince1970: $0 / 1000) })
        else { return nil }

        let tokens = TokenUsage(
            input: t.input ?? 0,
            // reasoning 토큰은 output과 따로 기록되고 output 단가로 과금된다.
            output: (t.output ?? 0) + (t.reasoning ?? 0),
            cacheWrite5m: t.cache?.write ?? 0,
            cacheRead: t.cache?.read ?? 0
        )
        guard tokens.total > 0 else { return nil }

        return UsageEntry(
            key: "opencode:\(id)",
            timestamp: timestamp,
            model: message.modelID ?? "unknown",
            tokens: tokens,
            reportedCost: message.cost,
            project: message.path?.root ?? message.path?.cwd
        )
    }

    private struct Message: Decodable {
        var role: String?
        var modelID: String?
        var cost: Double?
        var tokens: Tokens?
        var path: Path?
        var time: Time?
    }

    private struct Tokens: Decodable {
        var input: Int?
        var output: Int?
        var reasoning: Int?
        var cache: Cache?
    }

    private struct Cache: Decodable {
        var read: Int?
        var write: Int?
    }

    private struct Path: Decodable {
        var cwd: String?
        var root: String?
    }

    private struct Time: Decodable {
        /// epoch 밀리초.
        var created: Double?
    }
}
