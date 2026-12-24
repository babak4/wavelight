import Foundation
import Testing
import WaveCore

@Suite struct SceneDirectorTests {
    @Test func notesFillTheWidth() {
        // Unevenly spaced pitches, in a narrow range.
        let pitches: [Double] = [50, 51, 55, 62, 63]
        let notes = (0..<200).map { note(1 + Double($0) / 4, pitch: pitches[$0 % 5]) }
        let shown = drops(SceneDirector(score: Score(duration: 60, notes: notes), settings: SceneSettings()))
        #expect(shown.count == 200)
        for (index, drop) in shown.enumerated() {
            let column = Double(index % 5)
            #expect(drop.x > 0.03 + 0.94 * column / 5 && drop.x < 0.03 + 0.94 * (column + 1) / 5)
        }
        let low = shown[0].colour, high = shown[4].colour
        #expect(low.x > low.y && low.x > low.z)
        #expect(high.x < high.y && high.x < high.z)
    }

    @Test func aSingleNoteUsesTheWholeWidth() {
        let notes = (1...100).map { note(Double($0)) }
        let shown = drops(SceneDirector(score: Score(duration: 110, notes: notes), settings: SceneSettings()))
        #expect(shown.map(\.x).min()! < 0.25 && shown.map(\.x).max()! > 0.75)
        #expect(Set(shown.map(\.colour)).count == 1)
    }

    @Test func crowdedOutNotesLeaveNoGap() {
        // 40 is always the weakest in a second that is already full, yet often enough not to be rare.
        let notes = (0..<20).flatMap { second -> [NoteEvent] in
            let start = Double(second)
            let full = (0..<12).map { note(start + Double($0) / 13, pitch: $0 % 2 == 0 ? 60 : 70) }
            return full + [0.95, 0.96].map { note(start + $0, pitch: 40, strength: 0.1) }
        }
        let shown = drops(SceneDirector(score: Score(duration: 21, notes: notes), settings: SceneSettings()))
        #expect(shown.map(\.x).min()! < 0.25)
    }

    @Test func limitsCrowding() {
        // Strengths in a scrambled order, so that the strongest are not simply the first or the last.
        let notes = (0..<40).map { note(10 + Double($0) / 41, strength: 0.2 + Float($0 * 17 % 40) / 50) }
        let strongest = notes.sorted { $0.strength > $1.strength }.prefix(12).sorted { $0.time < $1.time }

        let kept = drops(SceneDirector(score: Score(duration: 20, notes: notes), settings: SceneSettings()))
        let alone = drops(SceneDirector(score: Score(duration: 20, notes: strongest), settings: SceneSettings()))

        #expect(kept.count == 12)
        #expect(kept.map(\.amount) == alone.map(\.amount))
    }

    @Test func limitsEverySlidingSecond() {
        var random = SeededRandom(seed: 1)
        let notes = (0..<600).map { note(Double($0) / 40, strength: Float(random.next())) }

        let director = SceneDirector(score: Score(duration: 15, notes: notes), settings: SceneSettings())
        let counts = states(director).map(\.drops.count)

        for start in 0..<(counts.count - 60) {
            #expect(counts[start..<(start + 60)].reduce(0, +) <= 12)
        }
        // A note is only left out where some second around it is already full.
        let asked = notes.reduce(into: [Int](repeating: 0, count: counts.count)) {
            $0[Int(($1.time * 60).rounded())] += 1
        }
        for frame in counts.indices where counts[frame] < asked[frame] {
            let starts = max(frame - 59, 0)...min(frame, counts.count - 60)
            #expect(starts.contains { counts[$0..<($0 + 60)].reduce(0, +) == 12 })
        }
        #expect(counts.reduce(0, +) > 100)
    }

    @Test func hidesUnclearNotes() {
        let score = Score(duration: 10, notes: [note(1, clarity: 0.4), note(2, clarity: 0.6), note(3, clarity: 0.9)])

        let usual = drops(SceneDirector(score: score, settings: SceneSettings(noteDetail: 0.5)))
        let clearest = drops(SceneDirector(score: score, settings: SceneSettings(noteDetail: 0.2)))
        let all = drops(SceneDirector(score: score, settings: SceneSettings(noteDetail: 1)))

        #expect(usual.count == 2 && clearest.count == 1 && all.count == 3)
        // Showing more notes leaves the others' depth and place within their column as they were. These are all one
        // pitch, with the one column, so they do not move at all.
        #expect(Array(all.suffix(2)) == usual)
        #expect(all.last == clearest.first)
    }

    @Test func otherHitsOnlyRipple() {
        let hits = (0..<40).map { HitEvent(time: 5 + Double($0) / 41, strength: 1) }
        let notes = (0..<40).map { note(5 + Double($0) / 41) }

        let director = SceneDirector(score: Score(duration: 10, notes: notes, hits: hits), settings: SceneSettings())
        let ripples = drops(director).filter { !$0.isInk }
        let ink = drops(director).filter(\.isInk)

        #expect(ripples.count == 12 && ink.count == 12)
        #expect(ripples.map(\.radius).max()! < ink.map(\.radius).min()!)
        #expect(ripples.map(\.amount).max()! < ink.map(\.amount).min()!)
        #expect(Set(ripples.map(\.x)).count == 12)
        #expect(states(director).allSatisfy { $0.lightning == 0 })
    }

    @Test func spreadsDropsNearAndFar() {
        let notes = (1...100).map { note(Double($0)) }
        let distances = drops(SceneDirector(score: Score(duration: 110, notes: notes), settings: SceneSettings()))
            .map(\.distance)
        let shifted = notes.map { note($0.time + 0.5) }
        let others = drops(SceneDirector(score: Score(duration: 110, notes: shifted), settings: SceneSettings()))
            .map(\.distance)

        #expect(distances.allSatisfy { $0 >= 0.12 && $0 <= 0.86 })
        #expect(distances.min()! < 0.25 && distances.max()! > 0.75)
        #expect(distances != others)
    }

    @Test(arguments: [2, 3, 4, 8, 16])
    func lightningIsSafe(perSecond: Int) {
        let kicks = (0..<(10 * perSecond)).map { HitEvent(time: 1 + Double($0) / Double(perSecond), strength: 1) }

        let director = SceneDirector(score: Score(duration: 15, kicks: kicks), settings: SceneSettings())
        let light = states(director).map(\.lightning)
        let peaks = flashPeaks(light)

        expectAtMostThreeASecond(peaks)
        #expect(light.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(light[0..<60].allSatisfy { $0 == 0 })
        #expect(light[60] > 0.1 && light[61] > 0.7)
        if perSecond <= 3 {
            // Slow enough for every drum to flash.
            #expect(peaks.count == 10 * perSecond)
        } else {
            // One flash, then a steady glow for as long as the drums go on.
            #expect(peaks.count == 1)
            #expect(light[120..<600].allSatisfy { $0 > 0.3 && $0 < 0.6 })
        }
        #expect(light[800] < 0.01)
    }

    // The mockup's pickup and downbeat, and then a softer second hit.
    @Test(arguments: [(0.75, 1.0), (1.0, 0.6)] as [(Float, Float)])
    func aPairOfDrumsFlashesTwice(first: Float, second: Float) {
        func light(_ kicks: [HitEvent]) -> [Float] {
            states(SceneDirector(score: Score(duration: 5, kicks: kicks), settings: SceneSettings())).map(\.lightning)
        }
        let early = HitEvent(time: 1, strength: first), late = HitEvent(time: 1 + 17.0 / 60, strength: second)

        let pair = light([early, late])

        #expect(flashPeaks(pair) == [61, 78])
        #expect(pair[61] == light([early])[61])
        #expect(pair[78] == light([late])[78])
    }

    @Test func aFourthFlashInASecondIsMerged() {
        let kicks = [0, 25, 50, 59].map { HitEvent(time: 1 + Double($0) / 60, strength: 1) }

        let director = SceneDirector(score: Score(duration: 5, kicks: kicks), settings: SceneSettings())

        #expect(flashPeaks(states(director).map(\.lightning)) == [61, 86, 111])
    }

    @Test(arguments: 1...8 as ClosedRange<UInt64>)
    func unevenDrumsAreSafe(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        var time = 0.0
        var kicks: [HitEvent] = []
        while time < 100 {
            time += 0.05 + 0.6 * random.next() * random.next()
            kicks.append(HitEvent(time: time, strength: Float(random.next())))
        }

        let director = SceneDirector(score: Score(duration: 100, kicks: kicks), settings: SceneSettings())
        let peaks = flashPeaks(states(director).map(\.lightning))

        expectAtMostThreeASecond(peaks)
        #expect(peaks.count > 30)
    }

    @Test func lightningMovesBetweenFlashes() {
        let kicks = (1...20).map { HitEvent(time: Double($0), strength: 1) }

        let director = SceneDirector(score: Score(duration: 25, kicks: kicks), settings: SceneSettings())
        let places = (1...20).map { director.state(frame: $0 * 60).lightningPlace }

        #expect(places.allSatisfy { $0.x >= 0.15 && $0.x <= 0.85 && $0.y >= 0.74 && $0.y <= 0.88 })
        #expect(Set(places).count == 20)
        #expect(director.state(frame: 90).lightningPlace == places[0])
    }

    @Test func titleTimes() {
        let long = SceneDirector(score: Score(duration: 300), settings: SceneSettings())
        let short = SceneDirector(score: Score(duration: 50), settings: SceneSettings())

        for (frame, state) in states(long).enumerated() {
            let time = Double(frame) / 60
            let crossing = (3...17).contains(time) || (281...295).contains(time)
            #expect((state.titleProgress >= 0) == crossing, "at \(time) s")
        }
        #expect(long.state(frame: 3 * 60).titleProgress == 0)
        #expect(long.state(frame: 10 * 60).titleProgress == 0.5)
        #expect(long.state(frame: 17 * 60).titleProgress == 1)
        #expect(long.state(frame: 281 * 60).titleProgress == 0)
        #expect(long.state(frame: 295 * 60).titleProgress == 1)
        #expect(states(short).map(\.titleProgress).filter { $0 == 0 }.count == 1)
        #expect(states(short).count { $0.titleProgress >= 0 } == 14 * 60 + 1)
    }

    @Test(arguments: [10.0, 13, 15, 20])
    func shortSongsSeeTheWholeTitleOrNone(duration: Double) {
        let director = SceneDirector(score: Score(duration: duration), settings: SceneSettings(title: "Slow Meridian"))
        let progress = states(director).map(\.titleProgress).filter { $0 >= 0 }

        if duration < 12 {
            #expect(progress.isEmpty)
            // Up to its last second, in which the name makes way for the credits.
            #expect(states(director)[...((Int(duration) - 1) * 60)].allSatisfy { $0.artistLevel == 0.5 })
        } else {
            #expect(progress.first == 0 && progress.last == 1)
            #expect(progress.count == 14 * 60 + 1)
        }
    }

    @Test(arguments: ["", "  "])
    func artistStaysWithoutATitle(title: String) {
        let director = SceneDirector(score: Score(duration: 100), settings: SceneSettings(title: title))

        #expect(states(director).allSatisfy { $0.artistLevel == 0.5 })
    }

    @Test func artistMakesWay() {
        let settings = SceneSettings(title: "Slow Meridian", artistStrength: 0.7)
        let director = SceneDirector(score: Score(duration: 300), settings: settings)
        let midScreen = states(director).filter { $0.titleProgress > 0.25 && $0.titleProgress < 0.8 }

        #expect(!midScreen.isEmpty)
        #expect(midScreen.allSatisfy { $0.artistLevel == 0 })
        #expect(director.state(frame: 60 * 60).artistLevel == 0.7)
        expectSmooth(states(director).map(\.artistLevel), step: 0.02)
    }

    @Test func quietScoreIsCalm() {
        let states = states(SceneDirector(score: Score(duration: 30), settings: SceneSettings()))

        #expect(states.allSatisfy { $0.drops.isEmpty && $0.lightning == 0 })
        #expect(states.allSatisfy { $0.loudness == 0 })
        #expect(states[10 * 60].titleProgress == 0.5)
        #expect(states[11 * 60].titleProgress > states[10 * 60].titleProgress)
    }

    @Test func loudnessIsEased() {
        let score = Score(duration: 20, loudness: Array(repeating: 0.6, count: 200))

        let states = states(SceneDirector(score: score, settings: SceneSettings()))

        for frame in [5 * 60, 10 * 60, 15 * 60] {
            #expect(abs(states[frame].loudness - 0.6) < 0.001)
        }
        // Past the song's end it is silent, though the score's curve holds its last value.
        #expect(states.last!.loudness < 0.001)
        expectSmooth(states.map(\.loudness), step: 0.05)
    }

    @Test func theFrontWaveIsTheSound() {
        let score = toneScore()
        let director = SceneDirector(score: score, settings: SceneSettings())

        let front = director.waves(frame: 120)[0]
        #expect(front.points == score.waveform.window(at: 2))
        #expect(front.age == 0 && front.strength == 1)
    }

    @Test func earlierWavesKeepTheirShape() {
        // Rising in pitch, so that no two moments sound alike.
        let chirp = (0..<5 * Waveform.rate).map { index -> Int16 in
            let time = Double(index) / Double(Waveform.rate)
            return Int16(8000 * sin(2 * .pi * (110 + 40 * time) * time))
        }
        let director = SceneDirector(score: Score(duration: 5, waveform: Waveform(samples: chirp)),
                                     settings: SceneSettings())

        let now = director.waves(frame: 200).dropFirst(), next = director.waves(frame: 201).dropFirst()
        #expect(now.count >= 8)
        for wave in now where wave.age + 1 / 54 < 0.999 {
            #expect(next.contains { $0.points == wave.points && abs($0.age - wave.age - 1 / 54) < 1e-5 },
                    "The wave of age \(wave.age) is gone or changed")
        }
    }

    /// An earlier wave is let go every `54 / (count - 1)` frames, rounded down.
    @Test(arguments: SceneSettings.waveCounts)
    func asManyWavesAsAsked(count: Int) {
        let director = SceneDirector(score: toneScore(), settings: SceneSettings(waveCount: count))
        let releases = Set((0..<200).flatMap { number in count > 1 ? [number * 54 / (count - 1)] : [] })

        for frame in 100...200 {
            let waves = director.waves(frame: frame)
            #expect(waves.count == (releases.contains(frame) ? count - 1 : count), "at frame \(frame)")
            #expect(zip(waves, waves.dropFirst()).allSatisfy { $0.age < $1.age })
            #expect(waves.allSatisfy { $0.age < 1 })
        }
    }

    @Test func startsWithOneWave() {
        let director = SceneDirector(score: toneScore(), settings: SceneSettings())

        #expect(director.waves(frame: 0).count == 1)
    }

    @Test func silenceIsOneLine() {
        let samples = toneScore(seconds: 2).waveform.samples + [Int16](repeating: 0, count: 2 * Waveform.rate)
        let director = SceneDirector(score: Score(duration: 4, waveform: Waveform(samples: samples)),
                                     settings: SceneSettings())

        #expect(director.waves(frame: 119).count > 1)
        for frame in 180..<director.frameCount {
            #expect(director.waves(frame: frame).count == 1, "at frame \(frame)")
        }
    }

    /// A wave let go in near silence shows only faintly.
    @Test func aQuietWaveIsFaint() throws {
        // Two seconds so quiet beside the two after them that a window of them peaks at about 0.075, half of what
        // a wave needs to show in full.
        let samples = (0..<4 * Waveform.rate).map { index -> Int16 in
            let level = index < 2 * Waveform.rate ? 601.0 : 16_000
            return Int16(level * sin(2 * .pi * 110 * Double(index) / Double(Waveform.rate)))
        }
        let director = SceneDirector(score: Score(duration: 4, waveform: Waveform(samples: samples)),
                                     settings: SceneSettings())

        let waves = director.waves(frame: 91)
        let peak = try #require(waves[0].points.map(abs).max())
        #expect(abs(peak - 0.075) < 0.002)
        #expect(waves.count == 10 && waves[0].strength == 1)
        #expect(waves.dropFirst().allSatisfy { abs($0.strength - 0.5) < 0.02 }, "\(waves.map(\.strength))")
    }

    @Test func waveCountTakesEffectAtOnce() {
        var director = SceneDirector(score: toneScore(), settings: SceneSettings())
        let before = director.waves(frame: 120), state = director.state(frame: 120)

        director.updateLook(settings: SceneSettings(waveCount: 3))

        #expect(director.waves(frame: 120).count == 3)
        #expect(director.waves(frame: 120) != before)
        #expect(director.state(frame: 120) == state)

        // A count out of range is held within it.
        director.updateLook(settings: SceneSettings(waveCount: 99))
        #expect(director.waves(frame: 121).count == 10)
        director.updateLook(settings: SceneSettings(waveCount: 0))
        #expect(director.waves(frame: 121).count == 1)
    }

    @Test func noSoundKeptGivesNoWaves() {
        let director = SceneDirector(score: Score(duration: 5), settings: SceneSettings())

        #expect(director.waves(frame: 120).isEmpty)
    }

    /// The names draw their places from sequences of their own, so these are as they were before there were names.
    @Test func dropsAndLightningAreAsBefore() {
        let director = SceneDirector(score: busyScore(), settings: SceneSettings())

        #expect(dropsAndLightningHash(director) == 10_623_720_380_673_423_595)
    }

    @Test func endsDark() {
        let director = SceneDirector(score: Score(duration: 30), settings: SceneSettings())

        #expect(director.frameCount == 33 * 60)
        #expect(director.state(frame: director.frameCount - 1).fade == 0)
        #expect(states(director)[0...(30 * 60)].allSatisfy { $0.fade == 1 })
        expectSmooth(states(director).map(\.fade), step: 0.03)
    }

    @Test func creditsComeAndGo() {
        let director = SceneDirector(score: Score(duration: 30), settings: SceneSettings(title: "Slow Meridian"))
        let states = states(director)

        #expect(director.tail == 8)
        #expect(director.frameCount == 38 * 60)
        #expect(states[0...(30 * 60)].allSatisfy { $0.creditsLevel == 0 })
        #expect(abs(states[31 * 60 + 30].creditsLevel - 0.5) < 1e-5)
        #expect(states[(33 * 60)...(37 * 60)].allSatisfy { $0.creditsLevel == 1 })
        #expect(states.last?.creditsLevel == 0)
        expectSmooth(states.map(\.creditsLevel), step: 0.03)
        // The picture fades in the first 3 s, as it does with nothing to credit.
        #expect(states[0...(30 * 60)].allSatisfy { $0.fade == 1 })
        #expect(states[(33 * 60)...].allSatisfy { $0.fade == 0 })
        expectSmooth(states.map(\.fade), step: 0.03)
    }

    /// Whatever fraction of a frame the song ends on.
    @Test(arguments: [20.004, 20.008, 20.0125])
    func creditsAreGoneByTheLastFrame(duration: Double) {
        let settings = SceneSettings(artist: "Night Ferry")
        let director = SceneDirector(score: Score(duration: duration), settings: settings)

        #expect(director.state(frame: director.frameCount - 1).creditsLevel == 0)
        #expect(director.state(frame: director.frameCount - 1).fade == 0)
    }

    @Test(arguments: [SceneSettings(), SceneSettings(title: " ", artist: "\n", album: "  ", link: "https://")])
    func noCreditsEndsAsBefore(settings: SceneSettings) {
        let director = SceneDirector(score: Score(duration: 30), settings: settings)
        let states = states(director)

        #expect(director.tail == 3)
        #expect(director.frameCount == 33 * 60)
        #expect(states.allSatisfy { $0.creditsLevel == 0 })
        #expect(states[0...(30 * 60)].allSatisfy { $0.fade == 1 })
        #expect(states.last?.fade == 0)
        expectSmooth(states.map(\.fade), step: 0.03)
    }

    /// The faint name on the water is gone before the credits come, so that it is never seen twice.
    @Test(arguments: ["", "Slow Meridian"])
    func artistMakesWayForTheCredits(title: String) {
        let settings = SceneSettings(title: title, artist: "Night Ferry", artistStrength: 0.7)
        let states = states(SceneDirector(score: Score(duration: 30), settings: settings))
        let levels = states.map(\.artistLevel)

        // It goes over the song's last second.
        #expect(levels[29 * 60] == 0.7)
        #expect(abs(levels[29 * 60 + 30] - 0.35) < 1e-5)
        #expect(levels[(30 * 60)...].allSatisfy { $0 == 0 })
        #expect(states.allSatisfy { $0.artistLevel == 0 || $0.creditsLevel == 0 })
        expectSmooth(Array(levels[(29 * 60)...]), step: 0.02)
    }

    @Test(arguments: [15.0, 50, 300])
    func creditsLeaveTheTitleItsTimes(duration: Double) {
        let score = Score(duration: duration)
        let without = states(SceneDirector(score: score, settings: SceneSettings())).map(\.titleProgress)
        let with = states(SceneDirector(score: score, settings: SceneSettings(title: "Slow Meridian")))
            .map(\.titleProgress)

        #expect(Array(with.prefix(without.count)) == without)
        #expect(with.dropFirst(without.count).allSatisfy { $0 == -1 })
    }

    /// Or a picture already under way would end at another time than its sound.
    @Test func theLengthIsFixedWhenMade() {
        var director = SceneDirector(score: Score(duration: 30), settings: SceneSettings())

        director.updateLook(settings: SceneSettings(title: "Slow Meridian", artist: "Night Ferry"))

        #expect(director.tail == 3 && director.frameCount == 33 * 60)
        #expect((0..<director.frameCount).allSatisfy { director.state(frame: $0).creditsLevel == 0 })
    }

    @Test func sameEveryTime() {
        let score = busyScore()

        let first = SceneDirector(score: score, settings: SceneSettings())
        let second = SceneDirector(score: score, settings: SceneSettings())

        let forwards = states(first)
        let backwards = (0..<second.frameCount).reversed().map { second.state(frame: $0) }

        #expect(forwards == backwards.reversed())
        #expect(first.state(frame: 500) == forwards[500])
        for frame in [0, 1, 30, 500, 1200] {
            #expect(first.waves(frame: frame) == second.waves(frame: frame))
        }
    }

    /// Notes, drums, other hits, loudness and sound, all at once.
    private func busyScore() -> Score {
        Score(
            duration: 20,
            notes: (0..<300).map { note(Double($0) / 16, pitch: Double(40 + $0 % 40)) },
            kicks: (0..<60).map { HitEvent(time: Double($0) / 3, strength: 0.9) },
            hits: (0..<80).map { HitEvent(time: Double($0) / 4, strength: 0.5) },
            loudness: (0..<200).map { Float($0 % 7) / 7 },
            waveform: Waveform(samples: (0..<20 * Waveform.rate).map { Int16($0 * 37 % 4001 - 2000) }))
    }

    /// An FNV-1a hash, a number at a time, of every frame's drops and lightning.
    private func dropsAndLightningHash(_ director: SceneDirector) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: Double) {
            hash = (hash ^ value.bitPattern) &* 0x100_0000_01B3
        }
        for state in states(director) {
            mix(Double(state.drops.count))
            for drop in state.drops {
                mix(drop.x)
                mix(drop.distance)
                for value in [drop.radius, drop.amount, drop.colour.x, drop.colour.y, drop.colour.z] {
                    mix(Double(value))
                }
                mix(drop.isInk ? 1 : 0)
            }
            mix(Double(state.lightning))
            mix(Double(state.lightningPlace.x))
            mix(Double(state.lightningPlace.y))
        }
        return hash
    }

    /// A steady 110 Hz tone.
    private func toneScore(seconds: Int = 5) -> Score {
        let tone = (0..<seconds * Waveform.rate).map {
            Int16(8000 * sin(2 * .pi * 110 * Double($0) / Double(Waveform.rate)))
        }
        return Score(duration: Double(seconds), waveform: Waveform(samples: tone))
    }

    private func note(_ time: Double, pitch: Double = 60, strength: Float = 0.8, clarity: Float = 1) -> NoteEvent {
        NoteEvent(time: time, duration: 0.2, pitch: pitch, strength: strength, clarity: clarity)
    }

    private func states(_ director: SceneDirector) -> [FrameState] {
        (0..<director.frameCount).map { director.state(frame: $0) }
    }

    private func drops(_ director: SceneDirector) -> [Drop] {
        states(director).flatMap(\.drops)
    }

    /// The frames at which the flashes peak. A flash is a rise of at least 0.1 and then a fall of as much.
    private func flashPeaks(_ light: [Float]) -> [Int] {
        var peaks: [Int] = []
        var rising = false
        var low: Float = 0, high: Float = 0
        var highFrame = 0
        for (frame, value) in light.enumerated() {
            if !rising {
                low = min(low, value)
                guard value >= low + 0.1 else { continue }
                rising = true
                (high, highFrame) = (value, frame)
            } else if value > high {
                (high, highFrame) = (value, frame)
            } else if value <= high - 0.1 {
                peaks.append(highFrame)
                rising = false
                low = value
            }
        }
        return peaks
    }

    private func expectAtMostThreeASecond(_ peaks: [Int]) {
        for (first, fourth) in zip(peaks, peaks.dropFirst(3)) {
            #expect(fourth - first >= 60, "four flashes from frame \(first) to \(fourth)")
        }
    }

    private func expectSmooth(_ values: [Float], step: Float) {
        #expect(zip(values, values.dropFirst()).allSatisfy { abs($1 - $0) <= step })
    }
}
