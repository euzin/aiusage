// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIUsage",
    platforms: [.macOS(.v14)],
    targets: [
        // 로그 파싱·집계·단가 계산. UI 의존성이 없어 단위 테스트 대상이다.
        .target(name: "AIUsageCore"),
        // 메뉴 막대 앱.
        .executableTarget(name: "AIUsage", dependencies: ["AIUsageCore"]),
        .testTarget(name: "AIUsageCoreTests", dependencies: ["AIUsageCore"]),
    ]
)
