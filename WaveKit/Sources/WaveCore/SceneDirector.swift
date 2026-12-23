import Foundation

/// Pictures a second. Frame *n* shows song time *n*/60.
public let framesPerSecond = 60

/// Something landing on the water.
public struct Drop: Equatable, Sendable {
    /// Across the picture, from 0 at the left to 1 at the right.
    public var x: Double
    /// How far away it lands, from 0 at the bottom edge of the picture to 1 at the horizon.
    public var distance: Double
    /// Its size, as a share of the height of the field of ink.
    public var radius: Float
    /// How much ink it carries.
    public var amount: Float
    /// Red, green and blue.
    public var colour: SIMD3<Float>
    /// Notes leave ink; other hits only ripple.
    public var isInk: Bool

    public init(x: Double, distance: Double, radius: Float, amount: Float, colour: SIMD3<Float>, isInk: Bool) {
        self.x = x
        self.distance = distance
        self.radius = radius
        self.amount = amount
        self.colour = colour
        self.isInk = isInk
    }
}

/// What the picture is to do on one frame.
public struct FrameState: Equatable, Sendable {
    /// Those that start on this frame.
    public var drops: [Drop]
    /// Brightness of the lightning, 0...1.
    public var lightning: Float
    /// Where the lightning is: x from 0 at the left to 1, y from 0 at the bottom of the picture to 1.
    public var lightningPlace: SIMD2<Float>
    /// Height of the pad's waves, 0...1.
    public var padLevel: Float
    /// Frequencies of the pad's pitches as multiples of the lowest, in ascending order, from 1 to 4: notes
    /// further up than that are brought down by octaves.
    public var padRatios: SIMD3<Float>
    /// Loudness of the whole song, 0...1.
    public var loudness: Float
    /// How far the title is across the picture, 0...1, or below 0 when it is hidden.
    public var titleProgress: Float
    /// How strongly the artist name shows.
    public var artistLevel: Float
    /// Brightness of the whole picture, from 0 (dark) to 1.
    public var fade: Float

    public init(
        drops: [Drop] = [],
        lightning: Float = 0,
        lightningPlace: SIMD2<Float> = SIMD2(0.5, 0.8),
        padLevel: Float = 0,
        padRatios: SIMD3<Float> = SIMD3(1, 1.5, 2),
        loudness: Float = 0,
        titleProgress: Float = -1,
        artistLevel: Float = 0,
        fade: Float = 1
    ) {
        self.drops = drops
        self.lightning = lightning
        self.lightningPlace = lightningPlace
        self.padLevel = padLevel
        self.padRatios = padRatios
        self.loudness = loudness
        self.titleProgress = titleProgress
        self.artistLevel = artistLevel
        self.fade = fade
    }
}

/// Turns a score into instructions for each frame of the picture. The same score and settings always give
/// the same instructions.
public struct SceneDirector: Sendable {
    /// Seconds the picture runs on after the song, fading to dark.
    public static let tail = 3.0
    /// The most drops of ink, and separately of other ripples, in any one second.
    private static let dropsPerSecond = 12
    /// The ink colours, from the lowest pitch to the highest.
    private static let palette: [SIMD3<Float>] = [
        SIMD3(1, 0.36, 0.04), SIMD3(1, 0.10, 0.36), SIMD3(0.72, 0.16, 1), SIMD3(0.16, 0.5, 1), SIMD3(0.06, 0.95, 0.85),
    ]

    public let frameCount: Int
    private let duration: Double
    private var artistStrength: Float = 0
    private let title: TitleSchedule
    private var hasTitle = false
    // Worked out in advance, as each depends on what came before it.
    private let drops: [[Drop]]
    private let lightning: [Float]
    private let lightningPlaces: [SIMD2<Float>]
    private let padLevels, loudness: [Float]
    private let padRatios: [SIMD3<Float>]

    public init(score: Score, settings: SceneSettings) {
        duration = score.duration
        frameCount = Int(((score.duration + Self.tail) * Double(framesPerSecond)).rounded())
        title = TitleSchedule(duration: score.duration)

        let seed = Self.seed(of: score)
        var drops = [[Drop]](repeating: [], count: frameCount)
        Self.addNoteDrops(score, noteDetail: settings.noteDetail, seed: seed, to: &drops)
        Self.addHitDrops(score, seed: seed &+ 1, to: &drops)
        self.drops = drops
        (lightning, lightningPlaces) = Self.lightning(score, frameCount: frameCount, seed: seed &+ 2)
        (padLevels, padRatios, loudness) = Self.curves(score, frameCount: frameCount)
        updateText(settings: settings)
    }

    /// Takes up the artist strength, and whether there is a title, without working out the rest of the picture
    /// again.
    public mutating func updateText(settings: SceneSettings) {
        artistStrength = Float(settings.artistStrength)
        hasTitle = !settings.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The instructions for a frame. Frames may be asked for in any order.
    public func state(frame: Int) -> FrameState {
        let index = min(max(frame, 0), frameCount - 1)
        let time = Double(index) / Double(framesPerSecond)
        return FrameState(
            drops: index == frame ? drops[index] : [],
            lightning: lightning[index],
            lightningPlace: lightningPlaces[index],
            padLevel: padLevels[index],
            padRatios: padRatios[index],
            loudness: loudness[index],
            titleProgress: title.progress(at: time),
            // With no title to make way for, the artist name stays.
            artistLevel: artistStrength * (hasTitle ? title.artistVisibility(at: time) : 1),
            fade: fade(at: time)
        )
    }

    /// Full until the song ends, then down to dark over the tail.
    private func fade(at time: Double) -> Float {
        let lastTime = Double(frameCount - 1) / Double(framesPerSecond)
        return Float(1 - smoothstep(duration, lastTime, time))
    }
}

// MARK: - Drops

private extension SceneDirector {
    /// Something that may make a drop, if there is room for it.
    struct Candidate<Sound> {
        let frame: Int
        let strength: Float
        let sound: Sound
    }

    /// Notes: ink, each in the column of its pitch.
    static func addNoteDrops(_ score: Score, noteDetail: Double, seed: UInt64, to drops: inout [[Drop]]) {
        var random = SeededRandom(seed: seed)
        let clear = score.notes.compactMap { note -> Candidate<(note: NoteEvent, jitter: Double, depth: Double)>? in
            // Drawn for hidden notes too, so that showing more of them does not move the others.
            let jitter = random.next() - 0.5
            let depth = 0.14 + 0.74 * random.next()
            guard Double(note.clarity) >= 1 - noteDetail else { return nil }
            return Candidate(frame: frame(at: note.time), strength: note.strength, sound: (note, jitter, depth))
        }
        let shown = chosen(clear, frameCount: drops.count)
        // Only of what is shown, so that no column is left with nothing to fill it.
        let columns = NoteColumns(pitches: shown.map(\.sound.note.pitch))

        for candidate in shown {
            let (note, jitter, depth) = candidate.sound
            let column = columns.column(of: note.pitch)
            // Low notes and long ones spread wider, as in the mockup.
            let isLow = note.pitch < 55, isLong = note.duration >= 0.8
            drops[candidate.frame].append(Drop(
                // Within the middle of the column, so that it is clear whose it is.
                x: 0.03 + 0.94 * (Double(column) + 0.5 + 0.7 * jitter) / Double(columns.count),
                distance: 1 - depth,
                radius: (isLow || isLong ? 0.046 : 0.03) * (0.6 + 0.6 * note.strength),
                amount: (isLow ? 2.4 : 3) * (0.4 + 0.6 * note.strength),
                colour: colour(columns.count > 1 ? Float(column) / Float(columns.count - 1) : 0.5),
                isInk: true
            ))
        }
    }

    /// Snares, hats and the like: small pale ripples anywhere across the water.
    static func addHitDrops(_ score: Score, seed: UInt64, to drops: inout [[Drop]]) {
        var random = SeededRandom(seed: seed)
        let ripples = score.hits.map { hit in
            let x = 0.05 + 0.9 * random.next()
            let depth = 0.14 + 0.74 * random.next()
            let drop = Drop(
                x: x,
                distance: 1 - depth,
                radius: 0.008 + 0.008 * hit.strength,
                amount: 0.4 + 0.6 * hit.strength,
                colour: SIMD3(0.72, 0.82, 1),
                isInk: false
            )
            return Candidate(frame: frame(at: hit.time), strength: hit.strength, sound: drop)
        }
        for candidate in chosen(ripples, frameCount: drops.count) {
            drops[candidate.frame].append(candidate.sound)
        }
    }

    /// Those there is room for, strongest first: any that would make more than `dropsPerSecond` of them in some
    /// second are passed over. Any from past the last frame are put on it.
    static func chosen<Sound>(_ candidates: [Candidate<Sound>], frameCount: Int) -> [Candidate<Sound>] {
        var taken = [Int](repeating: 0, count: frameCount)
        let strongestFirst = candidates.sorted {
            $0.strength != $1.strength ? $0.strength > $1.strength : $0.frame < $1.frame
        }
        return strongestFirst.compactMap { candidate in
            let frame = min(candidate.frame, frameCount - 1)
            guard fullestSecond(holding: frame, in: taken) < dropsPerSecond else { return nil }
            taken[frame] += 1
            return Candidate(frame: frame, strength: candidate.strength, sound: candidate.sound)
        }
    }

    /// The most counted in any run of one second's frames that includes `frame`.
    static func fullestSecond(holding frame: Int, in counts: [Int]) -> Int {
        let first = max(frame - framesPerSecond + 1, 0)
        var count = counts[first...frame].reduce(0, +)
        var fullest = count
        // Slide the second along until `frame` is its first.
        for end in (frame + 1)..<min(frame + framesPerSecond, counts.count) {
            count += counts[end]
            if end - framesPerSecond >= first { count -= counts[end - framesPerSecond] }
            fullest = max(fullest, count)
        }
        return fullest
    }

    /// The ink colour for a pitch from 0 (lowest) to 1.
    static func colour(_ pitch: Float) -> SIMD3<Float> {
        let position = min(pitch, 0.999) * Float(palette.count - 1)
        let lower = Int(position)
        return palette[lower] + (palette[lower + 1] - palette[lower]) * (position - Float(lower))
    }
}

// MARK: - Lightning and curves

private extension SceneDirector {
    static func lightning(_ score: Score, frameCount: Int, seed: UInt64) -> ([Float], [SIMD2<Float>]) {
        var brightness = [Float](repeating: 0, count: frameCount)
        var places = [SIMD2<Float>](repeating: SIMD2(0.5, 0.8), count: frameCount)
        var random = SeededRandom(seed: seed)
        let drums = score.kicks.map { (frame: min(frame(at: $0.time), frameCount - 1), strength: $0.strength) }
        for flash in LightningLimiter.flashes(for: drums) {
            let place = SIMD2(Float(0.15 + 0.7 * random.next()), Float(0.74 + 0.14 * random.next()))
            for frame in flash.start..<min(flash.end, frameCount) {
                brightness[frame] = max(brightness[frame], flash.brightness(at: frame))
                places[frame] = place
            }
        }
        return (brightness, places)
    }

    /// The pad and loudness on every frame, eased so that nothing jumps.
    static func curves(_ score: Score, frameCount: Int) -> ([Float], [SIMD3<Float>], [Float]) {
        var levels: [Float] = [], ratios: [SIMD3<Float>] = [], loudness: [Float] = []
        levels.reserveCapacity(frameCount)
        ratios.reserveCapacity(frameCount)
        loudness.reserveCapacity(frameCount)

        // The share of the remaining distance covered each frame.
        let levelEase = 3 / Float(framesPerSecond), ratioEase = 2 / Float(framesPerSecond)
        var level: Float = 0, volume: Float = 0
        var ratio = SIMD3<Float>(1, 1.5, 2), target = ratio
        for frame in 0..<frameCount {
            let time = Double(frame) / Double(framesPerSecond)
            // The score's curves hold their last values, but the song is silent once it has ended.
            let isPlaying = time < score.duration
            let pad = isPlaying ? score.pad(at: time) : PadFrame(level: 0, pitches: [])
            // With no pitches, the last chord's shape is kept while its waves die down.
            if !pad.pitches.isEmpty { target = Self.ratios(of: pad.pitches) }

            level += (pad.level - level) * levelEase
            ratio += (target - ratio) * ratioEase
            volume += ((isPlaying ? score.loudness(at: time) : 0) - volume) * levelEase
            levels.append(level)
            ratios.append(ratio)
            loudness.append(volume)
        }
        return (levels, ratios, loudness)
    }

    /// Frequencies relative to the lowest pitch, in ascending order so that they stay put when the pitches
    /// change places in strength. Missing ones are 1.5 and 2. Those over 4 are folded down by octaves, as
    /// notes far apart would make waves too fine to see.
    static func ratios(of pitches: [Double]) -> SIMD3<Float> {
        let sorted = pitches.sorted()
        var ratios = [1, 1.5, 2]
        for (index, pitch) in sorted.prefix(3).enumerated() {
            var ratio = pow(2, (pitch - sorted[0]) / 12)
            while ratio > 4 { ratio /= 2 }
            ratios[index] = ratio
        }
        ratios.sort()
        return SIMD3(Float(ratios[0]), Float(ratios[1]), Float(ratios[2]))
    }
}

// MARK: - Time and chance

private extension SceneDirector {
    /// The frame nearest to a time.
    static func frame(at time: Double) -> Int {
        max(Int((time * Double(framesPerSecond)).rounded()), 0)
    }

    /// A number that depends only on what is in the score, and is the same on every launch.
    static func seed(of score: Score) -> UInt64 {
        // FNV-1a, a number at a time.
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: Double) {
            seed = (seed ^ value.bitPattern) &* 0x100_0000_01B3
        }
        mix(score.duration)
        for note in score.notes {
            mix(note.time)
            mix(note.pitch)
            mix(Double(note.strength))
        }
        for hit in score.kicks + score.hits {
            mix(hit.time)
            mix(Double(hit.strength))
        }
        return seed
    }
}
