import AVFoundation
import Testing
import WaveCore
@testable import WaveTestSupport

private let rate = 48_000.0

private func peak(_ samples: [Float], _ seconds: Range<Double>) -> Float {
    samples[Int(seconds.lowerBound * rate)..<min(Int(seconds.upperBound * rate), samples.count)]
        .reduce(0) { max($0, abs($1)) }
}

/// How strongly one frequency sounds (the Goertzel algorithm).
private func power(of midi: Double, in samples: [Float], _ seconds: Range<Double>) -> Double {
    let coefficient = 2 * cos(2 * .pi * 440 * pow(2, (midi - 69) / 12) / rate)
    var last = 0.0, previous = 0.0
    for sample in samples[Int(seconds.lowerBound * rate)..<Int(seconds.upperBound * rate)] {
        (last, previous) = (Double(sample) + coefficient * last - previous, last)
    }
    return last * last + previous * previous - coefficient * last * previous
}

private func isSorted(_ times: [Double]) -> Bool { times == times.sorted() }

@Suite struct TestSongTests {
    @Test func matchIsOneToOne() {
        let result = match([1.0, 1.01], [1.0], within: 0.03)

        #expect(result.found == 1)
        #expect(result.missed == 0)
        #expect(result.extra == 1)
    }

    @Test func matchCountsMissesAndTakesUnsortedTimes() {
        let result = match([3.0, 1.02, 7.0], [5.0, 1.0, 3.04], within: 0.03)

        #expect(result.found == 1)
        #expect(result.missed == 2)
        #expect(result.extra == 2)
    }

    @Test(arguments: [110.0, 220, 440, 880])
    func sawtoothStaysWithinFullScale(frequency: Double) {
        for phase in [0, 0.5] {
            let wave = sawtooth(frequency, count: Int(rate), phase: phase)
            #expect(wave.allSatisfy { abs($0) <= 1 })
        }
    }

    @Test func songsAreRepeatable() {
        #expect(TestSong.fullMix().samples == TestSong.fullMix().samples)
    }

    @Test func everySongFitsItsTruth() {
        let songs: [TestSong] = [.sequence(), .kickOverBass(), .padsOnly(), .hats(), .fullMix(),
                                 .clicks(every: 1, count: 3)]
        for song in songs {
            let truth = song.truth
            #expect(truth.duration == Double(song.samples.count) / rate)
            #expect(peak(song.samples, 0..<truth.duration) > 0.1)
            #expect(peak(song.samples, 0..<truth.duration) < 1)
            for times in [truth.notes.map(\.time), song.echoes.map(\.time), truth.kicks.map(\.time),
                          truth.hits.map(\.time)] {
                #expect(isSorted(times))
                #expect(times.allSatisfy { $0 >= 0 && $0 < truth.duration })
            }
        }
    }

    @Test func sequenceIsAnArpeggioInSixteenths() {
        let song = TestSong.sequence()
        let notes = song.truth.notes

        #expect(song.truth.duration == 20)
        #expect(notes.count > 130)
        #expect(notes.allSatisfy { (45...84).contains($0.pitch) })
        #expect(zip(notes, notes.dropFirst()).allSatisfy { abs($1.time - $0.time - 60.0 / 106 / 4) < 1e-9 })
        #expect(song.truth.kicks.isEmpty && song.truth.hits.isEmpty && song.echoes.isEmpty)
    }

    @Test func kickOverBassEchoesEveryNoteMoreQuietly() {
        let song = TestSong.kickOverBass()
        let notes = song.truth.notes

        #expect(notes.allSatisfy { (34...50).contains($0.pitch) })
        #expect(zip(notes, notes.dropFirst()).allSatisfy { abs($1.time - $0.time - 60.0 / 106 / 2) < 1e-9 })
        #expect(zip(song.truth.kicks, song.truth.kicks.dropFirst())
            .allSatisfy { abs($1.time - $0.time - 60.0 / 106) < 1e-9 })
        #expect(song.echoes.count == notes.count)
        for (note, echo) in zip(notes, song.echoes) {
            #expect(abs(echo.time - note.time - 60.0 / 106 * 0.75) < 1e-9)
            #expect(echo.pitch == note.pitch)
            #expect(echo.strength < note.strength)
        }
    }

    @Test func leavingOutTheKickChangesNothingElse() {
        let song = TestSong.kickOverBass()
        let bare = TestSong.kickOverBass(withKick: false)

        #expect(bare.truth.kicks.isEmpty)
        #expect(bare.truth.notes == song.truth.notes)
        #expect(bare.echoes == song.echoes)
        var kicks = zip(song.samples, bare.samples).map(-)
        #expect(peak(kicks, 0..<20) > 0.3)
        for kick in song.truth.kicks {
            let start = Int((kick.time * rate).rounded())
            for index in start..<min(start + Int(0.36 * rate), kicks.count) { kicks[index] = 0 }
        }
        #expect(peak(kicks, 0..<20) < 1e-6)
    }

    @Test func padsHoldTheirChords() {
        let song = TestSong.padsOnly()

        #expect(song.truth.duration == 20)
        #expect(song.pads.count == 200)
        #expect(song.truth.notes.isEmpty && song.truth.kicks.isEmpty && song.truth.hits.isEmpty)
        let early = song.pad(at: 5), late = song.pad(at: 15)
        #expect(early.level > 0.9 && late.level > 0.9)
        #expect(early.pitches.count == 3 && late.pitches.count == 3)
        #expect(early.pitches != late.pitches)
        for (pad, span) in [(early, 3.0..<7.0), (late, 13.0..<17.0)] {
            for pitch in pad.pitches {
                let played = power(of: pitch, in: song.samples, span)
                #expect(played > 10 * power(of: pitch + 1.5, in: song.samples, span))
            }
        }
    }

    @Test func padIsTheNearestEntry() {
        var song = TestSong.hats()
        #expect(song.pad(at: 1).level == 0 && song.pad(at: 1).pitches.isEmpty)
        song.pads = [PadFrame(level: 0.2, pitches: [60]), PadFrame(level: 0.6, pitches: [65])]

        #expect(song.pad(at: 0.04) == song.pads[0])
        #expect(song.pad(at: 0.06) == song.pads[1])
        #expect(song.pad(at: -1) == song.pads[0])
        #expect(song.pad(at: 99) == song.pads[1])
    }

    @Test func notesAndEchoesSoundTheirPitchAtTheirTime() {
        let sequence = TestSong.sequence(), bass = TestSong.kickOverBass(withKick: false)
        let window = 0.14

        for (song, notes) in [(sequence, sequence.truth.notes), (bass, bass.truth.notes), (bass, bass.echoes)] {
            for note in notes.prefix(16) {
                let span = note.time..<note.time + window
                let played = power(of: note.pitch, in: song.samples, span)
                for neighbour in [note.pitch - 2, note.pitch + 2] {
                    #expect(played > 4 * power(of: neighbour, in: song.samples, span))
                }
                if note.time >= window {
                    let before = note.time - window..<note.time
                    #expect(played > 2 * power(of: note.pitch, in: song.samples, before))
                }
            }
        }
    }

    @Test func hatsAreHitsWithoutPitch() {
        let song = TestSong.hats()

        #expect(song.truth.hits.count > 60)
        #expect(song.truth.notes.isEmpty && song.truth.kicks.isEmpty)
        for hit in song.truth.hits.dropFirst() {
            #expect(peak(song.samples, hit.time..<hit.time + 0.01) > 4 * peak(song.samples, hit.time - 0.01..<hit.time))
        }
    }

    @Test func fullMixHasEveryPartAndAGapWithOnlyHiss() {
        let song = TestSong.fullMix()
        let truth = song.truth
        let gap = TestSong.fullMixGap

        #expect(gap.upperBound - gap.lowerBound == 3)
        #expect(!truth.notes.isEmpty && !truth.kicks.isEmpty && !truth.hits.isEmpty && !song.echoes.isEmpty)
        #expect(song.pads.count == Int((truth.duration * 10).rounded(.up)))
        for note in truth.notes + song.echoes {
            #expect(note.time + note.duration <= gap.lowerBound || note.time >= gap.upperBound)
        }
        // -50 dB of hiss, evenly spread, never exceeds 0.0055.
        let quiet = peak(song.samples, gap.lowerBound..<gap.upperBound)
        #expect(quiet > 0.004 && quiet < 0.0056)
        #expect(peak(song.samples, gap.lowerBound - 1..<gap.lowerBound) > 0.1)
        #expect(peak(song.samples, gap.upperBound..<gap.upperBound + 1) > 0.1)
        #expect(song.pad(at: (gap.lowerBound + gap.upperBound) / 2).level == 0)
    }

    @Test func clicksSoundWhereTheTruthSays() {
        let song = TestSong.clicks(every: 0.5, count: 4)

        #expect(song.truth.hits.map(\.time) == [0.5, 1, 1.5, 2])
        #expect(song.truth.duration == 2.5)
        for hit in song.truth.hits {
            let start = Int(hit.time * rate)
            #expect(abs(song.samples[start]) > 0.5)
            #expect(peak(song.samples, hit.time - 0.4..<hit.time) == 0)
        }
    }

    @Test func writesWhatItHolds() throws {
        let song = TestSong.clicks(every: 0.5, count: 3)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        try song.write(to: url)

        let file = try AVAudioFile(forReading: url)
        #expect(file.processingFormat.sampleRate == rate)
        #expect(file.processingFormat.channelCount == 1)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        var read: [Float] = []
        // One call may return only part of the file.
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let channel = try #require(buffer.floatChannelData)[0]
            read += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        }
        #expect(read == song.samples)
    }
}
