import CoreGraphics
import Foundation

struct StandalonePaging {
    enum Phase {
        case none, began, changed, ended, cancelled
    }

    private(set) var offset: CGFloat = 0
    private(set) var isTracking = false
    private var hasPhase = false
    private var translation: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastTimestamp: TimeInterval?
    private var lastMovement: TimeInterval = 0

    mutating func scroll(deltaX: CGFloat, phase: Phase, momentum: Bool, width: CGFloat,
                         currentPage: Int, pageCount: Int, timestamp: TimeInterval) -> Int? {
        guard !momentum, width > 0, pageCount > 0 else { return nil }
        switch phase {
        case .began:
            reset()
            isTracking = true
            hasPhase = true
        case .changed:
            isTracking = true
            hasPhase = true
        case .none:
            if hasPhase { return nil }
            isTracking = true
        case .ended, .cancelled:
            guard isTracking, hasPhase else { return nil }
        }
        if phase == .cancelled {
            reset()
            return currentPage
        }
        if deltaX != 0 {
            if let previous = lastTimestamp, timestamp > previous {
                velocity = deltaX / CGFloat(timestamp - previous)
            }
            translation += deltaX
            lastMovement = timestamp
        }
        lastTimestamp = timestamp
        let atEdge = (currentPage == 0 && translation > 0) ||
            (currentPage == pageCount - 1 && translation < 0)
        offset = atEdge ? translation * 0.32 / (1 + abs(translation) / width)
            : min(width, max(-width, translation))
        guard phase == .ended else { return nil }
        let recentVelocity = timestamp - lastMovement <= 0.12 ? velocity : 0
        let projected = translation + recentVelocity * 0.12
        let commit = abs(translation) >= width * 0.18 ||
            (abs(translation) >= 8 && abs(recentVelocity) >= width * 0.8)
        let direction = commit && projected != 0 ? (projected < 0 ? 1 : -1) : 0
        let target = min(pageCount - 1, max(0, currentPage + direction))
        reset()
        return target
    }

    mutating func finishWheel(width: CGFloat, currentPage: Int, pageCount: Int) -> Int? {
        guard isTracking, !hasPhase, width > 0, pageCount > 0 else { return nil }
        let direction = abs(translation) >= min(48, width * 0.12) ? (translation < 0 ? 1 : -1) : 0
        let target = min(pageCount - 1, max(0, currentPage + direction))
        reset()
        return target
    }

    mutating func reset() {
        offset = 0
        isTracking = false
        hasPhase = false
        translation = 0
        velocity = 0
        lastTimestamp = nil
        lastMovement = 0
    }

    static func navigate(keyCode: UInt16, currentPage: Int, selectedIndex: Int?,
                         pageItemCounts: [Int], inGroup: Bool, columns: Int = 7) -> (page: Int, index: Int?) {
        guard !pageItemCounts.isEmpty else { return (0, nil) }
        let page = min(pageItemCounts.count - 1, max(0, currentPage))
        let count = pageItemCounts[page]
        guard count > 0 else { return (page, nil) }
        guard let selectedIndex else { return (page, 0) }
        let index = min(count - 1, max(0, selectedIndex))
        switch keyCode {
        case 124:
            if index == count - 1 && !inGroup && page + 1 < pageItemCounts.count && pageItemCounts[page + 1] > 0 {
                return (page + 1, 0)
            }
            if index % columns < columns - 1 && index + 1 < count { return (page, index + 1) }
        case 123:
            if index == 0 && !inGroup && page > 0 && pageItemCounts[page - 1] > 0 {
                return (page - 1, pageItemCounts[page - 1] - 1)
            }
            if index % columns > 0 { return (page, index - 1) }
        case 126:
            if index >= columns { return (page, index - columns) }
        case 125:
            if index + columns < count { return (page, index + columns) }
        default: break
        }
        return (page, index)
    }
}
