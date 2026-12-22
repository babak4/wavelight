import Foundation
import Testing
import WaveCore
import WaveTestSupport
@testable import WaveAnalysis

/// How well the found events agree with the true ones, within 30 ms.
private func score(_ found: [HitEvent], _ truth: [HitEvent]) -> Match {
    match(found.map(\.time), truth.map(\.time), within: 0.03)
}

/// A kick every half second: a sine that glides from one frequency to another and dies away, over a
/// bass tone that never stops if one is asked for. Every other kick is played at `soft` times the level.
private func kicks(from: Double, to: Double, sweep: Double, decay: Double, over bass: Double = 0,
                   soft: Double = 1) -> (samples: [Float], times: [Double]) {
    var samples = (0..<48_000 * 9).map { Float(bass * sin(2 * .pi * 55 * Double($0) / 48_000)) }
    let times = (0..<14).map { 0.5 + 0.5037 * Double($0) }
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
    let found = detectHits(song.samples).kicks
    #expect(found.count == song.times.count)
    for (number, kick) in found.enumerated() {
        #expect(abs(kick.strength - (number % 2 == 0 ? 1 : 0.5)) < 0.1, "kick at \(kick.time)")
    }
}

@Test func bassIsNotAKick() {
    #expect(detectHits(TestSong.kickOverBass(withKick: false).samples).kicks.isEmpty)
}

@Test func noDrumsNoLightning() {
    #expect(detectHits(TestSong.padsOnly().samples).kicks.isEmpty)
    #expect(detectHits(TestSong.sequence().samples).kicks.isEmpty)
}

@Test func findsHats() {
    let song = TestSong.hats()
    let found = detectHits(song.samples)
    #expect(Double(score(found.hits, song.truth.hits).found) >= 0.9 * Double(song.truth.hits.count))
    #expect(score(found.hits, song.truth.hits).extra == 0)
    #expect(found.kicks.isEmpty)
}

/// Fourteen notes of 0.35 s, a sine or the first eight harmonics of a sawtooth.
private func notes(_ frequency: Double, saw: Bool, attack: Double) -> [Float] {
    var samples = [Float](repeating: 0, count: 48_000 * 9)
    for number in 0..<14 {
        let first = Int((0.5 + 0.5037 * Double(number)) * 48_000)
        for index in 0..<17_000 {
            let time = Double(index) / 48_000
            let harmonics = saw ? 1...8 : 1...1
            let wave = harmonics.reduce(0.0) { $0 + sin(2 * .pi * frequency * Double($1) * time) / Double($1) }
            let level = min(time / attack, 1) * min((17_000.0 / 48_000 - time) / 0.02, 1)
            samples[first + index] += Float(0.4 * (saw ? 0.6 : 1) * level * wave)
        }
    }
    return samples
}

/// The bottom of this range is under two cycles long in 40 ms.
@Test(arguments: [31.0, 33, 37, 41.2, 46.2, 49, 55])
func lowNotesAreNotKicks(frequency: Double) {
    for saw in [false, true] {
        for attack in [0.003, 0.02] {
            let found = detectHits(notes(frequency, saw: saw, attack: attack)).kicks
            #expect(found.isEmpty, "saw: \(saw), attack: \(attack)")
        }
    }
}

/// Each note is still dying away, over 0.2 s, when the next begins.
@Test(arguments: [[31.0, 41.2, 36.7, 46.2], [41.2, 55, 49, 61.7]])
func overlappingLowSinesAreNotKicks(line: [Double]) {
    var samples = [Float](repeating: 0, count: 48_000 * 9)
    for number in 0..<16 {
        let first = Int((0.3 + 0.5 * Double(number)) * 48_000)
        for index in 0..<33_600 {
            let time = Double(index) / 48_000
            let level = 0.3 * min(time / 0.005, 1) * min((0.7 - time) / 0.2, 1)
            samples[first + index] += Float(level * sin(2 * .pi * line[number % line.count] * time))
        }
    }
    #expect(detectHits(samples).kicks.isEmpty)
}

/// Falls of 3.5 to 6 semitones, quickly and slowly.
@Test(arguments: [(55.0, 45.0), (60, 48), (65, 49), (70, 50)], [0.02, 0.05, 0.08])
func findsKicksThatFallOnlyALittle(pitches: (from: Double, to: Double), sweep: Double) {
    let song = kicks(from: pitches.from, to: pitches.to, sweep: sweep, decay: 0.4)
    let found = match(detectHits(song.samples).kicks.map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
}

@Test func pitchedSoundsMakeNoHits() {
    #expect(detectHits(TestSong.sequence().samples).hits.isEmpty)
    #expect(detectHits(TestSong.padsOnly().samples).hits.isEmpty)
}

@Test(arguments: [
    (from: 65.0, to: 49.0, sweep: 0.06, decay: 0.45),  // long, 808-like, with little sweep
    (from: 180.0, to: 60.0, sweep: 0.02, decay: 0.08),  // short and clicky
    (from: 250.0, to: 55.0, sweep: 0.03, decay: 0.2),  // starts high and falls fast
])
func findsOtherSortsOfKick(from: Double, to: Double, sweep: Double, decay: Double) {
    let song = kicks(from: from, to: to, sweep: sweep, decay: decay)
    let found = match(detectHits(song.samples).kicks.map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
}

/// The two low tones swell and fade ten times a second, which must not pass for more kicks.
@Test func beatingAgainstABassToneMakesNoKicks() {
    let song = kicks(from: 90, to: 45, sweep: 0.05, decay: 1, over: 0.1)
    let found = match(detectHits(song.samples).kicks.map(\.time), song.times, within: 0.03)
    #expect(found.missed == 0)
    #expect(found.extra == 0)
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
