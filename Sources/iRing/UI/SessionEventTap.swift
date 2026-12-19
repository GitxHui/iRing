import CoreGraphics
import Foundation
import iRingCore

/// A port can be invalidated before the new thread enters its run loop.
/// Queue the stop on that loop so even a stop during startup is observed.
private final class TapWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var loop: CFRunLoop?
    private var stopped = false
    private let source: CFRunLoopSource
    let relay: TapRelay

    init(source: CFRunLoopSource, relay: TapRelay) {
        self.source = source
        self.relay = relay
    }

    func run() {
        let current = CFRunLoopGetCurrent()!
        let start = lock.withLock {
            guard !stopped else { return false }
            loop = current
            return true
        }
        guard start else { return }
        CFRunLoopAddSource(current, source, .defaultMode)
        if CFRunLoopSourceIsValid(source) { CFRunLoopRun() }
        CFRunLoopRemoveSource(current, source, .defaultMode)
        lock.withLock { loop = nil }
    }

    func stop() {
        relay.invalidate()
        let current = lock.withLock {
            stopped = true
            return loop
        }
        if let current {
            CFRunLoopPerformBlock(current, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(current)
        }
    }
}

@MainActor
final class SessionEventTap {
    private(set) var port: CFMachPort?
    private var worker: TapWorker?
    private var lastRetry: TimeInterval?
    private var retryPending = false

    deinit {
        worker?.stop()
        if let port { CFMachPortInvalidate(port) }
    }

    func install(mask: CGEventMask,
                 route: @escaping @Sendable (CGEventType, CGEvent) -> TapRoute,
                 reset: @escaping @MainActor () -> Void,
                 handler: @escaping @MainActor (CGEventType, CGEvent, TapDecision?) -> Bool) -> Bool {
        let relay = TapRelay(route: route, reset: reset, handler: handler)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return .passUnretained(event) }
                let relay = Unmanaged<TapRelay>.fromOpaque(refcon).takeUnretainedValue()
                return relay.receive(type, event) ? nil : .passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(relay).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }

        self.port = tap
        let worker = TapWorker(source: source, relay: relay)
        self.worker = worker
        // The thread retains the callback context until the last callback has returned.
        let thread = Thread { worker.run() }
        thread.name = "iRing input"
        thread.qualityOfService = .userInteractive
        thread.start()
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func invalidate() {
        worker?.stop()
        if let port { CFMachPortInvalidate(port) }
        worker = nil
        port = nil
        retryPending = false
        lastRetry = nil
    }

    func disabled(_ reason: CGEventType, coordinator: StageCoordinator, setActive: @escaping (Bool) -> Void) {
        guard let tap = port else { return }
        setActive(false)
        // Respect user disables. A slow callback gets one delayed retry, never a tight loop.
        guard reason == .tapDisabledByTimeout, !retryPending,
              lastRetry.map({ ProcessInfo.processInfo.systemUptime - $0 >= 10 }) ?? true
        else {
            retryPending = false
            return
        }
        retryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.port === tap, self.retryPending else { return }
            self.retryPending = false
            coordinator.refreshAccessibilityTrust()
            guard coordinator.isAccessibilityTrusted, self.port === tap, CFMachPortIsValid(tap) else { return }
            self.lastRetry = ProcessInfo.processInfo.systemUptime
            CGEvent.tapEnable(tap: tap, enable: true)
            setActive(CGEvent.tapIsEnabled(tap: tap))
        }
    }
}
