import AppKit
import Testing
@testable import Launcheer

@Suite(.serialized)
@MainActor
struct ApplicationDirectoryMonitorTests {
    @Test func laterMetadataAndIconWritesReportTheSameApplication() async throws {
        #expect(NSApp == nil)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(at: root.appendingPathComponent("Installing.app"))
        let scanned = try #require(ApplicationScanner.scan(roots: [root]).first)
        #expect(app == scanned.url)
        var changes: [[URL]] = []
        let monitor = ApplicationDirectoryMonitor(urls: [root]) { urls in
            MainActor.assumeIsolated { changes.append(urls) }
        }
        monitor.start()
        defer { monitor.stop() }

        try writeInfo(to: app, name: "Installed")
        let metadataReported = try await waitUntil { changes.contains { $0.contains(app) } }
        #expect(metadataReported)

        try await Task.sleep(for: .seconds(1))
        let priorCount = changes.count
        try Data([1, 2, 3]).write(to: app.appendingPathComponent("Contents/Resources/Icon.icns"))
        let iconReported = try await waitUntil {
            changes.dropFirst(priorCount).contains { $0.contains(app) }
        }

        #expect(iconReported)
        #expect(changes.flatMap { $0 }.allSatisfy { $0 == app })
        #expect(NSApp == nil)
    }

    @Test func aBurstReportsEveryChangedApplication() async throws {
        #expect(NSApp == nil)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = ["First.app", "Second.app", "Third.app"].map {
            URL(fileURLWithPath: root.appendingPathComponent($0).path, isDirectory: true)
        }
        var changes = Set<URL>()
        let monitor = ApplicationDirectoryMonitor(urls: [root]) { urls in
            MainActor.assumeIsolated { changes.formUnion(urls) }
        }
        monitor.start()
        defer { monitor.stop() }

        for app in apps {
            _ = try makeApp(at: app)
            try Data([1]).write(to: app.appendingPathComponent("Contents/Resources/Icon.icns"))
        }
        #expect(Set(ApplicationScanner.scan(roots: [root]).map(\.url)) == Set(apps))
        let allReported = try await waitUntil { changes.isSuperset(of: apps) }

        #expect(allReported)
        #expect(changes == Set(apps))
        #expect(NSApp == nil)
    }

    @Test func uppercaseBundlesAndNestedResourcesReportTheOuterApplication() async throws {
        #expect(NSApp == nil)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(at: root.appendingPathComponent("Upper.APP"))
        let helper = try makeApp(at: app.appendingPathComponent("Contents/Helpers/Nested.app"))
        var changes = Set<URL>()
        let monitor = ApplicationDirectoryMonitor(urls: [root]) { urls in
            MainActor.assumeIsolated { changes.formUnion(urls) }
        }
        monitor.start()
        defer { monitor.stop() }

        try Data([1]).write(to: helper.appendingPathComponent("Contents/Resources/Icon.icns"))
        let outerReported = try await waitUntil { changes.contains(app) }

        #expect(outerReported)
        #expect(changes == [app])
        #expect(NSApp == nil)
    }

    @Test func stoppingTheStreamStopsChangeNotifications() async throws {
        #expect(NSApp == nil)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(at: root.appendingPathComponent("Stopped.app"))
        var changes: [[URL]] = []
        let monitor = ApplicationDirectoryMonitor(urls: [root]) { urls in
            MainActor.assumeIsolated { changes.append(urls) }
        }
        monitor.start()
        defer { monitor.stop() }
        try Data([1]).write(to: app.appendingPathComponent("Contents/Resources/Before.icns"))
        let started = try await waitUntil { !changes.isEmpty }
        #expect(started)

        monitor.stop()
        let priorCount = changes.count
        try Data([2]).write(to: app.appendingPathComponent("Contents/Resources/After.icns"))
        try await Task.sleep(for: .seconds(2))

        #expect(changes.count == priorCount)
        #expect(NSApp == nil)
    }

    @Test func applicationSymlinkEventsReportTheRealTarget() async throws {
        #expect(NSApp == nil)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let target = try makeApp(at: root.appendingPathComponent("Installed/Real.app"))
        var changes = Set<URL>()
        let monitor = ApplicationDirectoryMonitor(urls: [applications]) { urls in
            MainActor.assumeIsolated { changes.formUnion(urls) }
        }
        monitor.start()
        defer { monitor.stop() }

        try FileManager.default.createSymbolicLink(at: applications.appendingPathComponent("Linked.app"), withDestinationURL: target)
        let scanned = try #require(ApplicationScanner.scan(roots: [applications]).first)
        #expect(scanned.url == target)
        let targetReported = try await waitUntil { changes.contains(scanned.url) }

        #expect(targetReported)
        #expect(changes == [scanned.url])
        #expect(NSApp == nil)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LauncheerDirectoryMonitorTests-" + UUID().uuidString)
            .resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeApp(at url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try writeInfo(to: url, name: url.deletingPathExtension().lastPathComponent)
        return URL(fileURLWithPath: url.path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    }

    private func writeInfo(to url: URL, name: String) throws {
        let info = ["CFBundleIdentifier": "vip.kodify.monitor-test." + name, "CFBundleName": name, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(6))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }
}
