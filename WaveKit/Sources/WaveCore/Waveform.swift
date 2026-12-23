import Foundation

/// The song's sound, reduced to what the picture needs: mono, 6000 samples a second.
public struct Waveform: Codable, Equatable, Sendable {
    public static let rate = 6000
    /// Points in a window: 40 ms.
    public static let windowCount = 240
    /// How far either side of a time a window's middle may move to line up: 15 ms, enough for the waves of a
    /// bass down to about 33 Hz.
    private static let reach = 90
    /// The samples each side of a middle that show how steeply the wave rises there.
    private static let slope = 30

    public let samples: [Int16]
    /// The level of the song's loud parts, which shows as all but full height: the same throughout the song.
    private let full: Float

    /// Only the samples are saved: the rest is worked out from them again.
    private enum CodingKeys: CodingKey {
        case samples
    }

    public init(samples: [Int16] = []) {
        self.samples = samples
        // The loud parts of the song: all but the top twentieth of the peaks of each 0.1 s are lower. Never
        // less than -54 dB, so that next to nothing is not made much of.
        let length = Self.rate / 10
        let peaks = stride(from: 0, to: samples.count, by: length).map { start in
            samples[start..<min(start + length, samples.count)].reduce(0) { max($0, abs(Int($1))) }
        }.sorted()
        full = Float(max(peaks.isEmpty ? 0 : peaks[(peaks.count - 1) * 19 / 20], 66))
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(samples: try values.decode([Int16].self, forKey: .samples))
    }

    /// The sound around a time, -1...1, lined up on a rising wave. It is shown twice as strong as it is against
    /// the loud parts, and what is louder still is held just under 1.
    public func window(at time: Double) -> [Float] {
        let start = lineUp(near: Int((time * Double(Self.rate)).rounded())) - Double(Self.windowCount / 2)
        // Every point is the same fraction `t` past a sample, so each takes the same share of the two samples
        // before it and the two after: a Catmull-Rom curve.
        let first = Int(start.rounded(.down))
        let t = Float(start - Double(first)), t2 = t * t, t3 = t2 * t
        let weights = (
            (-t3 + 2 * t2 - t) / 2,
            (3 * t3 - 5 * t2 + 2) / 2,
            (-3 * t3 + 4 * t2 + t) / 2,
            (t3 - t2) / 2
        )
        return (first..<first + Self.windowCount).map { index in
            let before = weights.0 * Float(sample(index - 1)) + weights.1 * Float(sample(index))
            let after = weights.2 * Float(sample(index + 1)) + weights.3 * Float(sample(index + 2))
            return tanh(2 * (before + after) / full)
        }
    }

    /// Where the wave rises most steeply within reach of `wanted`, to a fraction of a sample, so that a steady
    /// tone stands still from one frame to the next. Among equals, the nearest, and then the earlier.
    private func lineUp(near wanted: Int) -> Double {
        var best = (place: wanted - Self.reach, rise: rise(at: wanted - Self.reach))
        for place in best.place + 1...wanted + Self.reach {
            let rise = rise(at: place)
            if rise > best.rise || (rise == best.rise && abs(place - wanted) < abs(best.place - wanted)) {
                best = (place, rise)
            }
        }
        // The top of the parabola through the best place and its two neighbours.
        let low = rise(at: best.place - 1), high = rise(at: best.place + 1)
        let curve = low - 2 * best.rise + high
        let shift = curve < 0 ? min(max(Double(low - high) / Double(2 * curve), -0.5), 0.5) : 0
        return Double(best.place) + shift
    }

    /// How steeply the wave rises through a place: what follows it less what comes before, the nearest counting
    /// for the most. Weighed like that, no steady tone from a bass up to 1 kHz cancels itself out.
    private func rise(at place: Int) -> Int {
        var sum = 0
        for distance in 1..<Self.slope {
            sum += (Self.slope - distance) * (sample(place + distance) - sample(place - distance))
        }
        return sum
    }

    /// Silence outside the song.
    private func sample(_ index: Int) -> Int {
        samples.indices.contains(index) ? Int(samples[index]) : 0
    }
}
