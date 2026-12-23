import Foundation

/// The song's sound, reduced to what the picture needs: mono, 6000 samples a second.
public struct Waveform: Codable, Equatable, Sendable {
    public static let rate = 6000
    /// Points in a window: 40 ms.
    public static let windowCount = 240
    /// How far either side of a time a window's middle may move to line up: 10 ms.
    private static let reach = 60
    /// The samples each side of a middle that show how steeply the wave rises there.
    private static let slope = 30

    public let samples: [Int16]
    /// The level that shows as full height, the same throughout the song.
    private let full: Float

    /// Only the samples are saved: the rest is worked out from them again.
    private enum CodingKeys: CodingKey {
        case samples
    }

    public init(samples: [Int16] = []) {
        self.samples = samples
        // The loud parts of the song: all but the top twentieth of the peaks of each 0.1 s are lower. Never
        // less than -60 dB, so that next to nothing is not made much of.
        let length = Self.rate / 10
        let peaks = stride(from: 0, to: samples.count, by: length).map { start in
            samples[start..<min(start + length, samples.count)].reduce(0) { max($0, abs(Int($1))) }
        }.sorted()
        full = Float(max(peaks.isEmpty ? 0 : peaks[(peaks.count - 1) * 19 / 20], 33))
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(samples: try values.decode([Int16].self, forKey: .samples))
    }

    /// The sound around a time, -1...1, lined up on a rising wave.
    public func window(at time: Double) -> [Float] {
        let middle = lineUp(near: Int((time * Double(Self.rate)).rounded()))
        let half = Self.windowCount / 2
        return (middle - half..<middle + half).map { tanh(Float(sample($0)) / full) }
    }

    /// Where the wave rises most steeply within reach of `wanted`, so that a steady tone stands still from one
    /// frame to the next. Among equals, the nearest, and then the earlier.
    private func lineUp(near wanted: Int) -> Int {
        let first = wanted - Self.reach
        // The sum of the samples from a place on, less the sum of those before it, kept up as the place moves.
        var rise = (0..<Self.slope).reduce(0) { $0 + sample(first + $1) - sample(first - 1 - $1) }
        var best = (place: first, rise: rise)
        for place in first + 1...wanted + Self.reach {
            rise += sample(place - 1 + Self.slope) - 2 * sample(place - 1) + sample(place - 1 - Self.slope)
            if rise > best.rise || (rise == best.rise && abs(place - wanted) < abs(best.place - wanted)) {
                best = (place, rise)
            }
        }
        return best.place
    }

    /// Silence outside the song.
    private func sample(_ index: Int) -> Int {
        samples.indices.contains(index) ? Int(samples[index]) : 0
    }
}
