import Foundation

/// 요청 1건(또는 합산 구간)의 토큰 수.
public struct TokenUsage: Sendable, Equatable, Codable {
    public var input = 0
    public var output = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var cacheRead = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    public var total: Int { input + output + cacheWrite + cacheRead }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheWrite5m += rhs.cacheWrite5m
        lhs.cacheWrite1h += rhs.cacheWrite1h
        lhs.cacheRead += rhs.cacheRead
    }
}

/// 로그에서 읽은 API 응답 1건.
public struct UsageEntry: Sendable, Equatable, Codable {
    /// 중복 제거 키. 같은 응답이 로그에 여러 줄로 기록되므로 이 키로 1건만 남긴다.
    public var key: String
    public var timestamp: Date
    public var model: String
    public var tokens: TokenUsage
    /// 로그에 기록된 비용(USD). opencode·pi처럼 도구가 직접 비용을 남기는 경우에만 있다.
    /// 0보다 크면 단가표 대신 이 값을 쓴다.
    public var reportedCost: Double?
    /// 요청을 보낸 작업 디렉터리의 절대 경로. 로그에 없으면 nil이다.
    public var project: String?

    public init(
        key: String,
        timestamp: Date,
        model: String,
        tokens: TokenUsage,
        reportedCost: Double? = nil,
        project: String? = nil
    ) {
        self.key = key
        self.timestamp = timestamp
        self.model = model
        self.tokens = tokens
        self.reportedCost = reportedCost
        self.project = project
    }
}

public struct ModelUsage: Sendable, Equatable {
    public var tokens = TokenUsage()
    /// API 정가 기준 추정 비용(USD). 단가표에 없는 모델은 0.
    public var cost = 0.0

    public init() {}

    public static func += (lhs: inout ModelUsage, rhs: ModelUsage) {
        lhs.tokens += rhs.tokens
        lhs.cost += rhs.cost
    }
}

/// 한 기간(오늘/이번 주/이번 달)의 합계.
public struct PeriodUsage: Sendable, Equatable {
    public var tokens = TokenUsage()
    public var cost = 0.0
    public var byModel: [String: ModelUsage] = [:]

    public init() {}

    public static func += (lhs: inout PeriodUsage, rhs: PeriodUsage) {
        lhs.tokens += rhs.tokens
        lhs.cost += rhs.cost
        for (model, usage) in rhs.byModel { lhs.byModel[model, default: ModelUsage()] += usage }
    }
}

/// 구독 플랜의 사용 한도 창 1개. Codex 로그의 `rate_limits`에서 읽는다.
public struct UsageLimit: Sendable, Equatable, Codable {
    /// 창 길이(분). 300 = 5시간, 10080 = 1주.
    public var windowMinutes: Int
    /// 창 안에서 쓴 비율(0~100).
    public var usedPercent: Double
    /// 창이 초기화되는 시각.
    public var resetsAt: Date?

    public init(windowMinutes: Int, usedPercent: Double, resetsAt: Date?) {
        self.windowMinutes = windowMinutes
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

/// 로그의 한 시점에 기록된 한도 상태.
public struct LimitSnapshot: Sendable, Equatable, Codable {
    public var observedAt: Date
    public var limits: [UsageLimit]

    public init(observedAt: Date, limits: [UsageLimit]) {
        self.observedAt = observedAt
        self.limits = limits
    }
}

/// 조회 1회에서 provider가 읽은 범위. 값이 0으로 나올 때 원인을 찾는 용도다.
public struct ProviderDiagnostics: Sendable, Equatable {
    /// 집계 구간에 걸쳐 있어 읽기 대상이 된 파일(또는 DB 행) 수.
    public var filesScanned = 0
    /// 사용량 줄로 보이는데 JSON 해석에 실패한 줄 수. 로그 포맷이 바뀌면 이 값이 늘어난다.
    public var malformedLines = 0

    public init(filesScanned: Int = 0, malformedLines: Int = 0) {
        self.filesScanned = filesScanned
        self.malformedLines = malformedLines
    }
}

public struct UsageSnapshot: Sendable, Equatable {
    /// `recentDays`의 길이.
    public static let recentDayCount = 30

    public var today = PeriodUsage()
    public var week = PeriodUsage()
    public var month = PeriodUsage()
    /// 전주(이번 주 시작 7일 전 ~ 이번 주 시작) 전체.
    public var lastWeek = PeriodUsage()
    /// 전주 중 지금과 같은 요일·시각까지의 합계. 진행 중인 이번 주와 같은 길이로 비교할 때 쓴다.
    public var lastWeekToDate = PeriodUsage()
    /// 이번 주 요일별 합계. 인덱스 0이 주 시작 요일이고 항상 7개다.
    public var weekDaily = [ModelUsage](repeating: ModelUsage(), count: 7)
    /// 전주 요일별 합계. `weekDaily`와 같은 인덱스 규칙이다.
    public var lastWeekDaily = [ModelUsage](repeating: ModelUsage(), count: 7)
    /// 최근 30일 일별 합계. 마지막 원소가 오늘이다.
    public var recentDays = [ModelUsage](repeating: ModelUsage(), count: UsageSnapshot.recentDayCount)
    /// 이번 주 프로젝트(작업 디렉터리 절대 경로)별 합계. 경로가 기록되지 않은 요청은 빠진다.
    public var weekByProject: [String: ModelUsage] = [:]
    /// 이번 주 시작 시각. 요일 라벨 계산에 쓴다.
    public var weekStart: Date
    /// 구독 플랜 한도 사용률. 로그에 한도 정보가 있는 provider(Codex)만 채운다.
    public var limits: [UsageLimit] = []
    /// 단가표에 없어 비용이 0으로 계산된 모델 ID.
    public var unpricedModels: Set<String> = []
    public var diagnostics = ProviderDiagnostics()
    public var fetchedAt: Date

    public init(fetchedAt: Date, weekStart: Date? = nil) {
        self.fetchedAt = fetchedAt
        self.weekStart = weekStart ?? fetchedAt
    }

    /// 여러 provider의 snapshot을 합친다. `weekStart`와 `fetchedAt`은 첫 번째 값을 따른다.
    /// `limits`는 provider마다 의미가 달라 합치지 않고 비운다.
    public static func merged(_ snapshots: [UsageSnapshot]) -> UsageSnapshot? {
        guard var result = snapshots.first else { return nil }
        result.limits = []
        for s in snapshots.dropFirst() {
            result.today += s.today
            result.week += s.week
            result.month += s.month
            result.lastWeek += s.lastWeek
            result.lastWeekToDate += s.lastWeekToDate
            for i in 0..<7 {
                result.weekDaily[i] += s.weekDaily[i]
                result.lastWeekDaily[i] += s.lastWeekDaily[i]
            }
            for i in 0..<recentDayCount { result.recentDays[i] += s.recentDays[i] }
            for (project, usage) in s.weekByProject { result.weekByProject[project, default: ModelUsage()] += usage }
            result.unpricedModels.formUnion(s.unpricedModels)
            result.diagnostics.filesScanned += s.diagnostics.filesScanned
            result.diagnostics.malformedLines += s.diagnostics.malformedLines
        }
        return result
    }
}

/// AI provider 1개의 사용량 조회. provider를 추가할 때 이 프로토콜을 구현한다.
public protocol UsageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// 이 Mac에 해당 도구의 사용 기록(로그 디렉터리·DB 파일)이 있는지. 없으면 화면에 표시하지 않는다.
    var isAvailable: Bool { get }
    /// 변경을 감시할 디렉터리. 이 안의 파일이 바뀌면 앱이 다시 조회한다.
    var watchedPaths: [URL] { get }
    func fetchUsage(now: Date) async throws -> UsageSnapshot
}
