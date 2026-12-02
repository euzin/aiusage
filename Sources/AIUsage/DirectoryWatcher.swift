import CoreServices
import Foundation

/// 디렉터리 아래 파일 변경을 FSEvents로 감시한다. 변경이 있으면 main queue에서 `onChange`를 부른다.
/// FSEvents가 `latency` 동안의 변경을 묶어서 한 번에 전달하므로 연속 쓰기에도 호출은 드물다.
/// `stream`은 init과 deinit에서만 바뀌고 `onChange`는 불변이라 `@unchecked Sendable`로 둔다.
final class DirectoryWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    /// 존재하지 않는 경로는 감시 대상에서 뺀다.
    init(paths: [URL], latency: TimeInterval = 2, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        let existing = paths.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            // kFSEventStreamCreateFlagUseCFTypes를 줬으므로 eventPaths는 CFArray<CFString>이다.
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            // SQLite를 읽기 전용으로 열어도 `-shm` 파일은 갱신된다. 이 파일만 바뀐 경우는
            // 우리 자신의 조회가 만든 변경이므로 무시한다(무시하지 않으면 조회가 끝없이 반복된다).
            guard count > 0, paths.contains(where: { !$0.hasSuffix("-shm") }) else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            // 아래에서 dispatch queue를 main으로 지정했다.
            MainActor.assumeIsolated { watcher.onChange() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, existing as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
