import Accelerate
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

/// `samples` with a reverb that dies away over a second.
private func reverberant(_ samples: [Float], _ amount: Float) -> [Float] {
    var random = SeededRandom(seed: 9)
    var wet = samples
    for _ in 0..<300 {
        let delay = 480 + Int(random.next() * 57_600)
        let gain = amount * Float(random.next() * 2 - 1) * exp(-Float(delay) / 19_200) / 6
        vDSP.add(wet[delay...], vDSP.multiply(gain, samples[..<(samples.count - delay)]), result: &wet[delay...])
    }
    return wet
}

/// Bass drums that fall to `end` Hz from `above` that, `fall` being the time they take, and ring on. They are
/// distorted the more the higher `drive` is.
private func addKicks(at times: [Double], drive: Double, end: Double = 55, above: Double = 105, fall: Double = 0.02,
                      decay: Double = 6, to samples: inout [Float]) {
    for time in times {
        var phase = 0.0
        for index in 0..<16_800 {
            let t = Double(index) / 48_000
            phase += (end + above * exp(-t / fall)) / 48_000
            let sine = sin(2 * .pi * phase), wave = drive == 0 ? sine : tanh(drive * sine) / tanh(drive)
            samples[Int(time * 48_000) + index] += Float(0.6 * wave * exp(-decay * t) * min(Double(16_800 - index) / 480, 1))
        }
    }
}

/// Slow to work out, and asked for by more than one test.
private let inFullMix = shown(detectNotes(TestSong.fullMix().samples))
private let inKickOverBass = shown(detectNotes(TestSong.kickOverBass().samples))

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
    let found = inKickOverBass
    let paired = match(found.map(\.time), song.truth.notes.map(\.time), within: 0.03)
    #expect(Double(paired.found) >= 0.9 * Double(song.truth.notes.count))
}

@Test func echoesAreWeaker() {
    let song = TestSong.kickOverBass()
    let found = inKickOverBass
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

/// Sequencers repeat notes. Each is a note, though the last still sounds in the reverb or in a held chord.
@Test(arguments: [[45.0], [69], [60, 63, 67]], [(reverb: Float(0.15), chord: Float(0)), (0.3, 0), (0.6, 0), (0.3, 0.05)])
func findsRepeatedNotes(pitches: [Double], under: (reverb: Float, chord: Float)) {
    var samples = [Float](repeating: 0, count: 48_000 * 10)
    let times = (0..<16).map { 2 + 0.5 * Double($0) }
    for time in times {
        for pitch in pitches { addTone(pitch, at: time, length: 0.4, level: 0.15, attack: 0.005, to: &samples) }
    }
    samples = reverberant(samples, under.reverb)
    if under.chord > 0 {
        for pitch in [48.0, 55, 60, 63, 67] { addTone(pitch, at: 0, length: 10, level: under.chord, attack: 0.5, to: &samples) }
    }
    let found = shown(detectNotes(samples))
    func isPlayed(_ note: NoteEvent, _ time: Double, _ pitch: Double) -> Bool {
        abs(note.time - time) <= 0.03 && abs(note.pitch - pitch) <= 1
    }
    for pitch in pitches {
        #expect(times.filter { time in found.contains { isPlayed($0, time, pitch) } }.count >= 14)
    }
    #expect(found.filter { note in !times.contains { time in pitches.contains { isPlayed(note, time, $0) } } }.count <= 2)
}

/// Notes with a soft start repeat too, and swell up again after each gap.
@Test(arguments: [(every: 0.5, length: 0.4, chord: Float(0)), (0.3, 0.22, 0), (0.5, 0.4, 0.05)])
func findsRepeatedNotesWithASoftAttack(notes: (every: Double, length: Double, chord: Float)) {
    var samples = [Float](repeating: 0, count: 48_000 * 10)
    let times = (0..<16).map { 1.8 + notes.every * Double($0) }
    for time in times { addTone(72, at: time, length: notes.length, level: 0.15, attack: 0.06, to: &samples) }
    if notes.chord > 0 {
        for pitch in [48.0, 55, 64] { addTone(pitch, at: 0, length: 10, level: notes.chord, attack: 0.5, to: &samples) }
    }
    let found = shown(detectNotes(samples)).filter { $0.time > 1.2 }
    let heard = times.filter { time in found.contains { abs($0.time - time) <= 0.05 && $0.pitch == 72 } }
    #expect(heard.count >= 14)
    #expect(found.count - heard.count <= 2)
}

/// Arpeggio, bass, kicks, held chords and hats together: notes must be at the right time and pitch.
@Test func findsTheRightNotesInAFullMix() {
    let song = TestSong.fullMix()
    let found = inFullMix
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

/// The softer waves, which a drum's own tone is like, from a semitone away from the tone the drum falls to.
@Test(arguments: [34.0, 38, 45], [1, 3, 5])
func findsASoftBassStruckWithEveryKick(pitch: Double, partials: Int) {
    var samples = [Float](repeating: 0, count: 48_000 * 9)
    let times = (0..<15).map { 0.3 + 0.55 * Double($0) }
    addKicks(at: times, drive: 1, to: &samples)
    let frequency = 440 * pow(2, (pitch - 69) / 12)
    for time in times {
        for index in 0..<12_000 {
            let t = Double(index) / 48_000
            // A sine, a triangle wave, and a sawtooth wave with its top taken off.
            let wave = switch partials {
            case 1: sin(2 * .pi * frequency * t)
            case 3: sin(2 * .pi * frequency * t) - sin(6 * .pi * frequency * t) / 9
            default: (1...5).reduce(0) { $0 + sin(2 * .pi * frequency * Double($1) * t) / Double($1 * $1) }
            }
            samples[Int(time * 48_000) + index] += Float(0.15 * wave * min(t / 0.005, 1) * min((0.25 - t) / 0.02, 1) * exp(-8 * t))
        }
    }
    let found = shown(detectNotes(samples))
    let heard = times.filter { time in found.contains { abs($0.time - time) <= 0.03 && abs($0.pitch - pitch) <= 1 } }
    #expect(heard.count >= 12)
}

/// A distorted drum has overtones, as a note has.
@Test(arguments: [1.0, 3, 5]) func aDistortedBassDrumIsNotANote(drive: Double) {
    var samples = [Float](repeating: 0, count: 48_000 * 9)
    addKicks(at: (0..<15).map { 0.3 + 0.566 * Double($0) }, drive: drive, to: &samples)
    #expect(shown(detectNotes(samples)).count <= 3)
}

/// Nor is one that falls from another pitch, to another, or in another time.
@Test(arguments: [
    (drive: 3.0, end: 55.0, above: 105.0, fall: 0.025, decay: 6.0), (3, 55, 105, 0.05, 6), (3, 60, 150, 0.03, 4),
    (3, 55, 105, 0.08, 3), (0, 55, 105, 0.03, 6), (5, 45, 250, 0.04, 9), (1, 50, 180, 0.06, 3), (5, 60, 120, 0.015, 9),
])
func aBassDrumOfAnyShapeIsNotANote(kick: (drive: Double, end: Double, above: Double, fall: Double, decay: Double)) {
    var samples = [Float](repeating: 0, count: 48_000 * 12)
    addKicks(at: (0..<20).map { 0.3 + 0.566 * Double($0) }, drive: kick.drive, end: kick.end, above: kick.above,
             fall: kick.fall, decay: kick.decay, to: &samples)
    #expect(shown(detectNotes(samples)).count <= 3)
}

/// A held chord that wavers has no new notes, whether its pitch or its level moves or it beats with itself.
@Test(arguments: [
    (detune: 0.0, vibrato: 30.0, rate: 5.0, tremolo: 0.0, most: 10), (0, 60, 6, 0, 10), (15, 0, 0, 0, 10), (0, 0, 8, 0.4, 40),
])
func aWaveringChordHasNoNewNotes(chord: (detune: Double, vibrato: Double, rate: Double, tremolo: Double, most: Int)) {
    var samples = [Float](repeating: 0, count: 48_000 * 20)
    let turns = samples.indices.map { sin(2 * .pi * chord.rate * Double($0) / 48_000) }
    let level = samples.indices.map { Float(0.05 * min(Double($0) / 48_000, 1) * (1 + chord.tremolo * turns[$0])) }
    for pitch in [57.0, 60, 64, 69] {
        for cents in chord.detune > 0 ? [-chord.detune, chord.detune] : [0] {
            var phase = 0.0
            let phases = turns.map { turn -> Float in
                phase += 440 * pow(2, (pitch - 69 + (cents + chord.vibrato * turn) / 100) / 12) / 48_000
                phase.formTruncatingRemainder(dividingBy: 1)
                return Float(phase)
            }
            for harmonic in 1...8 {
                let wave = vForce.sin(vDSP.multiply(2 * .pi * Float(harmonic), phases))
                vDSP.add(samples, vDSP.multiply(vDSP.multiply(1 / Float(harmonic), wave), level), result: &samples)
            }
        }
    }
    #expect(shown(detectNotes(samples)).filter { $0.time > 1.2 }.count <= chord.most)
}

/// Lead lines swell into each note.
@Test func findsAMelodyThatSwells() {
    var samples = [Float](repeating: 0, count: 48_000 * 12)
    let melody = (0..<16).map { (time: 2 + 0.5 * Double($0), pitch: [69.0, 72, 76, 74][$0 % 4]) }
    for note in melody { addTone(note.pitch, at: note.time, length: 0.45, level: 0.15, attack: 0.1, to: &samples) }
    let found = shown(detectNotes(samples))
    let heard = melody.filter { note in found.contains { abs($0.time - note.time) <= 0.05 && abs($0.pitch - note.pitch) <= 1 } }
    #expect(heard.count >= 12)
    #expect(found.count - heard.count <= 2)
}

/// The same few notes on every beat are not part of the drum either.
@Test(arguments: [[45.0, 57, 52, 57], [57, 64, 60, 69]]) func findsAPatternThatRepeatsWithTheKick(pattern: [Double]) {
    var samples = [Float](repeating: 0, count: 48_000 * 9)
    let step = 0.142
    addKicks(at: (0..<15).map { 0.3 + 4 * step * Double($0) }, drive: 1, to: &samples)
    let played = (0..<60).map { (time: 0.3 + step * Double($0), pitch: pattern[$0 % 4]) }
    for note in played { addTone(note.pitch, at: note.time, length: 0.12, level: 0.15, attack: 0.004, to: &samples) }
    let found = shown(detectNotes(samples))
    let heard = played.filter { note in found.contains { abs($0.time - note.time) <= 0.03 && abs($0.pitch - note.pitch) <= 1 } }
    #expect(heard.count >= 54)
    #expect(Double(found.count - heard.count) < 0.12 * Double(found.count))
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
    let inGap = inFullMix.filter { $0.time > gap.lowerBound && $0.time < gap.upperBound - 0.03 }
    #expect(inGap.isEmpty)

    var random = SeededRandom(seed: 5)
    // Evenly spread noise has a root mean square of its peak over the square root of 3.
    let peak = powf(10, -50 / 20) * sqrtf(3)
    let hiss = (0..<480_000).map { _ in Float(random.next() * 2 - 1) * peak }
    #expect(detectNotes(hiss).isEmpty)
}
