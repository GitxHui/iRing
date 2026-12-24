import iRingCore
import AppKit
import AVFoundation

/// The app's sounds. Something has to move and stop to be heard: a notch passing under the pointer, a
/// window landing, an icon leaving. Opening the Dock and picking an app are silent, as in macOS.
enum InterfaceSound {
    /// Opens the audio device ahead of time, so the first click is not late.
    static func prepare() { player.prepare() }
    /// The highlight moved to another icon.
    static func dial() { player.dial() }
    /// A dragged window landed in its place.
    static func latch() { player.latch() }
    /// Something was quit, closed or taken out of the Dock. This is the system Dock's own sound.
    static func poof() { player.poof() }

    private static let player = InterfaceSoundPlayer()
}

/// Clicks have to land with the movement, and `NSSound` takes up to 0.3 s to open the device. An engine
/// that is already running plays at once. It is stopped again after a few quiet seconds.
private final class InterfaceSoundPlayer: @unchecked Sendable {
    private struct Output {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
    }

    private static let idleTime: TimeInterval = 6

    // Everything below is only touched on this queue, because opening a device can block.
    private let queue = DispatchQueue(label: "com.iring.interface-sound", qos: .userInitiated)
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(MechanicalSound.sampleRate), channels: 1)
    private var output: Output?
    private var idleStop: DispatchWorkItem?
    private var nextDial = 0
    private var lastDialUptime: TimeInterval = 0
    private lazy var dials = (0..<MechanicalSound.dialVariants).compactMap { buffer(MechanicalSound.dial(variant: $0), peak: 0.09) }
    private lazy var latchBuffer = buffer(MechanicalSound.latch, peak: 0.17)
    private lazy var poofSound: NSSound? = {
        let dock = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif"
        let sound = NSSound(contentsOfFile: dock, byReference: true)
            ?? NSSound(contentsOfFile: "/System/Library/Sounds/Blow.aiff", byReference: true)
        sound?.volume = 0.65
        return sound
    }()

    init() {
        // Headphones were plugged in, or the output changed. Build a new engine for the new device.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            let changed = note.object as? AVAudioEngine
            self?.queue.async { [weak self] in
                guard let self, let output = self.output, output.engine === changed else { return }
                self.output = nil
                output.engine.stop()
            }
        }
    }

    func prepare() {
        queue.async { [self] in
            _ = dials
            _ = runningNode()
        }
    }

    func dial() {
        queue.async { [self] in
            let now = ProcessInfo.processInfo.systemUptime
            let gap = now - lastDialUptime
            lastDialUptime = now
            guard !dials.isEmpty else { return }
            nextDial = (nextDial + 1) % dials.count
            // A fast sweep is a light purr. Slow, deliberate steps are full clicks.
            play(dials[nextDial], volume: Float(min(1, max(0.5, gap / 0.14))))
        }
    }

    func latch() {
        queue.async { [self] in play(latchBuffer, volume: 1) }
    }

    func poof() {
        queue.async { [self] in
            guard let poofSound else { return }
            if poofSound.isPlaying { poofSound.stop() }
            poofSound.play()
        }
    }

    private func play(_ buffer: AVAudioPCMBuffer?, volume: Float) {
        guard let buffer, let node = runningNode() else { return }
        node.volume = volume
        node.scheduleBuffer(buffer, at: nil, options: .interrupts)
    }

    private func runningNode() -> AVAudioPlayerNode? {
        stopWhenIdle()
        if let output, output.engine.isRunning, output.node.isPlaying { return output.node }
        output?.engine.stop()
        output = nil

        let fresh = Output()
        // With no output device the format is empty, and connecting to it would raise an exception.
        let device = fresh.engine.outputNode.outputFormat(forBus: 0)
        guard let format, device.channelCount > 0, device.sampleRate > 0 else { return nil }
        fresh.engine.attach(fresh.node)
        fresh.engine.connect(fresh.node, to: fresh.engine.mainMixerNode, format: format)
        guard (try? fresh.engine.start()) != nil, fresh.engine.isRunning else { return nil }
        fresh.node.play()
        output = fresh
        return fresh.node
    }

    private func stopWhenIdle() {
        idleStop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.output?.engine.stop()
            self?.output = nil
        }
        idleStop = work
        queue.asyncAfter(deadline: .now() + Self.idleTime, execute: work)
    }

    private func buffer(_ strikes: [MechanicalSound.Strike], peak: Double) -> AVAudioPCMBuffer? {
        let samples = MechanicalSound.samples(strikes, peak: peak)
        guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for (index, sample) in samples.enumerated() { channel[index] = Float(sample) }
        return buffer
    }
}
