import CoreGraphics
import Foundation
import Testing
@testable import Launcheer

struct StandalonePagingTests {
    @Test func aPausedFingerIsNotFinishedByTheWheelDeadline() {
        var paging = StandalonePaging()
        #expect(paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 0) == nil)
        #expect(paging.scroll(deltaX: -30, phase: .changed, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 0.02) == nil)
        #expect(paging.offset == -30 && paging.isTracking)
        #expect(paging.finishWheel(width: 400, currentPage: 1, pageCount: 3) == nil)
        #expect(paging.scroll(deltaX: 0, phase: .changed, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 0.24) == nil)
        #expect(paging.offset == -30 && paging.isTracking)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 0.25) == 1)
        #expect(paging.offset == 0 && !paging.isTracking)
    }

    @Test func aFlickSettlesOnceAndIgnoresMomentum() {
        var paging = StandalonePaging()
        _ = paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 0, pageCount: 3, timestamp: 1)
        _ = paging.scroll(deltaX: -20, phase: .changed, momentum: false, width: 400, currentPage: 0, pageCount: 3, timestamp: 1.02)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 0, pageCount: 3, timestamp: 1.03) == 1)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 1.04) == nil)
        #expect(paging.scroll(deltaX: -90, phase: .none, momentum: true, width: 400, currentPage: 1, pageCount: 3, timestamp: 1.05) == nil)
        #expect(!paging.isTracking && paging.offset == 0)
    }

    @Test func slowDistanceAndAReversedNextGestureHaveIndependentOffsets() {
        var paging = StandalonePaging()
        _ = paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 1)
        _ = paging.scroll(deltaX: -100, phase: .changed, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 2)
        #expect(paging.offset == -100)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 1, pageCount: 3, timestamp: 2.3) == 2)
        _ = paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 2, pageCount: 3, timestamp: 3)
        _ = paging.scroll(deltaX: 100, phase: .changed, momentum: false, width: 400, currentPage: 2, pageCount: 3, timestamp: 4)
        #expect(paging.offset == 100)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 2, pageCount: 3, timestamp: 4.3) == 1)
    }

    @Test func cancellationAndRootBoundariesCannotTurnBeyondTheAvailablePages() {
        var paging = StandalonePaging()
        _ = paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1)
        _ = paging.scroll(deltaX: 200, phase: .changed, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1.1)
        #expect(paging.offset > 0 && paging.offset < 100)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1.2) == 0)
        _ = paging.scroll(deltaX: 0, phase: .began, momentum: false, width: 400, currentPage: 1, pageCount: 2, timestamp: 2)
        _ = paging.scroll(deltaX: -200, phase: .changed, momentum: false, width: 400, currentPage: 1, pageCount: 2, timestamp: 2.1)
        #expect(paging.offset < 0 && paging.offset > -100)
        #expect(paging.scroll(deltaX: 0, phase: .cancelled, momentum: false, width: 400, currentPage: 1, pageCount: 2, timestamp: 2.2) == 1)
        #expect(!paging.isTracking && paging.offset == 0)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 1, pageCount: 2, timestamp: 2.3) == nil)
    }

    @Test func ordinaryWheelEventsHaveTheirOwnSingleSettlement() {
        var paging = StandalonePaging()
        _ = paging.scroll(deltaX: -20, phase: .none, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1)
        _ = paging.scroll(deltaX: -30, phase: .none, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1.1)
        #expect(paging.isTracking)
        #expect(paging.finishWheel(width: 400, currentPage: 0, pageCount: 2) == 1)
        #expect(paging.finishWheel(width: 400, currentPage: 1, pageCount: 2) == nil)
    }

    @Test func phasedInputTakesOverAnUnfinishedWheelSequence() {
        var paging = StandalonePaging()
        _ = paging.scroll(deltaX: -10, phase: .none, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1)
        _ = paging.scroll(deltaX: -20, phase: .changed, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1.02)
        #expect(paging.offset == -30)
        #expect(paging.finishWheel(width: 400, currentPage: 0, pageCount: 2) == nil)
        #expect(paging.scroll(deltaX: 0, phase: .ended, momentum: false, width: 400, currentPage: 0, pageCount: 2, timestamp: 1.25) == 0)
        #expect(!paging.isTracking && paging.offset == 0)
    }

    @Test func navigationCrossesOnlyRootBoundariesAndHonorsGridEdges() {
        let root = StandalonePaging.navigate(keyCode: 124, currentPage: 0, selectedIndex: 34, pageItemCounts: [35, 3], inGroup: false)
        #expect(root.page == 1 && root.index == 0)
        let group = StandalonePaging.navigate(keyCode: 124, currentPage: 0, selectedIndex: 34, pageItemCounts: [35, 3], inGroup: true)
        #expect(group.page == 0 && group.index == 34)
        let rowEdge = StandalonePaging.navigate(keyCode: 124, currentPage: 0, selectedIndex: 6, pageItemCounts: [35], inGroup: true)
        #expect(rowEdge.page == 0 && rowEdge.index == 6)
        let below = StandalonePaging.navigate(keyCode: 125, currentPage: 0, selectedIndex: 1, pageItemCounts: [10], inGroup: true)
        #expect(below.page == 0 && below.index == 8)
        let empty = StandalonePaging.navigate(keyCode: 124, currentPage: 0, selectedIndex: nil, pageItemCounts: [0], inGroup: false)
        #expect(empty.page == 0 && empty.index == nil)
    }
}
