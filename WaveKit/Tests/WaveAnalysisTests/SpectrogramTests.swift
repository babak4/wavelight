import Foundation
import Testing
import WaveTestSupport
@testable import WaveAnalysis

private func tone(_ frequency: Double, amplitude: Float, seconds: Double) -> [Float] {
    (0..<Int(seconds * 48_000)).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / 48_000)) }
}

private func energy(_ frame: [Float]) -> Float { frame.reduce(0) { $0 + $1 * $1 } }

/// How much of the energy of one sound ends up in a part of the mix it is in, going by the share of each
/// of the mix's bins that the part was given.
private func share(of sound: Spectrogram, kept part: Spectrogram, from mix: Spectrogram) -> Float {
    var kept: Float = 0, total: Float = 0
    for (frame, values) in sound.frames.enumerated() {
        for (bin, value) in values.enumerated() {
            let mixed = mix.frames[frame][bin]
            let mask = mixed > 0 ? part.frames[frame][bin] / mixed : 0
            kept += (mask * value) * (mask * value)
            total += value * value
        }
    }
    return kept / total
}

@Test(arguments: [2048, 16_384])
func framesAreCentred(window: Int) {
    let found = spectrogram(TestSong.clicks(every: 0.5, count: 1).samples, window: window)
    #expect(found.hop == 0.01)
    #expect(found.window == window)
    #expect(found.frames.count == 100)
    #expect(found.frames.allSatisfy { $0.count == window / 2 + 1 })
    let loudest = found.frames.indices.max { energy(found.frames[$0]) < energy(found.frames[$1]) }
    #expect(loudest == 50)
}

@Test func binsAreNamedByFrequency() throws {
    let found = spectrogram(tone(1_500, amplitude: 0.5, seconds: 1), window: 2048)
    let frame = found.frames[50]
    let bin = try #require(frame.indices.max { frame[$0] < frame[$1] })
    #expect(found.frequency(ofBin: bin) == 1_500)
    #expect(abs(frame[bin] - 0.5) < 0.001)
}

@Test(arguments: [2048, 16_384])
func splitsToneFromClick(window: Int) {
    let clicks = TestSong.clicks(every: 0.5, count: 7).samples
    let steady = tone(440, amplitude: 0.2, seconds: 4)
    #expect(clicks.count == steady.count)
    let mix = spectrogram(zip(steady, clicks).map(+), window: window)
    let parts = split(mix)
    #expect(share(of: spectrogram(steady, window: window), kept: parts.sustained, from: mix) >= 0.9)
    #expect(share(of: spectrogram(clicks, window: window), kept: parts.percussive, from: mix) >= 0.8)
}

@Test func splitsNothingIntoNothing() {
    let parts = split(spectrogram([], window: 2048))
    #expect(parts.sustained.frames.isEmpty)
    #expect(parts.percussive.frames.isEmpty)
}
