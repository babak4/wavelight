import Foundation

/// A pitched note found in the song.
public struct NoteEvent: Codable, Equatable, Sendable {
    public var time, duration: Double
    /// MIDI note number.
    public var pitch: Double
    /// 0...1
    public var strength: Float
    /// 0...1
    public var clarity: Float

    public init(time: Double, duration: Double, pitch: Double, strength: Float, clarity: Float) {
        self.time = time
        self.duration = duration
        self.pitch = pitch
        self.strength = strength
        self.clarity = clarity
    }
}

/// A bass drum or other percussive hit.
public struct HitEvent: Codable, Equatable, Sendable {
    public var time: Double
    public var strength: Float

    public init(time: Double, strength: Float) {
        self.time = time
        self.strength = strength
    }
}

/// The sustained sound at one moment.
public struct PadFrame: Codable, Equatable, Sendable {
    public var level: Float
    /// Up to 3 MIDI note numbers, strongest first.
    public var pitches: [Double]

    public init(level: Float, pitches: [Double]) {
        self.level = level
        self.pitches = pitches
    }
}

/// Everything the picture needs to know about a song. Times are in seconds.
public struct Score: Codable, Equatable, Sendable {
    /// Seconds between entries of `pads` and `loudness`.
    private static let curveStep = 0.1

    public var duration: Double
    /// Sorted by time.
    public var notes: [NoteEvent]
    /// Sorted by time.
    public var kicks, hits: [HitEvent]
    /// One entry per 0.1 s, starting at time 0.
    public var pads: [PadFrame]
    /// One entry per 0.1 s, starting at time 0.
    public var loudness: [Float]
    public var waveform: Waveform

    public init(
        duration: Double,
        notes: [NoteEvent] = [],
        kicks: [HitEvent] = [],
        hits: [HitEvent] = [],
        pads: [PadFrame] = [],
        loudness: [Float] = [],
        waveform: Waveform = Waveform()
    ) {
        self.duration = duration
        self.notes = notes
        self.kicks = kicks
        self.hits = hits
        self.pads = pads
        self.loudness = loudness
        self.waveform = waveform
    }

    /// The level is interpolated; the pitches are those of the nearer entry, because
    /// blending two chords would invent notes that were never played.
    public func pad(at time: Double) -> PadFrame {
        guard let point = Self.curvePoint(at: time, count: pads.count) else {
            return PadFrame(level: 0, pitches: [])
        }
        let lower = pads[point.lower], upper = pads[point.upper]
        return PadFrame(
            level: lower.level + (upper.level - lower.level) * point.fraction,
            pitches: point.fraction < 0.5 ? lower.pitches : upper.pitches
        )
    }

    public func loudness(at time: Double) -> Float {
        guard let point = Self.curvePoint(at: time, count: loudness.count) else { return 0 }
        let lower = loudness[point.lower], upper = loudness[point.upper]
        return lower + (upper - lower) * point.fraction
    }

    /// The two entries of a curve around `time`, clamped at the ends, or nil if the curve is empty.
    private static func curvePoint(at time: Double, count: Int) -> (lower: Int, upper: Int, fraction: Float)? {
        guard count > 0 else { return nil }
        let position = min(max(time / curveStep, 0), Double(count - 1))
        let lower = Int(position)
        return (lower, min(lower + 1, count - 1), Float(position - Double(lower)))
    }
}
