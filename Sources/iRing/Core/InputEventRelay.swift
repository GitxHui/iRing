import CoreGraphics
import Foundation

package extension CGEventType {
    /// What the Dock reads to change desktops or open Mission Control. CoreGraphics has no name for it.
    static let systemSwipe = CGEventType(rawValue: 30)!
}

package enum TapRoute: Sendable {
    case ignore, observe, consume, decide
    /// Like `decide`, for rare events where a slow answer is better than none.
    case decidePatiently

    var decisionBudget: DispatchTimeInterval? {
        switch self {
        case .decide: return .milliseconds(4)
        case .decidePatiently: return .milliseconds(40)
        case .ignore, .observe, .consume: return nil
        }
    }
}

/// For events that could belong to either iRing or the foreground app. Reserve
/// the event before performing a command, never after an expired decision.
package final class TapDecision: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let deadline: DispatchTime
    private var result: Bool?

    init(budget: DispatchTimeInterval) {
        deadline = .now() + budget
    }

    @discardableResult
    package func resolve(_ consume: Bool) -> Bool {
        lock.withLock {
            if let result { return result }
            let accepted = consume && DispatchTime.now() < deadline
            result = accepted
            ready.signal()
            return accepted
        }
    }

    var expired: Bool { DispatchTime.now() >= deadline }

    func waitForDecision() -> Bool? {
        _ = ready.wait(timeout: deadline)
        return lock.withLock {
            if let result { return result }
            result = false
            return nil
        }
    }
}

/// One producer (the tap thread), one consumer (the main actor). The lock
/// protects only bookkeeping. Never run application code while holding it.
package final class TapRelay: @unchecked Sendable {
    package typealias Handler = @MainActor (CGEventType, CGEvent, TapDecision?) -> Bool
    private final class Pending {
        let type: CGEventType
        var event: CGEvent
        let enqueued = DispatchTime.now()
        init(_ type: CGEventType, _ event: CGEvent) {
            self.type = type
            self.event = event
        }
    }

    private let lock = NSLock()
    private var tail: Pending?
    private var count = 0
    private var suspended = false
    private var invalidated = false
    // Tap-thread only. Match the release to the actual disposition of its press.
    private var leftCaptured = false
    private var rightCaptured = false
    private let handler: Handler
    private let reset: @MainActor () -> Void
    private let route: @Sendable (CGEventType, CGEvent) -> TapRoute

    package init(route: @escaping @Sendable (CGEventType, CGEvent) -> TapRoute,
                 reset: @escaping @MainActor () -> Void, handler: @escaping Handler) {
        self.route = route
        self.reset = reset
        self.handler = handler
    }

    package func invalidate() {
        lock.withLock { invalidated = true }
    }

    private func suspendUntilReset() {
        guard !suspended else { return }
        suspended = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.lock.withLock({ self.invalidated }) else { return }
            self.reset()
            self.lock.withLock { self.suspended = false }
        }
    }

    package func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let consumed = deliver(type, event)
        if type == .rightMouseDragged && rightCaptured { return true }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            leftCaptured = false
            rightCaptured = false
        case .leftMouseDown: leftCaptured = consumed
        case .rightMouseDown: rightCaptured = consumed
        case .leftMouseUp:
            defer { leftCaptured = false }
            return leftCaptured
        case .rightMouseUp:
            defer { rightCaptured = false }
            return rightCaptured
        default: break
        }
        return consumed
    }

    private func deliver(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        if disabled {
            lock.withLock { suspended = true }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.lock.withLock({ self.invalidated }) else { return }
                _ = self.handler(type, event, nil)
                self.lock.withLock { self.suspended = false }
            }
            return false
        }

        let route = route(type, event)
        guard route != .ignore, let copy = event.copy() else { return false }
        let motion = type == .mouseMoved || type == .leftMouseDragged || type == .otherMouseDragged || type == .rightMouseDragged
        // A late position or scroll step is still true. Only a late press or key can leave a gesture stuck.
        let survivesDelay = motion || type == .scrollWheel || type == .systemSwipe
        var coalesced = false
        let pending: Pending? = lock.withLock {
            guard !invalidated, !suspended else { return nil }
            // A button or key event seals the last position in front of it.
            if motion, route.decisionBudget == nil, let tail, tail.type == type,
               type != .otherMouseDragged || tail.event.getIntegerValueField(.mouseEventButtonNumber) == copy.getIntegerValueField(.mouseEventButtonNumber) {
                coalesced = true
                tail.event = copy
                return nil
            }
            guard count < 64 else {
                if survivesDelay { coalesced = true } else { suspendUntilReset() }
                return nil
            }
            let pending = Pending(type, copy)
            tail = pending
            count += 1
            return pending
        }
        guard let pending else { return coalesced && route == .consume }
        let decision = route.decisionBudget.map(TapDecision.init(budget:))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let canDeliver = self.lock.withLock {
                self.count -= 1
                if self.tail === pending { self.tail = nil }
                guard !self.invalidated, !self.suspended else { return false }
                guard survivesDelay || DispatchTime.now() < pending.enqueued + .milliseconds(120) else {
                    self.suspendUntilReset()
                    return false
                }
                return true
            }
            guard canDeliver, decision?.expired != true else {
                decision?.resolve(false)
                return
            }
            let consumed = self.handler(type, pending.event, decision)
            decision?.resolve(consumed)
        }
        guard let decision else { return route == .consume }
        if let result = decision.waitForDecision() { return result }
        lock.withLock { suspendUntilReset() }
        return false
    }
}
