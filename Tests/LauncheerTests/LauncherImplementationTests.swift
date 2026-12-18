import AppKit
import Darwin
import NativeLaunchpad
import Testing
@testable import Launcheer

@Suite(.serialized)
@MainActor
struct LauncherImplementationTests {
    @Test func rendererSelectionChangesAtMacOS27() {
        #expect(LauncherImplementation(systemMajorVersion: 26) == .dock)
        #expect(LauncherImplementation(systemMajorVersion: 27) == .standalone)
        #expect(LauncherImplementation(systemMajorVersion: 28) == .standalone)
    }

    @Test func standaloneCompatibilityDoesNotCreateAnApplicationOrLoadDock() throws {
        let application: NSApplication? = NSApp
        let images = dockImages()

        try LauncherImplementation.standalone.checkCompatibility()

        #expect(application == nil)
        #expect(NSApp === application)
        #expect(dockImages() == images)
    }

    @Test func delegateSelectsTheCurrentRendererWithoutStartingIt() {
        let application: NSApplication? = NSApp
        let images = dockImages()
        let delegate = AppDelegate()

        switch LauncherImplementation.current {
        case .dock: #expect(delegate.host is LegacyHost)
        case .standalone: #expect(delegate.host is StandaloneHost)
        }

        #expect(application == nil)
        #expect(NSApp === application)
        #expect(dockImages() == images)
    }

    @Test func delegateForwardsActivationToItsHostWithoutStartingIt() throws {
        let application: NSApplication? = NSApp
        let images = dockImages()
        let host = ActivationRecordingHost()
        let delegate = AppDelegate()
        delegate.host = host
        let sender = NSObject()
        let notification = Notification(name: NSApplication.didBecomeActiveNotification, object: sender)

        delegate.applicationDidBecomeActive(notification)

        #expect(host.activations.count == 1)
        let received = try #require(host.activations.first)
        #expect(received.name == notification.name)
        #expect(received.object as? NSObject === sender)
        #expect(application == nil && NSApp === application)
        #expect(dockImages() == images)
    }

    @Test func activationBeforeStandaloneStartupDoesNotCreateAnApplicationOrLoadDock() {
        let application: NSApplication? = NSApp
        let images = dockImages()
        let host = StandaloneHost(matchingItems: { _ in [] })

        host.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))

        #expect(!host.wantsLauncherVisible)
        #expect(application == nil && NSApp === application)
        #expect(dockImages() == images)
    }

    private func dockImages() -> Set<String> {
        Set((0..<_dyld_image_count()).compactMap { index in
            guard let name = _dyld_get_image_name(index) else { return nil }
            let path = String(cString: name)
            return path == "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock" ? path : nil
        })
    }
}

@MainActor
private final class ActivationRecordingHost: NativeHost {
    private(set) var activations: [Notification] = []

    @objc override func applicationDidBecomeActive(_ notification: Notification) {
        activations.append(notification)
    }
}
