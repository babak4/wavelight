import Testing
import WaveCore

@Suite struct ScoreTests {
    @Test func interpolatesCurves() {
        let score = Score(duration: 0.2, loudness: [0, 1])

        #expect(abs(score.loudness(at: 0.05) - 0.5) < 0.0001)
        #expect(score.loudness(at: 99) == 1)
        #expect(score.loudness(at: -1) == 0)
    }

    @Test func interpolatesPadLevelAndKeepsNearestPitches() {
        let score = Score(duration: 0.2, pads: [
            PadFrame(level: 0.2, pitches: [60, 64, 67]),
            PadFrame(level: 0.6, pitches: [65, 69]),
        ])

        #expect(abs(score.pad(at: 0.025).level - 0.3) < 0.0001)
        #expect(score.pad(at: 0.025).pitches == [60, 64, 67])
        #expect(score.pad(at: 0.075).pitches == [65, 69])
        #expect(score.pad(at: -1) == score.pads[0])
        #expect(score.pad(at: 99) == score.pads[1])
    }

    @Test func emptyScoreIsSafe() {
        let score = Score(duration: 0)

        for time in [-1.0, 0, 99] {
            #expect(score.loudness(at: time) == 0)
            #expect(score.pad(at: time).level == 0)
            #expect(score.pad(at: time).pitches.isEmpty)
        }
    }

    @Test func sameSeedSameNumbers() {
        var first = SeededRandom(seed: 7)
        var second = SeededRandom(seed: 7)

        let values = (0..<1_000).map { _ in first.next() }
        let repeated = (0..<1_000).map { _ in second.next() }

        #expect(values == repeated)
        #expect(values.allSatisfy { $0 >= 0 && $0 < 1 })
        #expect(Set(values).count == values.count)
    }
}
