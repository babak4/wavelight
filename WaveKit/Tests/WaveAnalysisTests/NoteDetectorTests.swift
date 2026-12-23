import Foundation
import Testing
import WaveCore
import WaveTestSupport
@testable import WaveAnalysis

/// What the app shows as it starts: it hides notes less clear than this.
private func shown(_ notes: [NoteEvent]) -> [NoteEvent] {
    notes.filter { $0.clarity >= 0.5 }
}

/// The found note that starts within 30 ms of `note` and is within a semitone of it, the nearest in pitch
/// if several do.
private func partner(of note: NoteEvent, in found: [NoteEvent]) -> NoteEvent? {
    found.filter { abs($0.time - note.time) <= 0.03 && abs($0.pitch - note.pitch) <= 1 }
        .min { abs($0.pitch - note.pitch) < abs($1.pitch - note.pitch) }
}

/// Adds a tone with four harmonics, fading out over its last 30 ms.
private func addTone(_ pitch: Double, at time: Double, length: Double, level: Float, attack: Double,
                     to samples: inout [Float]) {
    let frequency = 440 * pow(2, (pitch - 69) / 12)
    let start = Int(time * 48_000)
    for index in 0..<Int(length * 48_000) where start + index < samples.count {
        let t = Double(index) / 48_000
        let envelope = min(t / attack, 1) * min((length - t) / 0.03, 1)
        var wave = 0.0
        for harmonic in 1...4 { wave += sin(2 * .pi * frequency * Double(harmonic) * t) / Double(harmonic * harmonic) }
        samples[start + index] += level * Float(envelope * wave)
    }
}

@Test func findsTheSequence() {
    let truth = TestSong.sequence().truth.notes
    let found = shown(detectNotes(TestSong.sequence().samples))
    let paired = match(found.map(\.time), truth.map(\.time), within: 0.03)
    #expect(Double(paired.found) >= 0.9 * Double(truth.count))
    #expect(Double(paired.extra) < 0.1 * Double(truth.count))
    let inTune = truth.filter { partner(of: $0, in: found) != nil }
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

/// A melody is heard however loud the chord that is held under it.
@Test(arguments: [Float(0.15), 0.1])
func findsAMelodyOverAHeldChord(level: Float) {
    var samples = [Float](repeating: 0, count: 48_000 * 12)
    for pitch in [48.0, 52, 55, 60, 64, 67] {
        addTone(pitch, at: 0, length: 12, level: 0.1, attack: 0.5, to: &samples)
    }
    let melody: [Double] = [72, 74, 77, 79, 81, 77, 74, 82, 84, 75, 78, 80, 73, 70, 86, 83]
    for (number, pitch) in melody.enumerated() {
        addTone(pitch, at: 2 + 0.5 * Double(number), length: 0.4, level: level, attack: 0.005, to: &samples)
    }
    let found = shown(detectNotes(samples))
    let heard = melody.enumerated().filter { number, pitch in
        found.contains { abs($0.time - (2 + 0.5 * Double(number))) <= 0.05 && abs($0.pitch - pitch) <= 1 }
    }
    #expect(heard.count >= 14)
}

/// Arpeggio, bass, kicks, held chords and hats together: notes must be at the right time and pitch.
@Test func findsTheRightNotesInAFullMix() {
    let song = TestSong.fullMix()
    let found = shown(detectNotes(song.samples))
    let heard = song.truth.notes.filter { partner(of: $0, in: found) != nil }
    #expect(Double(heard.count) >= 0.8 * Double(song.truth.notes.count))
    let played = song.truth.notes + song.echoes
    let wrong = found.filter { partner(of: $0, in: played) == nil }
    #expect(Double(wrong.count) < 0.12 * Double(found.count))
}

/// A bass line that stays on one note on the beat is not part of the drum.
@Test func findsABassNoteStruckWithEveryKick() {
    let song = TestSong.kickOverBass()
    // What the drums add to the bass line is the drums alone.
    var samples = zip(song.samples, TestSong.kickOverBass(withKick: false).samples).map(-)
    var times: [Double] = []
    for kick in song.truth.kicks {
        let start = Int((kick.time * 48_000).rounded())
        guard start + 12_000 <= samples.count else { continue }
        times.append(kick.time)
        for index in 0..<12_000 {
            let t = Double(index) / 48_000
            var wave = 0.0
            for harmonic in 1...6 { wave += sin(2 * .pi * 55 * Double(harmonic) * t) / Double(harmonic) }
            samples[start + index] += Float(0.15 * wave * min(t / 0.005, 1) * exp(-8 * t))
        }
    }
    let found = shown(detectNotes(samples))
    // MIDI 33 is 55 Hz.
    let heard = times.filter { time in found.contains { abs($0.time - time) <= 0.03 && abs($0.pitch - 33) <= 1 } }
    #expect(times.count == 35)
    #expect(heard.count >= 28)
    #expect(found.count - heard.count <= 3)
}

/// Their sweeps pass through the pitches of low notes.
@Test func bassDrumsAreNotNotes() {
    // What the drums add to the bass line is the drums alone.
    let drums = zip(TestSong.kickOverBass().samples, TestSong.kickOverBass(withKick: false).samples).map(-)
    #expect(shown(detectNotes(drums)).isEmpty)
}

/// A piece of a song may begin in the middle of a chord.
@Test func aChordHeldFromTheStartSettles() {
    let samples = Array(TestSong.padsOnly().samples.dropFirst(5 * 48_000))
    #expect(shown(detectNotes(samples)).filter { $0.time >= noteSettlingTime }.isEmpty)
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
