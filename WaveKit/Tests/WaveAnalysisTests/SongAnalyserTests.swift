import Accelerate
import Foundation
import Testing
import WaveCore
import WaveTestSupport
@testable import WaveAnalysis

/// Saves the song to a file of its own, as the app would be given one, and analyses it.
private func analyse(_ song: TestSong, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Score {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    try song.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await SongAnalyser().analyse(try await SongFile(url: url), progress: progress)
}

/// What the app shows as it starts: it hides notes less clear than this.
private func shown(_ notes: [NoteEvent]) -> [NoteEvent] {
    notes.filter { $0.clarity >= 0.5 }
}

private func isPlayed(_ note: NoteEvent, by found: NoteEvent) -> Bool {
    abs(found.time - note.time) <= 0.03 && abs(found.pitch - note.pitch) <= 1
}

/// Chords spread over more than two octaves, the upper notes a little softer than the lowest. They are not all
/// overtones of it, though each has a place among them.
@Test(arguments: [[45.0, 69, 76], [48, 72, 79], [48, 67, 76]])
func hearsAChordVoicedAcrossOctaves(chord: [Double]) {
    var samples = [Float](repeating: 0, count: 48_000 * 10)
    for (number, pitch) in chord.enumerated() {
        let frequency = 440 * pow(2, (pitch - 69) / 12)
        let level = number == 0 ? 0.1 : 0.08
        for index in samples.indices {
            let time = Double(index) / 48_000
            let wave = (1...10).reduce(0) { $0 + sin(2 * .pi * frequency * Double($1) * time) / Double($1) }
            samples[index] += Float(level * min(time / 0.5, 1) * wave)
        }
    }
    let pad = trackPads(samples)[50]
    #expect(pad.pitches.count == 3, "\(pad.pitches)")
    for pitch in chord {
        #expect(pad.pitches.contains { abs($0 - pitch) <= 0.5 }, "\(pitch): \(pad.pitches)")
    }
}

@Test func followsPads() async throws {
    let song = TestSong.padsOnly()
    let score = try await analyse(song)
    #expect(score.pads.count == 200 && score.loudness.count == 200)
    // A song of one block has the pads of its samples.
    #expect(score.pads == trackPads(song.samples))
    // The middle of each of the two chords.
    for time in [5.0, 14.6] {
        let pad = score.pad(at: time)
        let chord = song.truth.pads[Int(time * 10)].pitches
        #expect(pad.level > 0.5, "at \(time)")
        #expect(pad.pitches.count == 3, "at \(time): \(pad.pitches)")
        for pitch in chord {
            #expect(pad.pitches.contains { abs($0 - pitch) <= 0.5 }, "\(pitch) at \(time): \(pad.pitches)")
        }
    }
}

/// Plucked notes, drums and silence are not held sounds.
@Test func padsStayLowWithoutPads() async throws {
    for song in [TestSong.sequence(), TestSong.kickOverBass(), TestSong.hats()] {
        let levels = try await analyse(song).pads.map(\.level).sorted()
        #expect(levels[levels.count / 2] < 0.15)
        #expect(levels[levels.count * 9 / 10] < 0.35)
    }
    let mix = try await analyse(TestSong.fullMix())
    let gap = TestSong.fullMixGap
    for time in stride(from: gap.lowerBound + 0.5, through: gap.upperBound - 0.5, by: 0.1) {
        #expect(mix.pad(at: time).level < 0.05, "at \(time)")
    }
}

@Test func loudnessFollowsTheSong() async throws {
    // Ten seconds of a tone at each of three levels, 12 dB apart, and then nothing.
    var song = TestSong.padsOnly()
    song.samples = (0..<48_000 * 40).map { index in
        let level: [Float] = [0.4, 0.1, 0.025, 0]
        return level[index / 480_000] * Float(sin(2 * .pi * 440 * Double(index) / 48_000))
    }
    let score = try await analyse(song)
    #expect(score.loudness.count == 400)
    #expect(score.loudness.allSatisfy { (0...1).contains($0) })
    let levels = [5.0, 15, 25, 35].map { score.loudness(at: $0) }
    #expect(levels[0] > 0.95)
    #expect(abs(levels[0] - levels[1] - 0.3) < 0.05 && abs(levels[1] - levels[2] - 0.3) < 0.05)
    #expect(levels[3] == 0)
    // Smoothed: a sudden change takes about 0.4 s.
    #expect(score.loudness(at: 10) < levels[0] && score.loudness(at: 10) > levels[1])
    #expect(abs(score.loudness(at: 10.3) - levels[1]) < 0.01)
}

/// The song is worked through in blocks, which meet at 29 s and 57 s.
@Test func blocksJoinCleanly() async throws {
    let song = TestSong.sequence(seconds: 70)
    let score = try await analyse(song)
    let found = shown(score.notes)
    #expect(score.notes.map(\.time) == score.notes.map(\.time).sorted())
    for join in [29.0, 57] {
        // A second either way, so that there are several notes on each side.
        let played = song.truth.notes.filter { abs($0.time - join) <= 1 }
        for note in played {
            #expect(found.count { isPlayed(note, by: $0) } == 1, "note at \(note.time)")
        }
        for extra in found where abs(extra.time - join) <= 0.1 {
            #expect(played.contains { isPlayed($0, by: extra) }, "extra note at \(extra.time)")
        }
    }
}

@Test func drumsAndCurvesJoinCleanly() async throws {
    let song = TestSong.kickOverBass(seconds: 70)
    let score = try await analyse(song)
    let kicks = match(score.kicks.map(\.time), song.truth.kicks.map(\.time), within: 0.03)
    #expect(kicks.missed == 0 && kicks.extra == 0)
    // There is nothing to hit but the drum, at the joins or anywhere else.
    #expect(score.hits.isEmpty, "\(score.hits)")
    #expect(score.kicks.map(\.time) == score.kicks.map(\.time).sorted())
    #expect(score.pads.count == 700 && score.loudness.count == 700)
}

/// The reduced sound of a song of several blocks is that of the song reduced whole.
@Test func keepsTheWaveform() async throws {
    let song = TestSong.sequence(seconds: 70)
    let kept = try await analyse(song).waveform.samples
    #expect(abs(kept.count - 70 * 6000) <= 1)
    let whole = reducedWaveform(song.samples)
    #expect(abs(kept.count - whole.count) <= 1)
    let apart = zip(kept, whole).map { abs(Int($0) - Int($1)) }.max() ?? .max
    #expect(apart <= 1)
}

/// What is too high to be kept is taken out first, rather than left to fold down into what is.
@Test func reducingDropsHighSounds() {
    /// The most that a second of a full-level sine reaches once reduced, away from its two ends. It starts at
    /// a crest: every 8th sample of a 1 kHz sine that starts from nothing misses them all.
    func peak(_ hertz: Double) -> Int {
        let sine = (0..<48_000).map { Float(cos(2 * .pi * hertz * Double($0) / 48_000)) }
        return reducedWaveform(sine).dropFirst(100).dropLast(100).map { abs(Int($0)) }.max() ?? 0
    }
    #expect(abs(Double(peak(1000)) - 32767) < 0.02 * 32767)
    #expect(Double(peak(5000)) < 0.01 * 32767)
}

/// A quiet stretch is weighed against the whole song, not against itself.
@Test func faintClicksInAQuietStretchAreNotStrongHits() async throws {
    let loud = TestSong.clicks(every: 0.5, count: 80)
    var song = loud
    let faint = loud.samples.map { $0 * 0.05 }
    song.samples += faint
    let score = try await analyse(song)
    // One of the loud clicks falls just where two blocks meet, at 29 s: it is to be heard once.
    let hits = match(score.hits.map(\.time), loud.truth.hits.map(\.time), within: 0.03)
    #expect(hits.missed == 0 && hits.extra == 0, "\(hits.missed) missed, \(hits.extra) extra")
}

@Test func fullMixMeetsTheBar() async throws {
    let song = TestSong.fullMix()
    let score = try await analyse(song)
    let found = shown(score.notes)
    let notes = song.truth.notes.filter { note in found.contains { isPlayed(note, by: $0) } }
    #expect(Double(notes.count) >= 0.9 * Double(song.truth.notes.count), "\(notes.count) of \(song.truth.notes.count)")
    let kicks = match(score.kicks.map(\.time), song.truth.kicks.map(\.time), within: 0.03)
    #expect(Double(kicks.found) >= 0.9 * Double(song.truth.kicks.count), "\(kicks.found) of \(song.truth.kicks.count)")
}

/// The progress reports, kept in the order they came.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    var all: [Double] { lock.withLock { values } }
    func add(_ value: Double) { lock.withLock { values.append(value) } }
}

@Test func progressOnlyRises() async throws {
    let reports = Reports()
    _ = try await analyse(TestSong.sequence(seconds: 70)) { reports.add($0) }
    let values = reports.all
    #expect(values.first == 0 && values.last == 1)
    #expect(values == values.sorted())
    #expect(values.count > 3)
}

@Test func cancellingStopsTheAnalysis() async throws {
    let task = Task {
        try await analyse(TestSong.sequence(seconds: 70)) { progress in
            if progress > 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

/// Only meaningful in a release build:
/// WAVELIGHT_SPEED_TESTS=1 swift test -c release -Xswiftc -enable-testing --filter isFastEnough
@Test(.enabled(if: ProcessInfo.processInfo.environment["WAVELIGHT_SPEED_TESTS"] == "1"))
func isFastEnough() async throws {
    var song = TestSong.fullMix()
    song.samples = Array([[Float]](repeating: song.samples, count: 10).joined())
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    try song.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let start = ContinuousClock.now
    let score = try await SongAnalyser().analyse(try await SongFile(url: url)) { _ in }
    let taken = ContinuousClock.now - start
    print("Analysed \(score.duration) s of song in \(taken)")
    #expect(score.duration == 300)
    #expect(taken < .seconds(15))
}
