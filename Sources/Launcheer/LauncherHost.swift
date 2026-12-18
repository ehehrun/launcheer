import AppKit
import NativeLaunchpad

@MainActor
@objc protocol LauncherHost: NSApplicationDelegate {
    var items: [URL] { get set }
    var verifying: Bool { get set }
    var automatedVerification: Bool { get set }
    var showOnlyOnMainScreen: Bool { get set }
    var iconDidLoad: ((URL) -> Void)? { get set }
    var window: NSWindow { get }
    var wantsLauncherVisible: Bool { get }
    func showLauncher()
    func hideLauncher()
    func hideLauncherImmediately()
    func toggleLauncher()
    func reloadItems(_ items: [URL])
    func refreshSearchResults()
    func authorizeDesktopImage(_ sender: Any)
    func showSettings(_ sender: Any)
    func autoArrange(_ sender: Any)
    func arrangeItems(_ changes: @escaping (NativeLayout) -> Bool, forPreset preset: String) throws
    @objc(savedPresets:)
    func savedPresets() throws -> [NativeSavedPreset]
    func saveCurrentLayoutAs(_ title: String) throws -> String
    func refreshBackground()
    func applyAnimationSettings()
    func icon(forItem item: URL) -> NSImage
    func handleControllerKey(_ keyCode: UInt16, pressed: Bool, repeated: Bool)
}

extension NativeHost: LauncherHost {}

@MainActor
final class LegacyHost: NativeHost {
    private let matchingItems: (String) -> [URL]

    init(matchingItems: @escaping (String) -> [URL]) {
        self.matchingItems = matchingItems
        super.init()
    }

    override func matchingItems(for query: String) -> [URL] {
        verifying ? super.matchingItems(for: query) : matchingItems(query)
    }
}

enum LauncherImplementation: String {
    case dock, standalone

    init(systemMajorVersion: Int) {
        self = systemMajorVersion < 27 ? .dock : .standalone
    }

    static var current: Self {
        Self(systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    func checkCompatibility() throws {
        if self == .dock {
            var error: NSError?
            guard NativeInitializeDock(&error) else { throw error! }
        }
    }
}
