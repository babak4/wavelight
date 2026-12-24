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

/// A line of sound on the horizon.
public struct Wave: Equatable, Sendable {
    /// `Waveform.windowCount` points of sound, -1...1.
    public var points: [Float]
    /// 0 for the current sound, up to 1 at the horizon.
    public var age: Float
    /// How strongly it shows, 0...1, before any fading with age.
    public var strength: Float

    public init(points: [Float], age: Float = 0, strength: Float = 1) {
        self.points = points
        self.age = age
        self.strength = strength
    }
}

/// What the picture is to do on one frame, but for the lines on the horizon.
public struct FrameState: Equatable, Sendable {
    /// Those that start on this frame.
    public var drops: [Drop]
    /// Brightness of the lightning, 0...1.
    public var lightning: Float
    /// Where the lightning is: x from 0 at the left to 1, y from 0 at the bottom of the picture to 1.
    public var lightningPlace: SIMD2<Float>
    /// Loudness of the whole song, 0...1.
    public var loudness: Float
    /// How far the title is across the picture, 0...1, or below 0 when it is hidden.
    public var titleProgress: Float
    /// How strongly the artist name shows.
    public var artistLevel: Float
    /// The artist name's return in the sky.
    public var artistName: NameShowing
    /// The song name's return under the water.
    public var songName: NameShowing
    /// How strongly the credits show, 0...1.
    public var creditsLevel: Float
    /// Brightness of the whole picture, from 0 (dark) to 1.
    public var fade: Float

    public init(
        drops: [Drop] = [],
        lightning: Float = 0,
        lightningPlace: SIMD2<Float> = SIMD2(0.5, 0.8),
        loudness: Float = 0,
        titleProgress: Float = -1,
        artistLevel: Float = 0,
        artistName: NameShowing = NameShowing(),
        songName: NameShowing = NameShowing(),
        creditsLevel: Float = 0,
        fade: Float = 1
    ) {
        self.drops = drops
        self.lightning = lightning
        self.lightningPlace = lightningPlace
        self.loudness = loudness
        self.titleProgress = titleProgress
        self.artistLevel = artistLevel
        self.artistName = artistName
        self.songName = songName
        self.creditsLevel = creditsLevel
        self.fade = fade
    }
}

/// Turns a score into instructions for each frame of the picture. The same score and settings always give
/// the same instructions.
public struct SceneDirector: Sendable {
    /// Seconds the picture takes to fade to dark after the song. With no credits, it ends there.
    static let fadeTime = 3.0
    /// Seconds it runs on after the song when there are credits, for them to be read.
    private static let creditsTime = 8.0
    /// The most drops of ink, and separately of other ripples, in any one second.
    private static let dropsPerSecond = 12
    /// Frames from an earlier wave being let go until it is gone into the horizon.
    private static let waveLife = 54
    /// The ink colours, from the lowest pitch to the highest.
    private static let palette: [SIMD3<Float>] = [
        SIMD3(1, 0.36, 0.04), SIMD3(1, 0.10, 0.36), SIMD3(0.72, 0.16, 1), SIMD3(0.16, 0.5, 1), SIMD3(0.06, 0.95, 0.85),
    ]

    /// Seconds the picture runs on after the song: `tail(for:)` of the settings it was made with.
    public let tail: Double
    public let frameCount: Int
    private let duration: Double
    private var artistStrength: Float = 0
    private var waveCount = 1
    private let title: TitleSchedule
    private var hasTitle = false
    private let artistTurns, songTurns: NameSchedule
    private let waveform: Waveform
    // Worked out in advance, as each depends on what came before it.
    private let drops: [[Drop]]
    private let lightning: [Float]
    private let lightningPlaces: [SIMD2<Float>]
    private let loudness: [Float]

    /// Seconds the picture of a song runs on after it.
    public static func tail(for settings: SceneSettings) -> Double {
        Credits(settings).isEmpty ? fadeTime : creditsTime
    }

    public init(score: Score, settings: SceneSettings) {
        duration = score.duration
        tail = Self.tail(for: settings)
        frameCount = Int(((score.duration + tail) * Double(framesPerSecond)).rounded())
        title = TitleSchedule(duration: score.duration)
        waveform = score.waveform

        let seed = Self.seed(of: score)
        artistTurns = NameSchedule(first: 29, every: 19, duration: score.duration,
                                   x: 0.40...0.60, y: 0.84...0.87, seed: seed &+ 3)
        songTurns = NameSchedule(first: 39, every: 29, duration: score.duration,
                                 x: 0.40...0.60, y: 0.24...0.34, seed: seed &+ 4)
        var drops = [[Drop]](repeating: [], count: frameCount)
        Self.addNoteDrops(score, noteDetail: settings.noteDetail, seed: seed, to: &drops)
        Self.addHitDrops(score, seed: seed &+ 1, to: &drops)
        self.drops = drops
        (lightning, lightningPlaces) = Self.lightning(score, frameCount: frameCount, seed: seed &+ 2)
        loudness = Self.curves(score, frameCount: frameCount)
        updateLook(settings: settings)
    }

    /// Takes up the artist strength, whether there is a title, and the number of waves, without working out the
    /// rest of the picture again. Its length, and so whether it ends with credits, stays as it was made.
    public mutating func updateLook(settings: SceneSettings) {
        waveCount = min(max(settings.waveCount, SceneSettings.waveCounts.lowerBound),
                        SceneSettings.waveCounts.upperBound)
        artistStrength = Float(settings.artistStrength)
        hasTitle = !settings.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The instructions for a frame. Frames may be asked for in any order.
    public func state(frame: Int) -> FrameState {
        let index = min(max(frame, 0), frameCount - 1)
        let time = Double(index) / Double(framesPerSecond)
        // The names keep out of the title's way, when there is a title.
        let crossings = hasTitle ? title.crossings : []
        return FrameState(
            drops: index == frame ? drops[index] : [],
            lightning: lightning[index],
            lightningPlace: lightningPlaces[index],
            loudness: loudness[index],
            titleProgress: title.progress(at: time),
            artistLevel: artistLevel(at: time),
            artistName: artistTurns.showing(at: time, avoiding: crossings),
            songName: songTurns.showing(at: time, avoiding: crossings),
            creditsLevel: creditsLevel(at: time),
            fade: fade(at: time)
        )
    }

    /// The lines on the horizon for a frame: the current sound, and then ever earlier waves, each still showing
    /// the sound as it was when it was let go. With no sound kept there are none.
    ///
    /// Apart from `state`, as they are far bigger than all else about a frame, and only a picture needs them.
    public func waves(frame: Int) -> [Wave] {
        guard !waveform.samples.isEmpty else { return [] }
        let now = min(max(frame, 0), frameCount - 1)
        func sound(at frame: Int) -> [Float] { waveform.window(at: Double(frame) / Double(framesPerSecond)) }
        var waves = [Wave(points: sound(at: now))]

        // Earlier ones are let go at frames `number * waveLife / earlier`, so that no more than `earlier` of them
        // are on their way at once.
        let earlier = waveCount - 1
        guard earlier > 0, now > 0 else { return waves }
        // The last let go before this frame, and back from there.
        var number = (now * earlier - 1) / Self.waveLife
        while number >= 0 {
            let released = number * Self.waveLife / earlier
            guard now - released < Self.waveLife else { break }
            let points = sound(at: released)
            // One let go in silence does not show, and one let go in near silence only faintly.
            let peak = points.reduce(0) { max($0, abs($1)) }
            let strength = Float(smoothstep(0, 0.15, Double(peak)))
            if strength > 0 {
                let age = Float(now - released) / Float(Self.waveLife)
                waves.append(Wave(points: points, age: age, strength: strength))
            }
            number -= 1
        }
        return waves
    }

    private var hasCredits: Bool { tail > Self.fadeTime }

    /// The time of the last frame.
    private var lastTime: Double { Double(frameCount - 1) / Double(framesPerSecond) }

    /// Full until the song ends, then down to dark over the next 3 s.
    private func fade(at time: Double) -> Float {
        Float(1 - smoothstep(duration, lastTime - (tail - Self.fadeTime), time))
    }

    /// With no title to make way for, the artist name stays. Credits say it again, so before them it goes, over the
    /// song's last second.
    private func artistLevel(at time: Double) -> Float {
        let level = artistStrength * (hasTitle ? title.artistVisibility(at: time) : 1)
        return hasCredits ? level * Float(1 - smoothstep(duration - 1, duration, time)) : level
    }

    /// In as the picture fades, held for 4 s, and out over the last second.
    private func creditsLevel(at time: Double) -> Float {
        guard hasCredits else { return 0 }
        let since = time - duration
        let come = smoothstep(0, Self.fadeTime, since)
        // Gone on the last frame itself, which may be a little short of 8 s after the song.
        let gone = smoothstep(Self.creditsTime - 1, lastTime - duration, since)
        return Float(come * (1 - gone))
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
            // Drawn for hidden notes too, so that showing more of them leaves the others' depth, and their place within
            // their column, as they were. The columns themselves may move.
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

    /// The ink colour for a column's place across the picture, from 0 (the leftmost) to 1.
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

    /// Loudness on every frame, eased so that nothing jumps.
    static func curves(_ score: Score, frameCount: Int) -> [Float] {
        var loudness: [Float] = []
        loudness.reserveCapacity(frameCount)

        // The share of the remaining distance covered each frame.
        let ease = 3 / Float(framesPerSecond)
        var volume: Float = 0
        for frame in 0..<frameCount {
            let time = Double(frame) / Double(framesPerSecond)
            // The score's curve holds its last value, but the song is silent once it has ended.
            volume += ((time < score.duration ? score.loudness(at: time) : 0) - volume) * ease
            loudness.append(volume)
        }
        return loudness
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
