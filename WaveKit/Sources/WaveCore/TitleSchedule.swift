/// When the song title crosses the picture, and so when the artist name makes way for it.
struct TitleSchedule: Sendable {
    /// Seconds the title takes to cross.
    private static let crossing = 14.0
    /// When each crossing starts.
    private let starts: [Double]

    /// The title crosses 3 s in, or sooner in a very short song so as to finish a second before the picture
    /// has faded; a song too short even for that has no crossing. In a song of a minute or more it crosses
    /// again, finishing 5 s before the end.
    init(duration: Double) {
        let first = min(3, duration + SceneDirector.fadeTime - 1 - Self.crossing)
        var starts = first < 0 ? [] : [first]
        if duration >= 60 { starts.append(duration - 5 - Self.crossing) }
        self.starts = starts
    }

    /// The seconds during which the title is crossing.
    var crossings: [ClosedRange<Double>] {
        starts.map { $0...($0 + Self.crossing) }
    }

    /// How far across the title is, 0...1, or -1 when it is not crossing.
    func progress(at time: Double) -> Float {
        guard let age = age(at: time) else { return -1 }
        return Float(age / Self.crossing)
    }

    /// How much of the artist name shows, 0...1. It fades out as the title comes on and back as it leaves.
    func artistVisibility(at time: Double) -> Float {
        guard let age = age(at: time) else { return 1 }
        return Float(1 - smoothstep(1.5, 3.5, age) * (1 - smoothstep(11.5, Self.crossing, age)))
    }

    /// Seconds since the crossing under way began, or nil between crossings.
    private func age(at time: Double) -> Double? {
        starts.lazy.map { time - $0 }.first { $0 >= 0 && $0 <= Self.crossing }
    }
}

/// 0 up to `start`, 1 from `end`, and an easy curve between.
func smoothstep(_ start: Double, _ end: Double, _ value: Double) -> Double {
    let x = min(max((value - start) / (end - start), 0), 1)
    return x * x * (3 - 2 * x)
}
