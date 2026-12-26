import CoreGraphics
import Foundation

/// Decides when the quit key belongs to the edge Dock.
///
/// That Dock is always there, so a pointer left lying on it must never turn typing into quitting.
/// The key counts only while the pointer is actively pointing, and stops at the first click or other key.
public struct EdgeDockQuitKey: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let bundleID: String
        public let windowID: String?

        public init(bundleID: String, windowID: String?) {
            self.bundleID = bundleID
            self.windowID = windowID
        }
    }

    /// How long pointing lasts after the pointer stops.
    public static let attention: TimeInterval = 2.5

    private var target: Target?
    private var pointer: CGPoint?
    private var movedAt: TimeInterval = -.infinity
    private var isInterrupted = false

    public init() {}

    public mutating func update(target: Target?, pointer: CGPoint, now: TimeInterval) {
        if target != self.target {
            self.target = target
            isInterrupted = false
        }
        if self.pointer != pointer {
            self.pointer = pointer
            movedAt = now
        }
    }

    public mutating func interrupt() { isInterrupted = true }

    public func armedTarget(now: TimeInterval) -> Target? {
        !isInterrupted && now - movedAt < Self.attention ? target : nil
    }
}
