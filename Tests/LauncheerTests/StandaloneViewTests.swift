import AppKit
import NativeLaunchpad
import QuartzCore
import Testing
@testable import Launcheer

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LAUNCHEER_UI_TESTS"] == "1"))
@MainActor
struct StandaloneViewTests {
    @Test func clearingSearchRestoresThePageBeforeTheFirstQuery() {
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        let urls = apps(3)
        view.setPages(urls.map { NativePage(items: [$0]) }, preservingPage: false)
        view.handleKey(124)
        view.handleKey(124)
        #expect(view.currentPage == 1)

        changeSearch("first", in: view)
        view.applySearchResults([urls[0]])
        #expect(view.currentPage == 0 && view.visibleURLs == [urls[0]])
        changeSearch("second", in: view)
        view.applySearchResults([urls[2]])
        #expect(view.visibleURLs == [urls[2]])
        changeSearch("", in: view)

        #expect(view.currentPage == 1)
        #expect(view.visibleURLs == urls)
        #expect(view.window == nil)
    }

    @Test func clearingVersionRestoresTheOriginalPage() {
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        let urls = apps(3)
        view.setPages(urls.map { NativePage(items: [$0]) }, preservingPage: false)
        for _ in 0..<3 { view.handleKey(124) }
        #expect(view.currentPage == 2)

        changeSearch("/version", in: view)
        #expect(view.visibleURLs.isEmpty)
        changeSearch("", in: view)

        #expect(view.currentPage == 2)
        #expect(view.visibleURLs == Array(urls[1...2]))
        #expect(view.window == nil)
    }

    @Test func anOrdinarySlashQueryUsesTheProvidedMatches() {
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        let urls = apps(3)
        view.setPages(urls.map { NativePage(items: [$0]) }, preservingPage: false)

        changeSearch("/Applications", in: view)
        view.applySearchResults([urls[1]])

        #expect(view.visibleURLs == [urls[1]])
        changeSearch("", in: view)
        #expect(view.visibleURLs == Array(urls[0...1]))
        #expect(view.window == nil)
    }

    @Test func openingAGroupAndCancellingInteractionPreserveTheRootPage() {
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        let urls = apps(3)
        let group = NativeGroup(id: "folder-view-test", title: "测试", pages: [NativePage(items: [urls[2]])])
        view.setPages([NativePage(items: [urls[0]]), NativePage(items: [group])], preservingPage: false)
        view.handleKey(124)
        view.handleKey(124)
        #expect(view.currentPage == 1)

        view.openGroup(group)
        #expect(view.currentPage == 0 && view.visibleURLs == [urls[2]])
        view.closeGroup(animated: false)
        view.cancelInteraction()

        #expect(view.currentPage == 1)
        #expect(view.window == nil)
    }

    @Test func placeholdersExistBeforeIconLoadingAndOnlyTheBackgroundBecomesTranslucent() throws {
        let host = StandaloneHost(matchingItems: { _ in [] })
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        view.host = host
        let urls = apps(3)
        view.setPages([NativePage(items: urls)], preservingPage: false)
        view.backdrop.opacity = 0.75

        for url in urls {
            let item = try #require(itemLayer(named: url.deletingPathExtension().lastPathComponent, in: view.layer!))
            let icon = try #require(item.sublayers?.first { $0.contents != nil })
            let contents = try #require(icon.contents)
            try #require(CFGetTypeID(contents as CFTypeRef) == CGImage.typeID)
            let image = contents as! CGImage
            #expect(image.width > 0 && image.height > 0)
            #expect(icon.opacity == 1 && item.opacity == 1)
        }
        #expect(view.backdrop.opacity == 0.75)
        #expect(view.layer!.opacity == 1)
        #expect(view.window == nil)
        withExtendedLifetime(host) {}
    }

    @Test func unchangedLayoutAndEmptyQueryPreservePreparedPageLayers() throws {
        let host = StandaloneHost(matchingItems: { _ in [] })
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        view.host = host
        let urls = apps(3)
        view.setPages(urls.map { NativePage(items: [$0]) }, preservingPage: false)
        let item = try #require(itemLayer(named: "App0", in: view.layer!))
        let page = try #require(item.superlayer)
        let strip = try #require(page.superlayer)
        let preparedPages = try #require(strip.sublayers)
        let dots = try #require(view.layer!.sublayers?.first { layer in
            guard let children = layer.sublayers, children.count == 3 else { return false }
            return children.allSatisfy { $0.bounds.size == CGSize(width: 8, height: 8) && $0.cornerRadius == 4 }
        })
        let dotLayers = try #require(dots.sublayers)
        let stripPosition = strip.position

        for _ in 0..<3 {
            changeSearch("", in: view)
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }

        #expect(itemLayer(named: "App0", in: view.layer!) === item)
        #expect(item.superlayer === page && page.superlayer === strip)
        #expect(strip.sublayers?.map(ObjectIdentifier.init) == preparedPages.map(ObjectIdentifier.init))
        #expect(dots.superlayer === view.layer)
        #expect(dots.sublayers?.map(ObjectIdentifier.init) == dotLayers.map(ObjectIdentifier.init))
        #expect(strip.position == stripPosition && view.currentPage == 0)
        #expect(view.window == nil)
        withExtendedLifetime(host) {}
    }

    @Test func rightClickHitsTheIconAndTitleButLeavesTheCellGapBlank() throws {
        let host = StandaloneHost(matchingItems: { _ in [] })
        let view = StandaloneView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
        view.host = host
        let url = apps(1)[0]
        view.setPages([NativePage(items: [url])], preservingPage: false)
        let item = try #require(itemLayer(named: url.deletingPathExtension().lastPathComponent, in: view.layer!))
        let iconPoint = CGPoint(x: item.frame.midX, y: item.frame.minY + view.iconSize / 2)
        let titlePoint = CGPoint(x: item.frame.midX, y: item.frame.minY + view.iconSize + 18)
        let gapPoint = CGPoint(x: item.frame.maxX - 1, y: item.frame.minY + view.iconSize / 2)

        for point in [iconPoint, titlePoint] {
            let menu = try #require(view.menu(for: rightClick(at: point, in: view)))
            #expect(menu.items.map(\.title) == ["在 Finder 中显示"])
            #expect(menu.items.first?.representedObject as? URL == url)
        }
        #expect(view.menu(for: rightClick(at: gapPoint, in: view)) == nil)
        #expect(view.window == nil)
        withExtendedLifetime(host) {}
    }

    private func apps(_ count: Int) -> [URL] {
        (0..<count).map { URL(fileURLWithPath: "/nonexistent-launcheer-view-tests/App\($0).app") }
    }

    private func changeSearch(_ query: String, in view: StandaloneView) {
        view.search.stringValue = query
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.search))
    }

    private func itemLayer(named name: String, in layer: CALayer) -> CALayer? {
        if layer.sublayers?.contains(where: { ($0 as? CATextLayer)?.string as? String == name }) == true { return layer }
        for child in layer.sublayers ?? [] {
            if let item = itemLayer(named: name, in: child) { return item }
        }
        return nil
    }

    private func rightClick(at point: CGPoint, in view: StandaloneView) -> NSEvent {
        NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
}
