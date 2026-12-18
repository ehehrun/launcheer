import CoreServices
import Foundation

final class ApplicationDirectoryMonitor {
    private let paths: [String]
    private let onChange: ([URL]) -> Void
    private var stream: FSEventStreamRef?

    init(urls: [URL], onChange: @escaping ([URL]) -> Void) {
        self.paths = urls
            .map { $0.standardizedFileURL.path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    func start() {
        guard stream == nil, !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, eventCount, eventPaths, _, _ in
            guard let info else { return }
            let monitor = Unmanaged<ApplicationDirectoryMonitor>.fromOpaque(info).takeUnretainedValue()
            let items = monitor.changedApplications(eventCount: eventCount, eventPaths: eventPaths)
            if !items.isEmpty { monitor.onChange(items) }
        }

        stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.75,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        )

        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func changedApplications(eventCount: Int, eventPaths: UnsafeMutableRawPointer) -> [URL] {
        guard eventCount > 0 else { return [] }
        let paths = unsafeBitCast(eventPaths, to: NSArray.self) as! [String]
        var items = Set<URL>()
        for path in paths {
            let components = (path as NSString).pathComponents
            guard let index = components.firstIndex(where: {
                ($0 as NSString).pathExtension.caseInsensitiveCompare("app") == .orderedSame
            }) else { continue }
            let appPath = NSString.path(withComponents: Array(components[...index]))
            items.insert(URL(fileURLWithPath: appPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL)
        }
        return Array(items)
    }
}
