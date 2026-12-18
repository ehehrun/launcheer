import AppKit
import NativeLaunchpad
import QuartzCore

@MainActor
final class StandaloneView: NSView, NSTextFieldDelegate {
    weak var host: StandaloneHost?
    let backdrop = NativeBackdrop()
    let search: NSTextField
    private let searchContent: StandaloneSearchContent
    private let searchGlass = NSGlassEffectView()
    private let versionLabel = NSTextField(labelWithString: "")
    private let groupTitle = NSTextField()
    private let strip = CALayer()
    private let groupShade = CALayer()
    private let groupPanel = CALayer()
    private let dots = CALayer()
    private var pageLayers: [Int: CALayer] = [:]
    private var itemLayers: [ObjectIdentifier: StandaloneItemLayer] = [:]
    private var pages: [NativePage] = []
    private var rootPages: [NativePage] = []
    private(set) var currentPage = 0
    private var selectedIndex: Int?
    private var shownGroup: NativeGroup?
    private var savedRootPage = 0
    private var savedRootSelection: Int?
    private var grid = CGRect.zero
    private var layoutBounds = CGRect.null
    private var layoutScale: CGFloat = 0
    private var screenFrame = CGRect.null
    private var visibleFrame = CGRect.zero
    private var transitionTask: Task<Void, Never>?
    private var wheelTask: Task<Void, Never>?
    private var paging = StandalonePaging()
    private var scrollOffset: CGFloat = 0
    private var gestureStartOffset: CGFloat = 0
    private var downItem: AnyObject?
    private var downPoint = CGPoint.zero
    private var dragLayer: StandaloneItemLayer?
    private var dragEdgeTask: Task<Void, Never>?
    private var dragEdgeDirection = 0
    private var dragPreviewPage: NativePage?
    private var dropGroupTask: Task<Void, Never>?
    private var dropTarget: AnyObject?
    private var dropIntoGroup = false
    private(set) var isDragging = false
    private(set) var iconSize: CGFloat = 96
    private var searchWasActive = false
    private var finishingGroupEditing = false
    private var mouseSequenceActive = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        let search = StandaloneSearchField()
        self.search = search
        searchContent = StandaloneSearchContent(search: search)
        super.init(frame: frame)
        wantsLayer = true
        layer!.isGeometryFlipped = true
        layer!.addSublayer(backdrop)
        groupShade.backgroundColor = NSColor.black.withAlphaComponent(0.36).cgColor
        groupShade.opacity = 0
        layer!.addSublayer(groupShade)
        groupPanel.backgroundColor = NSColor(white: 0.5, alpha: 0.38).cgColor
        groupPanel.cornerRadius = 32
        groupPanel.opacity = 0
        layer!.addSublayer(groupPanel)
        layer!.addSublayer(strip)
        layer!.addSublayer(dots)
        search.isEditable = true
        search.isSelectable = true
        search.placeholderString = "搜索"
        search.font = .systemFont(ofSize: 16)
        search.textColor = .white
        search.focusRingType = .none
        search.isBezeled = false
        search.isBordered = false
        search.drawsBackground = false
        search.controlSize = .regular
        search.maximumNumberOfLines = 1
        search.cell!.usesSingleLineMode = true
        search.lineBreakMode = .byClipping
        search.delegate = self
        search.setAccessibilityLabel("搜索应用")
        searchContent.clearButton.target = self
        searchContent.clearButton.action = #selector(clearSearchButton(_:))
        searchGlass.style = .regular
        searchGlass.cornerRadius = 17
        searchGlass.appearance = NSAppearance(named: .darkAqua)
        searchGlass.contentView = searchContent
        addSubview(searchGlass)
        versionLabel.font = .systemFont(ofSize: 18, weight: .medium)
        versionLabel.textColor = .white
        versionLabel.alignment = .center
        versionLabel.isHidden = true
        addSubview(versionLabel)
        groupTitle.font = .systemFont(ofSize: 26, weight: .medium)
        groupTitle.textColor = .white
        groupTitle.alignment = .center
        groupTitle.isBordered = false
        groupTitle.isBezeled = false
        groupTitle.drawsBackground = false
        groupTitle.focusRingType = .none
        groupTitle.isHidden = true
        groupTitle.delegate = self
        addSubview(groupTitle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let screen = window?.screen ?? NSScreen.main
        if let screen, screen.frame != screenFrame {
            screenFrame = screen.frame
            visibleFrame = screen.visibleFrame
        }
        let safeTop = screen?.safeAreaInsets.top ?? 0
        let dockBottom: CGFloat
        if let screen { dockBottom = max(20, visibleFrame.minY - screen.frame.minY) }
        else { dockBottom = 70 }
        let searchY = max(32, safeTop + 16)
        let searchFrame = CGRect(x: (bounds.width - 300) / 2, y: searchY, width: 300, height: 34)
        let top = max(searchY + 66, bounds.height * 0.115)
        let bottom = shownGroup == nil ? max(dockBottom + 35, 65) : 65
        var grid = CGRect(x: bounds.width * 0.075, y: top, width: bounds.width * 0.85, height: max(200, bounds.height - top - bottom))
        if shownGroup != nil {
            grid = grid.insetBy(dx: min(65, bounds.width * 0.035), dy: 25)
        }
        let scale = window?.backingScaleFactor ?? 2
        guard layoutBounds != bounds || layoutScale != scale || self.grid != grid || searchGlass.frame != searchFrame else { return }
        layoutBounds = bounds
        layoutScale = scale
        self.grid = grid
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        groupShade.frame = bounds
        searchGlass.frame = searchFrame
        searchContent.frame = searchGlass.bounds
        groupTitle.frame = CGRect(x: bounds.width * 0.2, y: searchY + 8, width: bounds.width * 0.6, height: 38)
        versionLabel.frame = CGRect(x: bounds.width * 0.15, y: searchGlass.frame.maxY + 30, width: bounds.width * 0.7, height: 30)
        iconSize = floor(min(112, grid.width / 7 * 0.58, grid.height / 5 * 0.69))
        groupPanel.frame = grid.insetBy(dx: -24, dy: -18)
        strip.frame = bounds
        strip.position = CGPoint(x: bounds.midX - CGFloat(currentPage) * bounds.width + scrollOffset, y: bounds.midY)
        for (index, pageLayer) in pageLayers {
            pageLayer.frame = bounds.offsetBy(dx: CGFloat(index) * bounds.width, dy: 0)
            positionItems(on: pageLayer)
        }
        updateDots()
        CATransaction.commit()
    }

    var visibleURLs: [URL] {
        let indices = max(0, currentPage - 1)...min(max(0, pages.count - 1), currentPage + 1)
        return indices.flatMap { index -> [URL] in
            guard pages.indices.contains(index) else { return [] }
            return pages[index].items.flatMap { item -> [URL] in
                if let url = item as? URL { return [url] }
                if let group = item as? NativeGroup { return (group.items as! [NativePage]).flatMap { $0.items as! [URL] } }
                return []
            }
        }
    }

    func setPages(_ pages: [NativePage], preservingPage: Bool) {
        rootPages = pages
        guard shownGroup == nil else {
            self.pages = shownGroup!.items as! [NativePage]
            currentPage = min(currentPage, max(0, self.pages.count - 1))
            clampSelection()
            rebuildPages()
            return
        }
        self.pages = search.stringValue == "/version" ? [] : pages
        if !preservingPage { currentPage = 0; selectedIndex = nil }
        currentPage = min(currentPage, max(0, self.pages.count - 1))
        clampSelection()
        rebuildPages()
    }

    func clearSearch() {
        search.stringValue = ""
        updateSearch()
    }

    @objc private func clearSearchButton(_ sender: NSButton) {
        clearSearch()
        window?.makeFirstResponder(search)
    }

    func applySearchResults(_ matches: [URL]) {
        let query = search.stringValue
        guard !query.isEmpty, !["/settings", "/version", "/智能整理", "/autobuild"].contains(query) else { return }
        if shownGroup != nil { closeGroup(animated: false) }
        if !searchWasActive { savedRootPage = currentPage; savedRootSelection = selectedIndex; searchWasActive = true }
        pages = stride(from: 0, to: matches.count, by: 35).map { NativePage(items: Array(matches[$0..<min($0 + 35, matches.count)])) }
        currentPage = 0
        selectedIndex = nil
        rebuildPages()
    }

    private func updateSearch() {
        let query = search.stringValue
        searchContent.clearButton.isHidden = query.isEmpty
        versionLabel.isHidden = query != "/version"
        if query == "/settings" {
            clearSearch()
            host?.showSettings(self)
            return
        }
        if query == "/智能整理" || query == "/autobuild" {
            clearSearch()
            host?.autoArrange(self)
            return
        }
        if query == "/version" {
            if shownGroup != nil { closeGroup(animated: false) }
            if !searchWasActive { savedRootPage = currentPage; savedRootSelection = selectedIndex; searchWasActive = true }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
            versionLabel.stringValue = "Launcheer \(version) (Build \(build))"
            pages = []
            currentPage = 0
            rebuildPages()
        } else if query.isEmpty {
            guard searchWasActive else { return }
            currentPage = savedRootPage
            selectedIndex = savedRootSelection
            searchWasActive = false
            pages = rootPages
            currentPage = min(currentPage, max(0, pages.count - 1))
            clampSelection()
            rebuildPages()
        } else { host?.refreshSearchResults() }
    }

    func refreshIcon(_ url: URL) {
        for layer in itemLayers.values { layer.refreshIcon(url) }
        dragLayer?.refreshIcon(url)
    }

    private func rebuildPages() {
        transitionTask?.cancel()
        wheelTask?.cancel()
        paging.reset()
        scrollOffset = 0
        gestureStartOffset = 0
        strip.removeAnimation(forKey: "paging")
        positionStrip()
        for layer in pageLayers.values { layer.removeFromSuperlayer() }
        pageLayers.removeAll()
        itemLayers.removeAll()
        preparePages()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func preparePages() {
        guard !pages.isEmpty else { updateDots(); return }
        let needed = Set(max(0, currentPage - 1)...min(pages.count - 1, currentPage + 1))
        removePages(except: needed)
        for index in needed where pageLayers[index] == nil { preparePage(index) }
        updateSelection()
        updateDots()
    }

    private func removePages(except retained: Set<Int>) {
        for index in Array(pageLayers.keys) where !retained.contains(index) {
            for item in pageLayers[index]!.sublayers ?? [] {
                if let item = item as? StandaloneItemLayer { itemLayers.removeValue(forKey: item.identity) }
            }
            pageLayers.removeValue(forKey: index)?.removeFromSuperlayer()
        }
    }

    private func preparePage(_ index: Int) {
        guard pages.indices.contains(index), pageLayers[index] == nil, let host else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let page = CALayer()
        page.frame = bounds.offsetBy(dx: CGFloat(index) * bounds.width, dy: 0)
        page.actions = ["position": NSNull(), "bounds": NSNull(), "sublayers": NSNull()]
        for item in pages[index].items {
            let node = StandaloneItemLayer(item: item as AnyObject, host: host)
            page.addSublayer(node)
            itemLayers[node.identity] = node
        }
        strip.addSublayer(page)
        pageLayers[index] = page
        positionItems(on: page)
        CATransaction.commit()
    }

    private func positionItems(on page: CALayer) {
        let cell = CGSize(width: grid.width / 7, height: grid.height / 5)
        for (index, item) in (page.sublayers ?? []).enumerated() {
            guard let item = item as? StandaloneItemLayer else { continue }
            item.frame = CGRect(x: grid.minX + CGFloat(index % 7) * cell.width, y: grid.minY + CGFloat(index / 7) * cell.height,
                                width: cell.width, height: cell.height)
            item.updateGeometry(iconSize: iconSize, scale: window?.backingScaleFactor ?? 2)
        }
    }

    private func updateDots() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let count = pages.count
        let spacing: CGFloat = 23
        dots.frame = CGRect(x: bounds.midX - CGFloat(count) * spacing / 2, y: grid.maxY + 16, width: CGFloat(count) * spacing, height: 12)
        if (dots.sublayers?.count ?? 0) != count {
            dots.sublayers = (0..<count).map { index in
                let dot = CALayer()
                dot.frame = CGRect(x: CGFloat(index) * spacing + 7, y: 1, width: 8, height: 8)
                dot.cornerRadius = 4
                return dot
            }
        }
        for (index, dot) in (dots.sublayers ?? []).enumerated() {
            dot.backgroundColor = NSColor.white.withAlphaComponent(index == currentPage ? 0.95 : 0.3).cgColor
        }
        CATransaction.commit()
    }

    private func clampSelection() {
        if let selectedIndex {
            let count = pages.indices.contains(currentPage) ? pages[currentPage].items.count : 0
            self.selectedIndex = count == 0 ? nil : min(selectedIndex, count - 1)
        }
    }

    private func updateSelection() {
        for (page, layer) in pageLayers {
            for (index, item) in (layer.sublayers ?? []).enumerated() {
                (item as? StandaloneItemLayer)?.setSelected(page == currentPage && index == selectedIndex)
            }
        }
    }

    func handleKey(_ key: UInt16) {
        switch key {
        case 53:
            if isDragging { cancelInteraction() }
            else if shownGroup != nil { closeGroup(animated: true) }
            else if !search.stringValue.isEmpty { clearSearch(); window?.makeFirstResponder(search) }
            else { host?.hideLauncher() }
        case 36, 76:
            if let selectedIndex, pages.indices.contains(currentPage), selectedIndex < pages[currentPage].items.count {
                activate(pages[currentPage].items[selectedIndex] as AnyObject)
            } else if pages.indices.contains(currentPage), let item = pages[currentPage].items.firstObject { activate(item as AnyObject) }
        case 123, 124, 125, 126:
            navigate(key)
        default: break
        }
    }

    private func navigate(_ key: UInt16) {
        let next = StandalonePaging.navigate(keyCode: key, currentPage: currentPage, selectedIndex: selectedIndex,
                                             pageItemCounts: pages.map { $0.items.count }, inGroup: shownGroup != nil)
        if next.page != currentPage { changePage(next.page, selection: next.index) }
        else { selectedIndex = next.index; updateSelection() }
    }

    override func keyDown(with event: NSEvent) {
        if [123, 124, 125, 126, 36, 76, 53].contains(event.keyCode) { handleKey(event.keyCode) }
        else if let chars = event.characters, !chars.isEmpty, event.modifierFlags.intersection([.command, .control]).isEmpty {
            window?.makeFirstResponder(search)
            search.currentEditor()?.keyDown(with: event)
        } else { super.keyDown(with: event) }
    }

    private func activate(_ item: AnyObject) {
        if let group = item as? NativeGroup { openGroup(group) }
        else if let url = item as? URL { host?.open(url) }
    }

    func openGroup(_ group: NativeGroup) {
        guard shownGroup == nil else { return }
        savedRootPage = currentPage
        savedRootSelection = selectedIndex
        shownGroup = group
        pages = group.items as! [NativePage]
        currentPage = 0
        selectedIndex = nil
        groupTitle.stringValue = group.title ?? "其他"
        groupTitle.isHidden = false
        searchGlass.isHidden = true
        groupShade.opacity = 1
        groupPanel.opacity = 1
        host?.groupDidOpen()
        rebuildPages()
        window?.makeFirstResponder(self)
        fadeGroup(visible: true)
    }

    func closeGroup(animated: Bool) {
        guard shownGroup != nil else { return }
        finishGroupEditing()
        shownGroup = nil
        pages = rootPages
        currentPage = min(savedRootPage, max(0, pages.count - 1))
        selectedIndex = savedRootSelection
        groupTitle.isHidden = true
        searchGlass.isHidden = false
        groupShade.opacity = 0
        groupPanel.opacity = 0
        host?.groupDidClose()
        rebuildPages()
        if animated { fadeGroup(visible: false) }
    }

    func finishGroupEditing() {
        guard !finishingGroupEditing, let shownGroup else { return }
        finishingGroupEditing = true
        defer { finishingGroupEditing = false }
        let title = groupTitle.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, title != shownGroup.title {
            shownGroup.title = title
            host?.saveLayout()
        }
        if let editor = groupTitle.currentEditor(), window?.firstResponder === editor {
            window?.makeFirstResponder(self)
        }
    }

    private func fadeGroup(visible: Bool) {
        guard host?.animationsEnabled == true else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = 0.18
        strip.add(animation, forKey: "groupFade")
    }

    private func changePage(_ page: Int, selection: Int? = nil) {
        guard page >= 0, page < pages.count else { settleScroll(); return }
        if isDragging {
            dropGroupTask?.cancel()
            dropTarget = nil
            dropIntoGroup = false
        }
        let previous = currentPage
        currentPage = page
        selectedIndex = selection
        scrollOffset += CGFloat(page - previous) * bounds.width
        let position = strip.presentation()?.position ?? strip.position
        let visiblePage = Int(floor((bounds.midX - position.x) / max(1, bounds.width)))
        removePages(except: Set([previous, page, visiblePage, visiblePage + 1]))
        preparePage(page)
        settleScroll()
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isDragging, !pages.isEmpty, event.momentumPhase.isEmpty else { return }
        let phase: StandalonePaging.Phase
        if event.phase.contains(.cancelled) { phase = .cancelled }
        else if event.phase.contains(.began) { phase = .began }
        else if event.phase.contains(.ended) { phase = .ended }
        else if event.phase.contains(.changed) { phase = .changed }
        else if event.phase.isEmpty { phase = .none }
        else { return }
        if phase == .began || (!paging.isTracking && (phase == .changed || phase == .none)) { beginScroll() }
        let horizontal = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
        let delta = horizontal ? event.scrollingDeltaX : (event.hasPreciseScrollingDeltas ? 0 : event.scrollingDeltaY)
        let target = paging.scroll(deltaX: delta * (event.hasPreciseScrollingDeltas ? 1 : 9), phase: phase, momentum: false,
                                   width: bounds.width, currentPage: currentPage, pageCount: pages.count, timestamp: event.timestamp)
        if let target {
            wheelTask?.cancel()
            if target != currentPage { changePage(target) } else { settleScroll() }
        } else if paging.isTracking {
            scrollOffset = gestureStartOffset + paging.offset
            positionStrip()
            if phase == .none {
                wheelTask?.cancel()
                wheelTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                    guard let self, let target = paging.finishWheel(width: bounds.width, currentPage: currentPage, pageCount: pages.count) else { return }
                    if target != currentPage { changePage(target) } else { settleScroll() }
                }
            } else { wheelTask?.cancel() }
        }
    }

    private func beginScroll() {
        mouseSequenceActive = false
        downItem = nil
        wheelTask?.cancel()
        transitionTask?.cancel()
        gestureStartOffset = (strip.presentation()?.position ?? strip.position).x - bounds.midX + CGFloat(currentPage) * bounds.width
        strip.removeAnimation(forKey: "paging")
        paging.reset()
        scrollOffset = gestureStartOffset
        positionStrip()
        preparePages()
    }

    private func positionStrip() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.position = CGPoint(x: bounds.midX - CGFloat(currentPage) * bounds.width + scrollOffset, y: bounds.midY)
        CATransaction.commit()
    }

    private func settleScroll() {
        let from = strip.presentation()?.position ?? strip.position
        paging.reset()
        gestureStartOffset = 0
        scrollOffset = 0
        let target = CGPoint(x: bounds.midX - CGFloat(currentPage) * bounds.width, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.position = target
        CATransaction.commit()
        strip.removeAnimation(forKey: "paging")
        if host?.animationsEnabled == true {
            let animation = CABasicAnimation(keyPath: "position")
            animation.fromValue = NSValue(point: from)
            animation.toValue = NSValue(point: target)
            animation.duration = 0.26
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            strip.add(animation, forKey: "paging")
        }
        updateSelection()
        updateDots()
        transitionTask?.cancel()
        transitionTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            self?.preparePages()
        }
    }

    private func hitItem(at point: CGPoint) -> StandaloneItemLayer? {
        guard let page = pageLayers[currentPage] else { return nil }
        let local = CGPoint(x: point.x, y: point.y)
        return page.sublayers?.compactMap { $0 as? StandaloneItemLayer }.first { $0.hitRect.contains(local) }
    }

    private var pagingInMotion: Bool {
        paging.isTracking || strip.animation(forKey: "paging") != nil || abs(scrollOffset) > 0.5
    }

    override func mouseDown(with event: NSEvent) {
        mouseSequenceActive = false
        downItem = nil
        guard !pagingInMotion else { return }
        mouseSequenceActive = true
        let point = convert(event.locationInWindow, from: nil)
        finishGroupEditing()
        window?.makeFirstResponder(self)
        if let item = hitItem(at: point) {
            downItem = item.item
            downPoint = point
            selectedIndex = pageLayers[currentPage]?.sublayers?.firstIndex(of: item)
            updateSelection()
        } else {
            downItem = nil
            downPoint = point
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mouseSequenceActive, let downItem, search.stringValue.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !isDragging && hypot(point.x - downPoint.x, point.y - downPoint.y) > 7 {
            isDragging = true
            guard let host else { return }
            let node = StandaloneItemLayer(item: downItem, host: host)
            node.frame = CGRect(x: point.x - iconSize / 2, y: point.y - iconSize / 2, width: iconSize, height: iconSize + 30)
            node.updateGeometry(iconSize: iconSize, scale: window?.backingScaleFactor ?? 2)
            node.opacity = 0.85
            layer!.addSublayer(node)
            dragLayer = node
            itemLayers[ObjectIdentifier(downItem)]?.opacity = 0.25
        }
        guard isDragging else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dragLayer?.position = CGPoint(x: point.x, y: point.y + 15)
        CATransaction.commit()
        let target = hitItem(at: point)?.item
        if target !== dropTarget {
            dropGroupTask?.cancel()
            dropTarget = target
            dropIntoGroup = false
            updateSelection()
            if let target, target !== downItem {
                dropGroupTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                    guard let self else { return }
                    dropIntoGroup = true
                    itemLayers[ObjectIdentifier(target)]?.setSelected(true)
                    if let group = target as? NativeGroup, downItem is URL {
                        dropTarget = nil
                        dropIntoGroup = false
                        openGroup(group)
                    }
                }
            }
        }
        updateDragEdge(point)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseSequenceActive else { return }
        mouseSequenceActive = false
        guard !pagingInMotion else { cancelInteraction(); return }
        let point = convert(event.locationInWindow, from: nil)
        let item = downItem
        if isDragging {
            completeDrop(at: point)
            cancelInteraction()
        } else {
            downItem = nil
            if let item, hitItem(at: point)?.item === item { activate(item) }
            else if item == nil && hypot(point.x - downPoint.x, point.y - downPoint.y) < 5 {
                if let page = dots.sublayers?.firstIndex(where: { $0.frame.offsetBy(dx: dots.frame.minX, dy: dots.frame.minY).insetBy(dx: -6, dy: -6).contains(point) }) { changePage(page) }
                else if shownGroup != nil { closeGroup(animated: true) }
                else { host?.hideLauncher() }
            }
        }
    }

    func cancelInteraction() {
        mouseSequenceActive = false
        let wasDragging = isDragging
        wheelTask?.cancel()
        transitionTask?.cancel()
        dragEdgeTask?.cancel()
        dragEdgeTask = nil
        dragEdgeDirection = 0
        dropGroupTask?.cancel()
        if let dragPreviewPage, dragPreviewPage.items.count == 0 {
            pages.removeAll { $0 === dragPreviewPage }
            currentPage = min(currentPage, max(0, pages.count - 1))
            preparePages()
        }
        dragPreviewPage = nil
        paging.reset()
        scrollOffset = 0
        gestureStartOffset = 0
        strip.removeAnimation(forKey: "paging")
        positionStrip()
        dragLayer?.removeFromSuperlayer()
        dragLayer = nil
        downItem = nil
        isDragging = false
        dropTarget = nil
        dropIntoGroup = false
        for item in itemLayers.values { item.opacity = 1 }
        updateSelection()
        if wasDragging { host?.interactionDidEnd() }
    }

    private func updateDragEdge(_ point: CGPoint) {
        let leavingGroup = shownGroup != nil && !groupPanel.frame.insetBy(dx: -12, dy: -12).contains(point)
        let direction = leavingGroup ? 2 : (point.x < 32 ? -1 : (point.x > bounds.width - 32 ? 1 : 0))
        guard direction != dragEdgeDirection else { return }
        dragEdgeTask?.cancel()
        dragEdgeTask = nil
        dragEdgeDirection = direction
        guard direction != 0 else { return }
        dragEdgeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard let self, isDragging else { return }
            if direction == 2 {
                dropGroupTask?.cancel()
                dropTarget = nil
                dropIntoGroup = false
                closeGroup(animated: true)
            } else if currentPage + direction >= 0, currentPage + direction < pages.count {
                changePage(currentPage + direction)
            } else if direction > 0, pages.last?.items.count ?? 0 > 0 {
                let page = NativePage(items: [])
                dragPreviewPage = page
                pages.append(page)
                changePage(pages.count - 1)
            }
            dragEdgeTask = nil
            dragEdgeDirection = 0
        }
    }

    private func completeDrop(at point: CGPoint) {
        guard let host, let downItem, pages.indices.contains(currentPage) else { return }
        // Layout mutation is kept separate from the view's temporary drag layer.
        let page = pages[currentPage]
        let allPages = (host.currentLayout.pages as! [NativePage]).flatMap { page in
            [page] + page.items.compactMap { $0 as? NativeGroup }.flatMap { $0.items as! [NativePage] }
        }
        guard let source = allPages.first(where: { $0.items.contains(downItem) }) else { return }
        let container = shownGroup?.items ?? host.currentLayout.pages
        if page === dragPreviewPage { container.add(page) }
        let index = min(page.items.count, max(0, Int((point.y - grid.minY) / (grid.height / 5)) * 7 + Int((point.x - grid.minX) / (grid.width / 7))))
        if dropIntoGroup, let target = dropTarget, hitItem(at: point)?.item === target,
           target !== downItem, let url = downItem as? URL, shownGroup == nil {
            if let group = target as? NativeGroup {
                source.items.remove(downItem)
                let last = group.items.lastObject as! NativePage
                if last.items.count < 35 { last.items.add(url) }
                else { group.items.add(NativePage(items: [url])) }
            } else if let other = target as? URL, let targetIndex = page.items.index(of: other).validIndex {
                source.items.remove(downItem)
                let replacementIndex = page.items.index(of: other)
                guard replacementIndex != NSNotFound else { return }
                page.items.remove(other)
                let group = NativeGroup(id: "folder-" + UUID().uuidString, title: "其他", pages: [NativePage(items: [other, url])])
                page.items.insert(group, at: min(targetIndex, replacementIndex))
            }
        } else {
            source.items.remove(downItem)
            page.items.insert(downItem, at: min(index, page.items.count))
            compactOverflow(startingAt: currentPage)
        }
        removeEmptyContainers()
        if let index = container.index(of: page).validIndex { currentPage = index }
        host.layoutDidChange()
    }

    private func removeEmptyContainers() {
        let root = host!.currentLayout.pages
        for page in root as! [NativePage] {
            for group in page.items.compactMap({ $0 as? NativeGroup }) {
                for index in stride(from: group.items.count - 1, through: 0, by: -1) where (group.items[index] as! NativePage).items.count == 0 {
                    group.items.removeObject(at: index)
                }
                if group.items.count == 0 { page.items.remove(group) }
            }
        }
        for index in stride(from: root.count - 1, through: 0, by: -1) where (root[index] as! NativePage).items.count == 0 && root.count > 1 {
            root.removeObject(at: index)
        }
    }

    private func compactOverflow(startingAt index: Int) {
        let container = shownGroup?.items ?? host!.currentLayout.pages
        var index = index
        while index < container.count {
            let page = container[index] as! NativePage
            if page.items.count > 35 {
                if index + 1 == container.count { container.add(NativePage(items: [])) }
                let next = container[index + 1] as! NativePage
                while page.items.count > 35 {
                    let item = page.items.lastObject!
                    page.items.removeLastObject()
                    next.items.insert(item, at: 0)
                }
            }
            index += 1
        }
        if container.count > 1 {
            for index in stride(from: container.count - 1, through: 0, by: -1) where (container[index] as! NativePage).items.count == 0 && container.count > 1 {
                container.removeObject(at: index)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !pagingInMotion, let item = hitItem(at: convert(event.locationInWindow, from: nil))?.item else { return nil }
        let menu = NSMenu()
        if let group = item as? NativeGroup {
            let flatten = menu.addItem(withTitle: "平铺", action: #selector(flattenGroup(_:)), keyEquivalent: "")
            flatten.target = self
            flatten.representedObject = group
        } else if let url = item as? URL {
            let reveal = menu.addItem(withTitle: "在 Finder 中显示", action: #selector(revealItem(_:)), keyEquivalent: "")
            reveal.target = self
            reveal.representedObject = url
        }
        return menu
    }

    @objc private func flattenGroup(_ sender: NSMenuItem) { host?.flatten(sender.representedObject as! NativeGroup) }
    @objc private func revealItem(_ sender: NSMenuItem) {
        host?.hideLauncherImmediately()
        NSWorkspace.shared.activateFileViewerSelecting([sender.representedObject as! URL])
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as AnyObject? === search { updateSearch() }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as AnyObject? === groupTitle { finishGroupEditing() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === groupTitle && (commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.cancelOperation(_:))) {
            finishGroupEditing()
            return true
        }
        guard control === search, !textView.hasMarkedText() else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { handleKey(36); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { handleKey(53); return true }
        let keys: [Selector: UInt16] = [#selector(NSResponder.moveUp(_:)): 126, #selector(NSResponder.moveDown(_:)): 125]
        if let key = keys[commandSelector] { window?.makeFirstResponder(self); handleKey(key); return true }
        return false
    }
}

@MainActor
private final class StandaloneSearchField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let editor = currentEditor() as? NSTextView { editor.insertionPointColor = .white }
        return accepted
    }
}

@MainActor
private final class StandaloneSearchContent: NSView {
    private let search: NSTextField
    let clearButton = NSButton()

    init(search: NSTextField) {
        self.search = search
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索")!)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清空搜索")
        clearButton.imageScaling = .scaleProportionallyDown
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.isBordered = false
        clearButton.refusesFirstResponder = true
        clearButton.isHidden = true
        clearButton.setAccessibilityLabel("清空搜索")
        for view in [icon, search, clearButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            search.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -8),
            search.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 20),
            clearButton.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(search)
    }
}

@MainActor
private final class StandaloneItemLayer: CALayer {
    nonisolated(unsafe) let item: AnyObject
    let identity: ObjectIdentifier
    private weak var host: StandaloneHost?
    private let icon = CALayer()
    private let title = CATextLayer()
    private let outline = CALayer()
    private var previews: [(URL, CALayer)] = []
    private var iconSize: CGFloat = 96
    var hitRect: CGRect { CGRect(x: frame.midX - iconSize * 0.6, y: frame.minY, width: iconSize * 1.2, height: iconSize + 33) }

    init(item: AnyObject, host: StandaloneHost) {
        self.item = item
        self.identity = ObjectIdentifier(item)
        self.host = host
        super.init()
        actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
        outline.cornerRadius = 18
        outline.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        outline.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        outline.borderWidth = 2
        outline.isHidden = true
        addSublayer(outline)
        addSublayer(icon)
        title.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        title.fontSize = 15
        title.foregroundColor = NSColor.white.cgColor
        title.alignmentMode = .center
        title.truncationMode = .end
        title.shadowColor = NSColor.black.cgColor
        title.shadowOpacity = 0.25
        title.shadowRadius = 2
        title.shadowOffset = CGSize(width: 0, height: 1)
        addSublayer(title)
        if let group = item as? NativeGroup {
            icon.backgroundColor = NSColor(white: 0.75, alpha: 0.65).cgColor
            title.string = group.title ?? "其他"
            for url in (group.items as! [NativePage]).flatMap({ $0.items as! [URL] }).prefix(9) {
                let image = CALayer()
                image.contents = host.image(for: url)
                image.contentsGravity = .resizeAspect
                icon.addSublayer(image)
                previews.append((url, image))
            }
        } else if let url = item as? URL {
            icon.contents = host.image(for: url)
            icon.contentsGravity = .resizeAspect
            title.string = host.displayName(for: url)
        }
    }

    override init(layer: Any) {
        let other = layer as! StandaloneItemLayer
        item = other.item
        identity = other.identity
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateGeometry(iconSize: CGFloat, scale: CGFloat) {
        self.iconSize = iconSize
        icon.frame = CGRect(x: (bounds.width - iconSize) / 2, y: 2, width: iconSize, height: iconSize)
        icon.contentsScale = scale
        icon.cornerRadius = iconSize * 0.22
        title.frame = CGRect(x: 4, y: iconSize + 9, width: max(0, bounds.width - 8), height: 25)
        title.contentsScale = scale
        title.fontSize = min(16, max(12, iconSize * 0.16))
        outline.frame = CGRect(x: icon.frame.minX - 10, y: icon.frame.minY - 8, width: iconSize + 20, height: iconSize + 44)
        for (index, pair) in previews.enumerated() {
            let size = iconSize * 0.215
            let gap = iconSize * 0.075
            pair.1.frame = CGRect(x: gap + CGFloat(index % 3) * (size + gap), y: gap + CGFloat(index / 3) * (size + gap), width: size, height: size)
            pair.1.contentsScale = scale
        }
    }

    func setSelected(_ selected: Bool) { outline.isHidden = !selected }

    func refreshIcon(_ url: URL) {
        guard let host else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let item = item as? URL, item == url { icon.contents = host.image(for: url) }
        for (item, layer) in previews where item == url { layer.contents = host.image(for: url) }
        CATransaction.commit()
    }
}

private extension Int {
    var validIndex: Int? { self == NSNotFound ? nil : self }
}
