import Foundation
import Testing
import WaveCore
import WaveTestSupport
@testable import WaveAnalysis

/// What the app shows as it starts: it hides notes less clear than this.
private func shown(_ notes: [NoteEvent]) -> [NoteEvent] {
    notes.filter { $0.clarity >= 0.5 }
}

/// The found note that starts within 30 ms of `note`, the nearest in pitch if several do.
private func partner(of note: NoteEvent, in found: [NoteEvent]) -> NoteEvent? {
    found.filter { abs($0.time - note.time) <= 0.03 }
        .min { abs($0.pitch - note.pitch) < abs($1.pitch - note.pitch) }
}

@Test func findsTheSequence() {
    let truth = TestSong.sequence().truth.notes
    let found = shown(detectNotes(TestSong.sequence().samples))
    let paired = match(found.map(\.time), truth.map(\.time), within: 0.03)
    #expect(Double(paired.found) >= 0.9 * Double(truth.count))
    #expect(Double(paired.extra) < 0.1 * Double(truth.count))
    let inTune = truth.filter { note in
        partner(of: note, in: found).map { abs($0.pitch - note.pitch) <= 1 } ?? false
    }
    #expect(Double(inTune.count) >= 0.85 * Double(truth.count))
}

@Test func findsPluckedBass() {
    let song = TestSong.kickOverBass()
    let found = shown(detectNotes(song.samples))
    let paired = match(found.map(\.time), song.truth.notes.map(\.time), within: 0.03)
    #expect(Double(paired.found) >= 0.9 * Double(song.truth.notes.count))
}

@Test func echoesAreWeaker() {
    let song = TestSong.kickOverBass()
    let found = shown(detectNotes(song.samples))
    // The echoes are listed in the order of the notes they repeat.
    let pairs = zip(song.truth.notes, song.echoes).compactMap { note, echo -> (NoteEvent, NoteEvent)? in
        guard let first = partner(of: note, in: found), let second = partner(of: echo, in: found) else { return nil }
        return (first, second)
    }
    #expect(pairs.count * 2 >= song.echoes.count, "too few echoes were heard to tell")
    for (note, echo) in pairs {
        #expect(echo.strength < note.strength, "echo at \(echo.time)")
    }
}

@Test func padsAreNotDrops() {
    #expect(shown(detectNotes(TestSong.padsOnly().samples)).count <= 6)
}

/// Their sweeps pass through the pitches of low notes.
@Test func bassDrumsAreNotNotes() {
    // What the drums add to the bass line is the drums alone.
    let drums = zip(TestSong.kickOverBass().samples, TestSong.kickOverBass(withKick: false).samples).map(-)
    #expect(shown(detectNotes(drums)).isEmpty)
}

@Test func silenceStaysEmpty() {
    let gap = TestSong.fullMixGap
    let inGap = shown(detectNotes(TestSong.fullMix().samples))
        .filter { $0.time > gap.lowerBound && $0.time < gap.upperBound - 0.03 }
    #expect(inGap.isEmpty)

    var random = SeededRandom(seed: 5)
    // Evenly spread noise has a root mean square of its peak over the square root of 3.
    let peak = powf(10, -50 / 20) * sqrtf(3)
    let hiss = (0..<480_000).map { _ in Float(random.next() * 2 - 1) * peak }
    #expect(detectNotes(hiss).isEmpty)
}
