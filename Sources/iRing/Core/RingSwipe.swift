import CoreGraphics
import Foundation

/// Reads one swipe on the open ring. Which way it sets off decides what it is for, until the fingers lift:
/// sideways picks a place to tile, up or down resizes.
public struct RingSwipe: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case wait
        /// Where to tile, as a direction from the middle of the ring with y pointing up. Zero is the middle itself.
        case aim(CGVector)
        /// Positive makes the window larger.
        case resize(CGFloat)
    }

    /// How far the fingers go before the swipe is told apart.
    public static let decisionTravel: CGFloat = 10
    /// How far a sideways swipe can lead from the middle. Shorter turns corners sooner.
    public static let reach: CGFloat = 44
    static let middle: CGFloat = 16

    private enum Purpose: Sendable { case undecided, aiming, resizing }
    private var purpose = Purpose.undecided
    private var travel = CGVector.zero

    public init() {}

    public var isResizing: Bool { purpose == .resizing }

    public mutating func moved(right: CGFloat, up: CGFloat, canAim: Bool, canResize: Bool) -> Action {
        switch purpose {
        case .undecided:
            guard canAim else {
                guard canResize else { return .wait }
                purpose = .resizing
                return .resize(Self.dominant(right: right, up: up))
            }
            travel.dx += right
            travel.dy += up
            guard hypot(travel.dx, travel.dy) >= Self.decisionTravel else { return .wait }
            if abs(travel.dx) > abs(travel.dy) {
                purpose = .aiming
                travel = CGVector(dx: travel.dx > 0 ? Self.reach : -Self.reach, dy: 0)
                return .aim(CGVector(dx: travel.dx / Self.reach, dy: 0))
            }
            purpose = .resizing
            return canResize ? .resize(travel.dy) : .wait
        case .aiming:
            travel.dx += right
            travel.dy += up
            let length = hypot(travel.dx, travel.dy)
            guard length >= Self.middle else { return .aim(.zero) }
            if length > Self.reach {
                travel.dx *= Self.reach / length
                travel.dy *= Self.reach / length
            }
            let clamped = min(length, Self.reach)
            return .aim(CGVector(dx: travel.dx / clamped, dy: travel.dy / clamped))
        case .resizing:
            return canResize ? .resize(Self.dominant(right: right, up: up)) : .wait
        }
    }

    private static func dominant(right: CGFloat, up: CGFloat) -> CGFloat {
        abs(up) >= abs(right) ? up : -right
    }
}

/// Turns raw trackpad frames into the movement of exactly three fingers.
public struct ThreeFingerTracker: Equatable, Sendable {
    /// What one trip across the trackpad counts as, close to what scrolling reports.
    static let span = CGSize(width: 900, height: 600)

    private var last: CGPoint?
    private var isNew = true

    public init() {}

    /// `points` runs from 0 to 1 across the trackpad, with y pointing up.
    public mutating func frame(_ points: [CGPoint]) -> (right: CGFloat, up: CGFloat, began: Bool)? {
        guard points.count == 3 else {
            last = nil
            if points.isEmpty { isNew = true }
            return nil
        }
        let center = CGPoint(x: points.reduce(0) { $0 + $1.x } / 3, y: points.reduce(0) { $0 + $1.y } / 3)
        defer { last = center }
        guard let last else { return nil }
        defer { isNew = false }
        return ((center.x - last.x) * Self.span.width, (center.y - last.y) * Self.span.height, isNew)
    }
}

public extension StageSettings {
    var ringResizeSwipe: RingGestureFingers {
        get { ringScrollResizeEnabled ? ringResizeFingers : .off }
        set {
            ringScrollResizeEnabled = newValue != .off
            if newValue != .off { ringResizeFingers = newValue }
        }
    }

    var usesThreeFingersOnRing: Bool { ringSplitSwipe == .three || ringResizeSwipe == .three }
}
