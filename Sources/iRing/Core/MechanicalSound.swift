import Foundation

/// Short sounds modelled on a precision lock: struck metal that rings for a few milliseconds.
/// They are computed, so the app ships no audio files.
public enum MechanicalSound {
    public static let sampleRate = 48_000

    /// One piece of metal hitting another.
    public struct Strike: Sendable {
        /// Seconds from the start of the sound.
        public var time: Double
        public var gain: Double
        /// Ringing tones: frequency in Hz, level, and the time in seconds to fall to about a third.
        public var modes: [(frequency: Double, level: Double, decay: Double)]
        /// Level of the noise at the moment of contact.
        public var contact: Double

        public init(time: Double, gain: Double, modes: [(frequency: Double, level: Double, decay: Double)], contact: Double) {
            self.time = time
            self.gain = gain
            self.modes = modes
            self.contact = contact
        }
    }

    /// How many slightly different dial clicks there are. Repeating a single one sounds artificial.
    public static let dialVariants = 5

    /// One notch of a safe dial: the click, then the pawl settling.
    public static func dial(variant: Int) -> [Strike] {
        let pitch = [1.0, 0.985, 1.014, 0.993, 1.022][variant % dialVariants]
        let settle = [0.0062, 0.0068, 0.0058, 0.0065, 0.0060][variant % dialVariants]
        let modes = [(340.0, 0.42, 0.0060), (2_150.0, 0.50, 0.0058), (3_900.0, 0.62, 0.0038), (6_300.0, 0.30, 0.0022)]
            .map { (frequency: $0.0 * pitch, level: $0.1, decay: $0.2) }
        return [
            Strike(time: 0, gain: 1, modes: modes, contact: 0.30),
            Strike(time: settle, gain: 0.34, modes: modes.map { ($0.frequency * 1.06, $0.level, $0.decay * 0.8) }, contact: 0.16)
        ]
    }

    /// A bolt sliding home: a light click, then a low, damped stop.
    public static let latch: [Strike] = [
        Strike(time: 0, gain: 0.42, modes: dial(variant: 1)[0].modes, contact: 0.26),
        Strike(
            time: 0.042,
            gain: 1,
            modes: [(118, 0.85, 0.024), (236, 0.40, 0.016), (820, 0.34, 0.010), (1_720, 0.26, 0.007), (3_050, 0.14, 0.004)],
            contact: 0.20
        )
    ]

    /// Samples from -1 to 1. The loudest one is `peak`.
    public static func samples(_ strikes: [Strike], peak: Double) -> [Double] {
        let longest = strikes.map { strike in strike.time + (strike.modes.map(\.decay).max() ?? 0) * 7 }.max() ?? 0
        let count = Int((longest + 0.004) * Double(sampleRate))
        var output = [Double](repeating: 0, count: count)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for strike in strikes {
            var previousNoise = 0.0
            for index in Int(strike.time * Double(sampleRate))..<count {
                let t = Double(index) / Double(sampleRate) - strike.time
                guard t >= 0 else { continue }
                var value = 0.0
                for mode in strike.modes {
                    value += mode.level * exp(-t / mode.decay) * sin(2 * .pi * mode.frequency * t)
                }
                if t < 0.004 {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let noise = Double(seed >> 33) / Double(1 << 30) - 1
                    // The difference between neighbours keeps the bright part of the noise.
                    value += strike.contact * exp(-t / 0.0007) * (noise - previousNoise) * 0.5
                    previousNoise = noise
                }
                // A fast fade-in, so contact is crisp without a digital pop.
                output[index] += strike.gain * value * min(1, t / 0.00018)
            }
        }
        let fade = min(count, sampleRate / 400)
        for index in 0..<fade { output[count - 1 - index] *= Double(index) / Double(fade) }
        let loudest = output.map(abs).max() ?? 0
        return loudest > 0 ? output.map { $0 / loudest * peak } : output
    }

    /// A mono 16-bit WAV file.
    public static func wav(_ samples: [Double]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in samples { append(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }
}
