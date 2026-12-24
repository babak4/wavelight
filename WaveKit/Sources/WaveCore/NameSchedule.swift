import Foundation

/// How a returning name shows on one frame.
public struct NameShowing: Equatable, Sendable {
    /// How much of the name shows, 0...1; 0 between turns.
    public var level: Float
    /// Brightness of the light behind it; about 1 while it is held.
    public var light: Float
    /// Its centre: x from 0 at the left to 1, y from 0 at the bottom of the picture to 1.
    public var place: SIMD2<Float>

    public init(level: Float = 0, light: Float = 0, place: SIMD2<Float> = SIMD2(0.5, 0.5)) {
        self.level = level
        self.light = light
        self.place = place
    }
}

/// When a returning name shows, and where: a turn every so often, each in a new place.
struct NameSchedule: Sendable {
    /// Seconds a turn lasts.
    static let showing = 7.5

    private let first, every: Double
    /// One for each turn there is time to finish before the music ends.
    private let places: [SIMD2<Float>]

    /// Turns start at `first` and every `every` seconds after it, each with its centre somewhere in `x` and `y`.
    init(first: Double, every: Double, duration: Double,
         x: ClosedRange<Double>, y: ClosedRange<Double>, seed: UInt64) {
        self.first = first
        self.every = every
        var random = SeededRandom(seed: seed)
        var places: [SIMD2<Float>] = []
        while first + every * Double(places.count) + Self.showing <= duration {
            let across = x.lowerBound + (x.upperBound - x.lowerBound) * random.next()
            let up = y.lowerBound + (y.upperBound - y.lowerBound) * random.next()
            places.append(SIMD2(Float(across), Float(up)))
        }
        self.places = places
    }

    /// Turns that overlap any of `crossings` are missed.
    func showing(at time: Double, avoiding crossings: [ClosedRange<Double>]) -> NameShowing {
        let turn = Int(((time - first) / every).rounded(.down))
        guard places.indices.contains(turn) else { return NameShowing() }
        let start = first + every * Double(turn)
        let end = start + Self.showing
        guard time <= end, !crossings.contains(where: { start < $0.upperBound && end > $0.lowerBound }) else {
            return NameShowing()
        }

        let age = time - start
        // In over 1 s, held for 5 s, and out over 1.5 s.
        let level = smoothstep(0, 1, age) * (1 - smoothstep(6, Self.showing, age))
        // Like thunder that lasts, the light overshoots, settles, and flickers a little, unevenly.
        let swell = 1 + 0.3 * exp(-2.2 * max(age - 0.7, 0))
        let number = Double(turn)
        let flicker = 1 + 0.07 * sin(5.3 * age + number) * sin(8.9 * age + 2 * number)
        return NameShowing(level: Float(level), light: Float(level * swell * flicker), place: places[turn])
    }
}
