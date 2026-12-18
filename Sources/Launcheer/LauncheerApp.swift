import AppKit
import NativeLaunchpad

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var host: NSObject & LauncherHost = {
        let matchingItems: (String) -> [URL] = { [unowned self] query in
            searchModel.matchingItems(query).map(\.url)
        }
        switch LauncherImplementation.current {
        case .dock: return LegacyHost(matchingItems: matchingItems)
        case .standalone: return StandaloneHost(matchingItems: matchingItems)
        }
    }()
    private var hotKeyManager: GlobalHotKeyManager?
    private var applicationDirectoryMonitor: ApplicationDirectoryMonitor?
    private var runningApplicationMonitor: RunningApplicationMonitor?
    private var applicationReloadTask: Task<Void, Never>?
    private var changedApplications = Set<URL>()
    private var controllerNavigation: GameControllerNavigation?
    private var controllerVisibility: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var settingsController: SettingsWindowController?
    private var quickSearch: QuickSearchController?
    private var autoArrangeTask: Task<Void, Never>?
    private var searchModel = QuickSearchModel(items: [])
    private var searchIndexTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !host.verifying {
            host.showOnlyOnMainScreen = DisplaySettings.load().showOnlyOnMainScreen
            SettingsWindowController.restoreApplicationIcon()
            if Bundle.main.bundleURL.pathExtension == "app" {
                do {
                    runningApplicationMonitor = try RunningApplicationMonitor(url: Bundle.main.bundleURL) {
                        NSApp.terminate(nil)
                    }
                } catch {
                    DebugLog.write("running application monitor failed: \(error.localizedDescription)")
                    NSApp.terminate(nil)
                    return
                }
            }
            applicationDirectoryMonitor = ApplicationDirectoryMonitor(urls: ApplicationScanner.applicationRoots()) { [weak self] items in
                Task { @MainActor in self?.scheduleApplicationReload(items) }
            }
            applicationDirectoryMonitor?.start()
        }

        host.applicationDidFinishLaunching?(notification)
        guard !host.verifying else { return }
        let navigation = GameControllerNavigation { [weak self] keyCode, pressed, repeated in
            self?.host.handleControllerKey(keyCode, pressed: pressed, repeated: repeated)
        }
        controllerNavigation = navigation
        navigation.start()
        observeHost(navigation: navigation)
        do {
            hotKeyManager = try GlobalHotKeyManager(
                onToggle: { [weak self] in self?.handleLauncherShortcut() },
                onSearch: { [weak self] in self?.toggleQuickSearch() }
            )
        } catch {
            var settings = ShortcutSettings.loadSearch()
            settings.isEnabled = false
            settings.saveSearch()
            NSAlert(error: error).runModal()
        }
        if let hotKeyManager {
            do { try hotKeyManager.applyCurrentSettings() }
            catch { NSAlert(error: error).runModal() }
            var searchSettings = ShortcutSettings.loadSearch()
            do { try hotKeyManager.applySearchSettings(searchSettings) }
            catch {
                searchSettings.isEnabled = false
                searchSettings.saveSearch()
                NSAlert(error: error).runModal()
            }
        }
        host.iconDidLoad = { [weak self] url in
            MainActor.assumeIsolated { self?.quickSearch?.refreshIcon(for: url) }
        }
    }

    private func observeHost(navigation: GameControllerNavigation) {
        let visibilityChanged: @MainActor () -> Void = { [weak self, weak navigation] in
            guard let self else { return }
            navigation?.setActive(host.wantsLauncherVisible)
        }
        let itemsChanged: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            updateSearchIndex(host.items)
        }
        switch LauncherImplementation.current {
        case .dock:
            let host = host as! NativeHost
            controllerVisibility = host.observe(\.wantsLauncherVisible, options: [.initial, .new]) { _, _ in
                MainActor.assumeIsolated { visibilityChanged() }
            }
            itemObservation = host.observe(\.items, options: [.initial, .new]) { _, _ in
                MainActor.assumeIsolated { itemsChanged() }
            }
        case .standalone:
            let host = host as! StandaloneHost
            controllerVisibility = host.observe(\.wantsLauncherVisible, options: [.initial, .new]) { _, _ in
                MainActor.assumeIsolated { visibilityChanged() }
            }
            itemObservation = host.observe(\.items, options: [.initial, .new]) { _, _ in
                MainActor.assumeIsolated { itemsChanged() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        itemObservation?.invalidate()
        host.iconDidLoad = nil
        quickSearch?.hide()
        settingsController?.close()
        controllerVisibility?.invalidate()
        controllerNavigation?.stop()
        controllerNavigation = nil
        applicationReloadTask?.cancel()
        autoArrangeTask?.cancel()
        searchIndexTask?.cancel()
        applicationDirectoryMonitor?.stop()
        runningApplicationMonitor?.stop()
        hotKeyManager?.stop()
        host.applicationWillTerminate?(notification)
    }

    private func showLauncher() {
        quickSearch?.hide()
        settingsController?.window?.orderOut(nil)
        host.showLauncher()
    }

    func applicationDidResignActive(_ notification: Notification) {
        host.applicationDidResignActive?(notification)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        host.applicationDidBecomeActive?(notification)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if host.wantsLauncherVisible { host.hideLauncher() }
        else { showLauncher() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        host.applicationDockMenu?(sender)
    }

    private func updateSearchIndex(_ urls: [URL]) {
        searchIndexTask?.cancel()
        searchIndexTask = Task { [weak self] in
            let model = await Task.detached(priority: .userInitiated) {
                QuickSearchModel(items: urls)
            }.value
            guard !Task.isCancelled, let self else { return }
            searchModel = model
            quickSearch?.updateIndex(model)
            host.refreshSearchResults()
        }
    }

    @objc func openSettings(_ sender: Any?) {
        guard !host.verifying else { return }
        host.hideLauncherImmediately()
        quickSearch?.hide()
        if settingsController == nil {
            settingsController = SettingsWindowController(
                onBackgroundChange: { [weak self] in self?.host.refreshBackground() },
                onAnimationsChange: { [weak self] in self?.host.applyAnimationSettings() },
                onSearchChange: { [weak self] enabled, keyCode, modifiers in
                    if !enabled {
                        try self?.hotKeyManager?.applySearchSettings(ShortcutSettings(isEnabled: false, keyCode: keyCode, modifiers: modifiers))
                        self?.quickSearch?.hide()
                        return
                    }
                    guard let manager = self?.hotKeyManager else {
                        throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [
                            NSLocalizedDescriptionKey: "全局快捷键服务不可用，请重新启动 Launcheer 后再试。"
                        ])
                    }
                    try manager.applySearchSettings(ShortcutSettings(isEnabled: enabled, keyCode: keyCode, modifiers: modifiers))
                },
                onAutoArrange: { [weak self] in self?.buildArrangement(nil) },
                onSavedPresets: { [unowned self] in try self.host.savedPresets() },
                onSavePreset: { [unowned self] title in try self.host.saveCurrentLayoutAs(title) }
            )
        }
        settingsController?.show()
    }

    @objc func buildArrangement(_ sender: Any?) {
        guard !host.verifying, autoArrangeTask == nil else { return }
        do {
            let settings = try AutoArrangeSettings.load()
            let urls = host.items
            autoArrangeTask = Task { [weak self] in
                defer { self?.autoArrangeTask = nil }
                let groups: [AutoArrangeGroup]
                if settings.customPreset == nil && settings.preset == .categories {
                    let apps = await Task.detached(priority: .userInitiated) {
                        AutoArrange.readApps(urls)
                    }.value
                    groups = AutoArrange.groups(apps: apps, settings: settings)
                } else {
                    groups = []
                }
                guard !Task.isCancelled, let self else { return }
                do {
                    try host.arrangeItems({ layout in
                        AutoArrange.arrange(layout, settings: settings, groups: groups)
                    }, forPreset: settings.selectedPresetID)
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func toggleQuickSearch() {
        let settings = ShortcutSettings.loadSearch()
        guard settings.isEnabled else { return }
        let label = UserDefaults.standard.string(forKey: "search.keyLabel") ?? settings.keyLabel
        if settingsController?.captureRegisteredShortcut(keyCode: settings.keyCode, modifiers: settings.modifiers, label: label) == true { return }
        host.hideLauncherImmediately()
        settingsController?.window?.orderOut(nil)
        if quickSearch == nil {
            quickSearch = QuickSearchController(model: searchModel, iconProvider: { [weak self] url in self?.host.icon(forItem: url) })
        }
        quickSearch?.toggle()
    }

    private func handleLauncherShortcut() {
        let settings = ShortcutSettings.load()
        if settingsController?.captureRegisteredShortcut(keyCode: settings.keyCode, modifiers: settings.modifiers, label: settings.keyLabel) == true { return }
        if host.wantsLauncherVisible { host.hideLauncher() }
        else { showLauncher() }
    }

    private func scheduleApplicationReload(_ changedItems: [URL]) {
        changedApplications.formUnion(changedItems)
        applicationReloadTask?.cancel()
        applicationReloadTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            let items = await Task.detached(priority: .utility) {
                ApplicationScanner.scan().map(\.url)
            }.value
            guard !Task.isCancelled, let self else { return }
            if let host = host as? StandaloneHost {
                host.invalidateIcons(for: changedApplications)
            }
            changedApplications.removeAll(keepingCapacity: true)
            host.reloadItems(items)
        }
    }
}

@main
@MainActor
private enum LauncheerApp {
    private static var delegate: AppDelegate?

    static func main() {
        if CommandLine.arguments.contains("--check-compatibility") {
            let implementation = LauncherImplementation.current
            do { try implementation.checkCompatibility() }
            catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
            print("Launcher startup check passed: \(implementation.rawValue) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
            return
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let coordinator = AppDelegate()
        let host = coordinator.host
        let verifyAll = CommandLine.arguments.contains("--verify-all")
        host.verifying = verifyAll || CommandLine.arguments.contains("--verify")
        host.automatedVerification = host.verifying
        let roots = host.verifying && !verifyAll
            ? [URL(fileURLWithPath: "/System/Applications")]
            : ApplicationScanner.applicationRoots()
        let scanStarted = ProcessInfo.processInfo.systemUptime
        host.items = ApplicationScanner.scan(roots: roots).map(\.url)
        NSLog("Application scan: %.1f ms; %ld apps", (ProcessInfo.processInfo.systemUptime - scanStarted) * 1000, host.items.count)
        delegate = coordinator
        application.delegate = coordinator

        let menu = NSMenu()
        let item = NSMenuItem()
        let applicationMenu = NSMenu()
        let about = NSMenuItem(title: "关于 Launcheer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = application
        applicationMenu.addItem(about)
        applicationMenu.addItem(.separator())
        let settings = NSMenuItem(title: "设置…", action: #selector(NativeHost.showSettings(_:)), keyEquivalent: ",")
        settings.target = host
        applicationMenu.addItem(settings)
        let authorizeWallpaper = NSMenuItem(title: "允许读取当前壁纸…", action: #selector(NativeHost.authorizeDesktopImage(_:)), keyEquivalent: "")
        authorizeWallpaper.target = host
        applicationMenu.addItem(authorizeWallpaper)
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "退出 Launcheer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = applicationMenu
        menu.addItem(item)
        application.mainMenu = menu
        application.run()
    }
}
