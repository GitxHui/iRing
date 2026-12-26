import CoreGraphics
import Foundation

/// Keeps the ring on its app while two fingers scroll, because they push the pointer around too.
public struct RingScrollLock: Equatable, Sendable {
    /// How long after the last scroll step any pointer movement still counts as part of the scroll.
    public static let settleTime: TimeInterval = 0.3
    /// How far the pointer has to go after that to count as choosing again.
    public static let releaseTravel: CGFloat = 16

    private var anchor: CGPoint?
    private var lastScroll: TimeInterval = 0

    public init() {}

    public var isLocked: Bool { anchor != nil }

    public mutating func scrolled(at pointer: CGPoint, now: TimeInterval) {
        anchor = pointer
        lastScroll = now
    }

    /// Whether a pointer movement should be ignored.
    public mutating func holds(pointer: CGPoint, now: TimeInterval) -> Bool {
        guard let anchor else { return false }
        if now - lastScroll < Self.settleTime {
            self.anchor = pointer
            return true
        }
        if hypot(pointer.x - anchor.x, pointer.y - anchor.y) < Self.releaseTravel { return true }
        self.anchor = nil
        return false
    }
}
