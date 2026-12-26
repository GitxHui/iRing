import CoreGraphics
import Foundation
import iRingCore

/// Follows three fingers on the trackpad. macOS hands apps two-finger scrolling only, so this reads the
/// trackpad itself, and only while the ring is open and set to use three fingers.
final class ThreeFingerReader: @unchecked Sendable {
    static let shared = ThreeFingerReader()

    /// Right and up in points, and whether the fingers have just come down.
    @MainActor var onMove: ((CGFloat, CGFloat, Bool) -> Void)?

    private typealias Frame = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Listen = @convention(c) (UnsafeMutableRawPointer, Frame) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Int32

    private struct API {
        let create: CreateList, listen: Listen, unlisten: Listen, start: Start, stop: Stop

        init?() {
            let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
            guard let library = dlopen(path, RTLD_LAZY),
                  let create = dlsym(library, "MTDeviceCreateList"),
                  let listen = dlsym(library, "MTRegisterContactFrameCallback"),
                  let unlisten = dlsym(library, "MTUnregisterContactFrameCallback"),
                  let start = dlsym(library, "MTDeviceStart"),
                  let stop = dlsym(library, "MTDeviceStop")
            else { return nil }
            self.create = unsafeBitCast(create, to: CreateList.self)
            self.listen = unsafeBitCast(listen, to: Listen.self)
            self.unlisten = unsafeBitCast(unlisten, to: Listen.self)
            self.start = unsafeBitCast(start, to: Start.self)
            self.stop = unsafeBitCast(stop, to: Stop.self)
        }
    }

    @MainActor private lazy var api = API()
    /// Kept between uses: a last frame may still be on its way when the ring closes.
    @MainActor private var devices: CFArray?
    @MainActor private var isRunning = false

    private let lock = NSLock()
    private var tracker = ThreeFingerTracker()
    private var fingers = 0
    private var pending: (right: CGFloat, up: CGFloat, began: Bool)?

    var hasThreeFingersDown: Bool { lock.withLock { fingers >= 3 } }

    @MainActor func setRunning(_ run: Bool) {
        guard run != isRunning, let api else { return }
        if run {
            guard let list = api.create()?.takeRetainedValue() else { return }
            devices = list
            forEachDevice { device in
                api.listen(device, Self.frame)
                _ = api.start(device, 0)
            }
        } else {
            forEachDevice { device in
                api.unlisten(device, Self.frame)
                _ = api.stop(device)
            }
            lock.withLock {
                tracker = ThreeFingerTracker()
                fingers = 0
                pending = nil
            }
        }
        isRunning = run
    }

    @MainActor private func forEachDevice(_ body: (UnsafeMutableRawPointer) -> Void) {
        guard let devices else { return }
        for i in 0..<CFArrayGetCount(devices) {
            if let device = CFArrayGetValueAtIndex(devices, i) { body(UnsafeMutableRawPointer(mutating: device)) }
        }
    }

    private static let frame: Frame = { _, touches, count, _, _ in
        shared.received(touches, count: Int(count))
        return 0
    }

    private func received(_ touches: UnsafeRawPointer?, count: Int) {
        // Each touch is 96 bytes: its state at 20 (3 and 4 are on the surface), its position from 0 to 1 at 32.
        var points: [CGPoint] = []
        if let touches {
            for i in 0..<max(0, count) {
                let touch = touches + i * 96
                guard (3...4).contains(touch.load(fromByteOffset: 20, as: Int32.self)) else { continue }
                let x = touch.load(fromByteOffset: 32, as: Float.self), y = touch.load(fromByteOffset: 36, as: Float.self)
                guard (-0.2...1.2).contains(x), (-0.2...1.2).contains(y) else { continue }
                points.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            }
        }
        let shouldDeliver: Bool = lock.withLock {
            fingers = points.count
            guard let move = tracker.frame(points) else { return false }
            let waiting = pending
            pending = (move.right + (waiting?.right ?? 0), move.up + (waiting?.up ?? 0), move.began || waiting?.began == true)
            return waiting == nil
        }
        guard shouldDeliver else { return }
        DispatchQueue.main.async { [self] in
            let move = lock.withLock {
                defer { pending = nil }
                return pending
            }
            if let move { MainActor.assumeIsolated { onMove?(move.right, move.up, move.began) } }
        }
    }

    /// Whether macOS itself reacts to three-finger swipes, so both would answer.
    static var isTakenBySystem: Bool {
        guard let trackpad = UserDefaults(suiteName: "com.apple.AppleMultitouchTrackpad") else { return false }
        return ["TrackpadThreeFingerHorizSwipeGesture", "TrackpadThreeFingerVertSwipeGesture"].contains { key in
            // Without a saved choice macOS uses three fingers.
            (trackpad.object(forKey: key) as? Int ?? 2) != 0
        }
    }
}
