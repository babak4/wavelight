import Foundation
import Testing
import WaveCore
import WaveTestSupport
@testable import WaveAnalysis

/// How well the found events agree with the true ones, within 30 ms.
private func score(_ found: [HitEvent], _ truth: [HitEvent]) -> Match {
    match(found.map(\.time), truth.map(\.time), within: 0.03)
}

/// Kicks half a second apart: a sine that glides from one frequency to another and dies away, over a
/// bass tone that never stops if one is asked for. Every other kick is played at `soft` times the level.
private func kicks(from: Double, to: Double, sweep: Double, decay: Double, over bass: Double = 0,
                   soft: Double = 1) -> (samples: [Float], times: [Double]) {
    let times = (0..<6).map { 0.5 + 0.5037 * Double($0) }
    var samples = (0..<48_000 * 5).map { Float(bass * sin(2 * .pi * 55 * Double($0) / 48_000)) }
    for (number, start) in times.enumerated() {
        var cycles = 0.0
        let first = Int((start * 48_000).rounded())
        for index in 0..<Int(decay * 48_000) {
            let time = Double(index) / 48_000
            cycles += from * pow(to / from, min(time / sweep, 1)) / 48_000
            let level = (number % 2 == 0 ? 0.6 : 0.6 * soft) * pow(0.001 / 0.6, time / decay)
            samples[first + index] += Float(level * sin(2 * .pi * cycles))
        }
    }
    return (samples, times)
}

@Test func findsKicks() {
    let song = TestSong.kickOverBass()
    let found = score(detectHits(song.samples).kicks, song.truth.kicks)
    #expect(Double(found.found) >= 0.9 * Double(song.truth.kicks.count))
    #expect(found.extra == 0)
}

@Test func ratesKicksAgainstTheStrongest() {
    let song = kicks(from: 120, to: 42, sweep: 0.09, decay: 0.32, soft: 0.5)
    let found = detectKicks(song.samples)
    #expect(found.count == song.times.count)
    for (number, kick) in found.enumerated() {
        #expect(abs(kick.strength - (number % 2 == 0 ? 1 : 0.5)) < 0.1, "kick at \(kick.time)")
    }
}

@Test func bassIsNotAKick() {
    #expect(detectHits(TestSong.kickOverBass(withKick: false).samples).kicks.isEmpty)
}

/// Nor do their pitched sounds make hits of the other kind.
@Test func noDrumsNoLightning() {
    for song in [TestSong.padsOnly(), TestSong.sequence()] {
        let found = detectHits(song.samples)
        #expect(found.kicks.isEmpty)
        #expect(found.hits.isEmpty)
    }
}

@Test func findsHats() {
    let song = TestSong.hats()
    let found = detectHits(song.samples)
    #expect(Double(score(found.hits, song.truth.hits).found) >= 0.9 * Double(song.truth.hits.count))
    #expect(score(found.hits, song.truth.hits).extra == 0)
    #expect(found.kicks.isEmpty)
}

/// Six bass notes, `spacing` apart, taking their pitches from `line` in turn. `partials` are the
/// strengths of the harmonics. They are added to `background`, which sets how long the song is.
private func bass(_ line: [Double], partials: [Double] = [0.4], length: Double = 0.35, attack: Double = 0.005,
                  release: Double = 0.02, from start: Double = 0.5, spacing: Double = 0.5037,
                  over background: [Float] = [Float](repeating: 0, count: 48_000 * 4)) -> [Float] {
    var samples = background
    for number in 0..<6 {
        let first = Int((start + spacing * Double(number)) * 48_000)
        for index in 0..<Int(length * 48_000) {
            let time = Double(index) / 48_000
            var wave = 0.0
            for (harmonic, strength) in partials.enumerated() {
                wave += strength * sin(2 * .pi * line[number % line.count] * Double(harmonic + 1) * time)
            }
            samples[first + index] += Float(min(time / attack, 1) * min((length - time) / release, 1) * wave)
        }
    }
    return samples
}

/// The first eight harmonics of a sawtooth.
private let saw = (1...8).map { 0.24 / Double($0) }

/// The bottom of this range is under two cycles long in 40 ms.
@Test(arguments: [31.0, 33, 37, 41.2, 46.2, 49, 55])
func lowNotesAreNotKicks(frequency: Double) {
    for partials in [[0.4], saw] {
        for attack in [0.003, 0.02] {
            let found = detectKicks(bass([frequency], partials: partials, attack: attack))
            #expect(found.isEmpty, "partials: \(partials.count), attack: \(attack)")
        }
    }
}

/// Each note is still dying away when the next begins.
@Test(arguments: [[0.3], saw, [0.15, 0.18]])
func legatoBassMakesNoKicks(partials: [Double]) {
    for line in [[32.7, 38.9, 43.65, 49], [41.2, 55, 36.7, 61.7]] {
        let song = bass(line, partials: partials, length: 0.7, release: 0.2)
        #expect(detectKicks(song).isEmpty, "line: \(line)")
    }
}

/// With something else sounding there is no silence to begin from.
@Test(arguments: [32.7, 38.9])
func bassOverOtherSoundMakesNoKicks(frequency: Double) {
    let tone = (0..<48_000 * 4).map { Float(0.05 * sin(2 * .pi * 220 * Double($0) / 48_000)) }
    let pads = Array(TestSong.padsOnly().samples.prefix(48_000 * 4))
    for background in [tone, pads] {
        #expect(detectKicks(bass([frequency], partials: saw, over: background)).isEmpty)
    }
}

/// The same note again while it is still dying away.
@Test func repeatedOverlappingNotesMakeNoKicks() {
    let song = bass([55], partials: saw, length: 0.7, release: 0.2, spacing: 0.5)
    #expect(detectKicks(song).isEmpty)
}

/// A bass note on every off-beat, ending 34 ms before the next kick.
@Test(arguments: [(120.0, 42.0, 0.09, 0.32), (100, 50, 0.05, 0.3)])
func findsKicksBetweenBassNotes(from: Double, to: Double, sweep: Double, decay: Double) {
    let song = kicks(from: from, to: to, sweep: sweep, decay: decay)
    for line in [[55], [41.2, 55, 49, 61.7]] {
        let mix = bass(line, partials: saw, length: 0.22, from: 0.75, over: song.samples)
        let found = match(detectKicks(mix).map(\.time), song.times, within: 0.03)
        #expect(found.missed == 0, "line: \(line)")
        #expect(found.extra == 0, "line: \(line)")
    }
}

/// Falls of 3.5 to 6 semitones, quickly and slowly.
@Test(arguments: [(55.0, 45.0), (60, 48), (65, 49), (70, 50)], [0.02, 0.05, 0.08])
func findsKicksThatFallOnlyALittle(pitches: (from: Double, to: Double), sweep: Double) {
    let song = kicks(from: pitches.from, to: pitches.to, sweep: sweep, decay: 0.4)
    let found = match(detectKicks(song.samples).map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
}

@Test(arguments: [
    (from: 65.0, to: 49.0, sweep: 0.06, decay: 0.45),  // long, 808-like, with little sweep
    (from: 180.0, to: 60.0, sweep: 0.02, decay: 0.08),  // short and clicky
    (from: 250.0, to: 55.0, sweep: 0.03, decay: 0.2),  // starts high and falls fast
])
func findsOtherSortsOfKick(from: Double, to: Double, sweep: Double, decay: Double) {
    let song = kicks(from: from, to: to, sweep: sweep, decay: decay)
    let found = match(detectKicks(song.samples).map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
}

/// The two low tones swell and fade ten times a second, which must not pass for more kicks.
@Test func beatingAgainstABassToneMakesNoKicks() {
    let song = kicks(from: 90, to: 45, sweep: 0.05, decay: 1, over: 0.1)
    let found = match(detectKicks(song.samples).map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
}

/// Clicks, and noise that dies away over 20 to 300 ms, starting at once or over 5 ms, wherever they fall between
/// the frames of the spectrogram. The picture for each is then drawn no more than half a frame out.
@Test(arguments: [(0.002, 0.0), (0.02, 0), (0.08, 0), (0.3, 0), (0.08, 0.005)])
func timesHitsToWithinHalfAFrame(length: Double, attack: Double) throws {
    var random = SeededRandom(seed: 9)
    let burst = (0..<Int((length + attack) * 48_000)).map { index -> Float in
        let time = Double(index) / 48_000
        let level = time < attack ? time / attack : exp(-6.9 * (time - attack) / length)
        return Float(0.5 * level * (random.next() * 2 - 1))
    }
    for offset in stride(from: 0, to: 480, by: 60) {
        var samples = [Float](repeating: 0, count: 48_000 * 3)
        let starts = [24_000, 60_000, 96_000].map { $0 + offset }
        for start in starts { samples.replaceSubrange(start..<start + burst.count, with: burst) }

        let found = detectHits(samples).hits.map(\.time)
        try #require(found.count == starts.count)
        for (time, start) in zip(found, starts) {
            #expect(abs(time - Double(start) / 48_000) < 1.0 / 120, "offset: \(offset)")
        }
    }
}

@Test func quietHissMakesNothing() {
    var random = SeededRandom(seed: 4)
    let hiss = (0..<48_000 * 10).map { _ in Float(random.next() * 2 - 1) * 0.0055 }
    let found = detectHits(hiss)
    #expect(found.kicks.isEmpty)
    #expect(found.hits.isEmpty)
}

@Test func aNoteCutOffByTheEndOfABlockIsNotAKick() {
    var samples = [Float](repeating: 0, count: 48_000)
    for index in 45_600..<48_000 { samples[index] = 0.3 * Float(sin(2 * .pi * 55 * Double(index) / 48_000)) }
    #expect(detectHits(samples).kicks.isEmpty)
}

@Test func nothingComesFromNothing() {
    let found = detectHits([])
    #expect(found.kicks.isEmpty)
    #expect(found.hits.isEmpty)
}
