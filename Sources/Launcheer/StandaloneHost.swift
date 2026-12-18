import AppKit
import NativeLaunchpad
import QuartzCore
import Darwin

@MainActor
final class StandaloneHost: NSObject, LauncherHost, NSWindowDelegate {
    @objc dynamic var items: [URL] = []
    var verifying = false
    var automatedVerification = false
    var showOnlyOnMainScreen = true
    var iconDidLoad: ((URL) -> Void)?
    @objc dynamic private(set) var wantsLauncherVisible = false
    private var launcherWindow: NSWindow!
    var window: NSWindow { launcherWindow }
    private var view: StandaloneView!
    private var layout: NativeLayout!
    private var activePreset = "none"
    private var menuBarCover: NSWindow?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var hideTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var icons: [URL: CGImage] = [:]
    private let matchingItems: (String) -> [URL]
    private let iconQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "vip.kodify.launcheer.standalone.icons"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var iconGeneration = 0
    private var iconPixelSize = 0
    private var pendingItems: [URL]?

    init(matchingItems: @escaping (String) -> [URL]) {
        self.matchingItems = matchingItems
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            activePreset = UserDefaults.standard.string(forKey: "arrange.activePreset") ?? "none"
            if !["none", "categories", "system"].contains(activePreset) && !NativeLayout.isSavedPreset(activePreset) {
                throw NSError(domain: NSCocoaErrorDomain, code: NSValidationErrorMinimum,
                              userInfo: [NSLocalizedDescriptionKey: "保存的分类方式无效。"])
            }
            layout = try NativeLayout(apps: items, fileURL: verifying ? nil : layoutURL(for: activePreset))
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        let screen = NSScreen.screens.first!
        view = StandaloneView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.host = self
        launcherWindow = StandaloneWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .normal + 1
        window.delegate = self
        window.contentView = view
        view.setPages(layout.pages as! [NativePage], preservingPage: true)
        prepareIcons()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreen() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreen() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshBackground() }
        })
        showLauncher()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hideTask?.cancel()
        iconQueue.cancelAllOperations()
        view?.backdrop.cancelPendingUpdate()
        restoreDock()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let layout, !verifying {
            do { try layout.save() } catch { DebugLog.write("layout save failed: \(error.localizedDescription)") }
        }
        launcherWindow?.orderOut(nil)
        menuBarCover?.orderOut(nil)
    }

    func applicationDidResignActive(_ notification: Notification) {
        if !automatedVerification { hideLauncherImmediately() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard wantsLauncherVisible, let screen = window.screen else { return }
        updateMenuBarCover(screen)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        toggleLauncher()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "设置…", action: #selector(showSettings(_:)), keyEquivalent: "")
        item.target = self
        return menu
    }

    func showLauncher() {
        guard !wantsLauncherVisible, launcherWindow != nil else { return }
        hideTask?.cancel()
        hideTask = nil
        wantsLauncherVisible = true
        restoreDock()
        view.closeGroup(animated: false)
        let screen: NSScreen
        if showOnlyOnMainScreen { screen = NSScreen.screens.first! }
        else { screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main! }
        window.setFrame(screen.frame, display: false)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        if requiredIconPixelSize > iconPixelSize { prepareIcons() }
        window.ignoresMouseEvents = false
        menuBarCover?.ignoresMouseEvents = false
        let from = window.isVisible ? window.alphaValue : 0
        window.alphaValue = animationsEnabled ? from : 1
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshBackground()
        window.makeFirstResponder(view.search)
        updateMenuBarCover(screen)
        CATransaction.flush()
        if animationsEnabled {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1
            }
        }
    }

    func hideLauncher() {
        guard wantsLauncherVisible else { return }
        guard animationsEnabled else { hideLauncherImmediately(); return }
        wantsLauncherVisible = false
        view.cancelInteraction()
        window.ignoresMouseEvents = true
        menuBarCover?.ignoresMouseEvents = true
        window.makeFirstResponder(nil)
        restoreDock()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            guard let self, !wantsLauncherVisible else { return }
            hideLauncherImmediately()
        }
    }

    func hideLauncherImmediately() {
        hideTask?.cancel()
        hideTask = nil
        wantsLauncherVisible = false
        view?.cancelInteraction()
        view?.closeGroup(animated: false)
        restoreDock()
        let wasKey = launcherWindow?.isKeyWindow == true
        launcherWindow?.orderOut(nil)
        menuBarCover?.orderOut(nil)
        launcherWindow?.alphaValue = 1
        menuBarCover?.alphaValue = 1
        if wasKey { NSApp.deactivate() }
    }

    func toggleLauncher() {
        if wantsLauncherVisible { hideLauncher() } else { showLauncher() }
    }

    func invalidateIcons(for items: Set<URL>) {
        iconGeneration += 1
        iconQueue.cancelAllOperations()
        for url in items { icons.removeValue(forKey: url) }
    }

    func reloadItems(_ items: [URL]) {
        guard layout != nil else { self.items = items; return }
        if view.isDragging { pendingItems = items; return }
        view.finishGroupEditing()
        do {
            try layout.save()
            let updated = try NativeLayout(apps: items, fileURL: layout.destination)
            self.items = items
            layout = updated
            icons = icons.filter { items.contains($0.key) }
            view.closeGroup(animated: false)
            view.setPages(layout.pages as! [NativePage], preservingPage: true)
            refreshSearchResults()
            prepareIcons()
        } catch { NSAlert(error: error).runModal() }
    }

    func refreshSearchResults() {
        guard view != nil else { return }
        let query = view.search.stringValue
        guard !query.isEmpty, !["/settings", "/version", "/智能整理", "/autobuild"].contains(query) else { return }
        view.applySearchResults(matchingItems(query))
    }

    @objc func authorizeDesktopImage(_ sender: Any) {
        let panel = NSOpenPanel()
        panel.message = "选择当前桌面壁纸，允许 Launcheer 读取。"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = NSWorkspace.shared.desktopImageURL(for: window.screen ?? NSScreen.main!)?.deletingLastPathComponent()
        hideLauncherImmediately()
        if panel.runModal() == .OK, let url = panel.url {
            do { try view.backdrop.cacheAuthorizedImage(at: url) }
            catch { NSAlert(error: error).runModal() }
        }
        refreshBackground()
    }

    @objc func showSettings(_ sender: Any) {
        guard !verifying else { return }
        NSApp.sendAction(NSSelectorFromString("openSettings:"), to: NSApp.delegate, from: sender)
    }

    @objc func autoArrange(_ sender: Any) {
        guard !verifying else { return }
        NSApp.sendAction(NSSelectorFromString("buildArrangement:"), to: NSApp.delegate, from: sender)
    }

    func arrangeItems(_ changes: @escaping (NativeLayout) -> Bool, forPreset preset: String) throws {
        guard !view.isDragging else { throw busyLayoutError }
        guard ["none", "categories", "system"].contains(preset) || NativeLayout.isSavedPreset(preset) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSValidationErrorMinimum, userInfo: [NSLocalizedDescriptionKey: "智能整理模式无效。"])
        }
        view.finishGroupEditing()
        let switching = activePreset != preset
        let candidate: NativeLayout
        if switching {
            try layout.save()
            candidate = try NativeLayout(apps: orderedApps(), fileURL: verifying ? nil : layoutURL(for: preset))
        } else { candidate = layout.copy() as! NativeLayout }
        let changed = changes(candidate)
        if switching || changed {
            if !verifying { try candidate.save() }
            layout = candidate
            activePreset = preset
            if !verifying { UserDefaults.standard.set(preset, forKey: "arrange.activePreset") }
            view.closeGroup(animated: false)
            view.clearSearch()
            view.setPages(layout.pages as! [NativePage], preservingPage: true)
        }
    }

    func savedPresets() throws -> [NativeSavedPreset] {
        if verifying { return [] }
        let directory = NativeLayout.fileURL().deletingLastPathComponent()
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return [] }
        return try files.compactMap { file -> NativeSavedPreset? in
            let name = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == "json", name.hasPrefix("native-layout-saved-") else { return nil }
            let id = String(name.dropFirst("native-layout-".count))
            guard NativeLayout.isSavedPreset(id) else { return nil }
            let saved = try NativeLayout(apps: items, fileURL: file)
            return NativeSavedPreset(id: id, title: saved.title!)
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func saveCurrentLayoutAs(_ title: String) throws -> String {
        guard !verifying, !view.isDragging else { throw busyLayoutError }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSValidationErrorMinimum, userInfo: [NSLocalizedDescriptionKey: "请填写分类名称。"])
        }
        let existing = try savedPresets()
        guard !existing.contains(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError, userInfo: [NSLocalizedDescriptionKey: "已存在同名分类，请使用其他名称。"])
        }
        view.finishGroupEditing()
        let id = "saved-" + UUID().uuidString
        let destination = layoutURL(for: id)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".native-layout-\(UUID().uuidString).tmp")
        let snapshot = layout.copy(to: temporary)
        snapshot.title = title
        try snapshot.save()
        let result = temporary.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target in renamex_np(source!, target!, UInt32(RENAME_EXCL)) }
        }
        if result != 0 {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSURLErrorKey: destination])
            do { try FileManager.default.removeItem(at: temporary) }
            catch { DebugLog.write("saved layout cleanup failed: \(error.localizedDescription)") }
            throw error
        }
        return id
    }

    func refreshBackground() {
        guard view != nil, let screen = window.screen ?? NSScreen.main else { return }
        view.backdrop.update(for: screen) { [weak self] success, error in
            MainActor.assumeIsolated {
                guard let self, let screen = self.window.screen ?? NSScreen.main else { return }
                if let error = error as NSError?, error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError { return }
                if !success {
                    DebugLog.write("wallpaper unavailable: \(String(describing: error))")
                    self.view.backdrop.useBackgroundColor(for: screen)
                }
                self.updateBackgroundMaterial()
                if self.wantsLauncherVisible { self.updateMenuBarCover(screen) }
            }
        }
        updateBackgroundMaterial()
    }

    func applyAnimationSettings() {
        if !animationsEnabled, hideTask != nil { hideLauncherImmediately() }
    }

    func icon(forItem item: URL) -> NSImage {
        NSImage(cgImage: icons[item] ?? Self.placeholder, size: NSSize(width: 96, height: 96))
    }

    func handleControllerKey(_ keyCode: UInt16, pressed: Bool, repeated: Bool) {
        guard pressed, wantsLauncherVisible, NSApp.isActive, NSApp.modalWindow == nil else { return }
        view.finishGroupEditing()
        window.makeFirstResponder(view)
        view.handleKey(keyCode)
    }

    var animationsEnabled: Bool {
        !UserDefaults.standard.bool(forKey: "animations.disabled") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func image(for url: URL) -> CGImage { icons[url] ?? Self.placeholder }
    func displayName(for url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    func open(_ url: URL) {
        guard !verifying else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Task { @MainActor in NSAlert(error: error).runModal() } }
        }
        hideLauncher()
    }

    func groupDidOpen() {
        guard savedPresentationOptions == nil else { return }
        savedPresentationOptions = NSApp.presentationOptions
        NSApp.presentationOptions = NSApp.presentationOptions.subtracting(.autoHideDock).union(.hideDock)
    }

    func groupDidClose() { restoreDock() }

    func saveLayout() {
        guard !verifying else { return }
        do { try layout.save() } catch { NSAlert(error: error).runModal() }
    }

    func flatten(_ group: NativeGroup) {
        if layout.flatten(group) {
            view.closeGroup(animated: false)
            view.setPages(layout.pages as! [NativePage], preservingPage: true)
            saveLayout()
        }
    }

    func layoutDidChange() {
        view.setPages(layout.pages as! [NativePage], preservingPage: true)
        saveLayout()
    }

    func interactionDidEnd() {
        guard let pendingItems else { return }
        self.pendingItems = nil
        reloadItems(pendingItems)
    }

    var currentLayout: NativeLayout { layout }

    private var busyLayoutError: NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: [NSLocalizedDescriptionKey: "请在拖动结束后再保存或整理分类。"])
    }

    private func layoutURL(for preset: String) -> URL {
        let base = NativeLayout.fileURL()
        return preset == "none" ? base : base.deletingLastPathComponent().appendingPathComponent("native-layout-\(preset).json")
    }

    private func orderedApps() -> [URL] {
        (layout.pages as! [NativePage]).flatMap { page -> [URL] in
            page.items.flatMap { item -> [URL] in
                if let group = item as? NativeGroup { return (group.items as! [NativePage]).flatMap { $0.items as! [URL] } }
                return [item as! URL]
            }
        }
    }

    private func restoreDock() {
        if let savedPresentationOptions {
            self.savedPresentationOptions = nil
            NSApp.presentationOptions = savedPresentationOptions
        }
    }

    private func refreshScreen() {
        guard wantsLauncherVisible else { return }
        guard let screen = window.screen else { hideLauncherImmediately(); return }
        window.setFrame(screen.frame, display: false)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        if requiredIconPixelSize > iconPixelSize { prepareIcons() }
        refreshBackground()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard view != nil else { return }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        if requiredIconPixelSize > iconPixelSize { prepareIcons() }
    }

    private func updateBackgroundMaterial() {
        let defaults = UserDefaults.standard
        let translucent = (defaults.object(forKey: "background.transparencyEnabled") == nil || defaults.bool(forKey: "background.transparencyEnabled")) && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        view.layer?.backgroundColor = translucent ? NSColor.clear.cgColor : NSColor.black.cgColor
        view.backdrop.opacity = translucent ? 0.75 : 1
        menuBarCover?.contentView?.layer?.sublayers?.first?.opacity = view.backdrop.opacity
    }

    private func updateMenuBarCover(_ screen: NSScreen) {
        guard wantsLauncherVisible else { return }
        let height = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height)
        if menuBarCover == nil {
            let cover = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            cover.isReleasedWhenClosed = false
            cover.isOpaque = false
            cover.backgroundColor = .clear
            cover.hasShadow = false
            cover.animationBehavior = .none
            cover.collectionBehavior = window.collectionBehavior
            cover.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            let content = StandaloneMenuBarView(frame: NSRect(origin: .zero, size: frame.size))
            content.host = self
            content.wantsLayer = true
            cover.contentView = content
            menuBarCover = cover
        }
        menuBarCover!.setFrame(frame, display: false)
        view.layoutSubtreeIfNeeded()
        menuBarCover!.contentView!.layoutSubtreeIfNeeded()
        view.backdrop.updateMenuBarCover(menuBarCover!.contentView!.layer!)
        menuBarCover!.alphaValue = 1
        menuBarCover!.orderFrontRegardless()
    }

    private var requiredIconPixelSize: Int {
        let scale = window.screen?.backingScaleFactor ?? 2
        return max(1, min(256, Int(ceil(view.iconSize * scale))))
    }

    private func prepareIcons() {
        let pixels = max(iconPixelSize, requiredIconPixelSize)
        iconPixelSize = pixels
        iconGeneration += 1
        let generation = iconGeneration
        iconQueue.cancelAllOperations()
        let visible = view.visibleURLs
        let visibleSet = Set(visible)
        let ordered = visible + items.filter { !visibleSet.contains($0) }
        for url in ordered where (icons[url]?.width ?? 0) < pixels {
            iconQueue.addOperation { [weak self] in
                let image: CGImage? = autoreleasepool {
                    // A missing declared resource makes IconServices cache its generic icon for this process.
                    guard ApplicationScanner.iconIsReady(at: url) else { return nil }
                    let source = NSWorkspace.shared.icon(forFile: url.path)
                    var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
                    guard let original = source.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                          let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    else { return nil }
                    context.interpolationQuality = .high
                    context.draw(original, in: rect)
                    return context.makeImage()
                }
                guard let image else { return }
                Task { @MainActor [weak self] in
                    guard let self, iconGeneration == generation else { return }
                    icons[url] = image
                    view.refreshIcon(url)
                    iconDidLoad?(url)
                }
            }
        }
    }

    private static let placeholder: CGImage = {
        let size = 128
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.withAlphaComponent(0.06).cgColor)
        let path = CGPath(roundedRect: CGRect(x: 10, y: 10, width: 108, height: 108), cornerWidth: 25, cornerHeight: 25, transform: nil)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
        context.setLineWidth(2)
        context.setLineDash(phase: 0, lengths: [5, 5])
        context.addPath(path)
        context.strokePath()
        return context.makeImage()!
    }()
}

@MainActor
private final class StandaloneWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private final class StandaloneMenuBarView: NSView {
    weak var host: StandaloneHost?
    override func mouseDown(with event: NSEvent) { host?.hideLauncher() }
}
