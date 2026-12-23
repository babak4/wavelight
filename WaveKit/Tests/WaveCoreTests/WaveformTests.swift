import Foundation
import Testing
import WaveCore

private func tone(_ hertz: Double, level: Double, seconds: Double = 2) -> Waveform {
    Waveform(samples: (0..<Int(seconds * 6000)).map {
        Int16(level * 32767 * sin(2 * .pi * hertz * Double($0) / 6000))
    })
}

@Test(arguments: [55.0, 110, 220]) func showsTheTone(hertz: Double) {
    let wave = tone(hertz, level: 0.5).window(at: 1)
    #expect(wave.count == 240)
    let rises = zip(wave, wave.dropFirst()).count { $0 < 0 && $1 >= 0 }
    #expect(abs(Double(rises) - hertz * 0.04) <= 1)
}

@Test(arguments: [41.2, 55, 110, 200, 400, 440, 1000]) func holdsSteadyBetweenFrames(hertz: Double) {
    let wave = tone(hertz, level: 0.5)
    for frame in 30..<90 {
        let now = wave.window(at: Double(frame) / 60), next = wave.window(at: Double(frame + 1) / 60)
        #expect(zip(now, next).allSatisfy { abs($0 - $1) < 0.15 })
    }
}

@Test func scalesToTheSong() {
    let quiet = tone(110, level: 0.05).window(at: 1).max()!, loud = tone(110, level: 0.9).window(at: 1).max()!
    #expect(abs(quiet - loud) < 0.02 && loud > 0.7 && loud <= 1)
    // Far below -54 dB there is next to nothing to see.
    #expect(tone(110, level: 0.0001).window(at: 1).max()! < 0.15)
}

@Test func silentOutsideTheSong() {
    let wave = tone(110, level: 0.5)
    #expect(wave.window(at: -1) == [Float](repeating: 0, count: 240))
    #expect(wave.window(at: 10) == [Float](repeating: 0, count: 240))
    #expect(wave.window(at: 0).count == 240 && wave.window(at: 2).count == 240)
    #expect(Waveform().window(at: 0) == [Float](repeating: 0, count: 240))
}

@Test func loudPartsStandTall() {
    #expect(tone(110, level: 0.5).window(at: 1).max()! > 0.9)
}

/// Full level is the song's, not the window's, so a quiet passage shows small.
@Test func measuresAgainstTheWholeSong() {
    let wave = Waveform(samples: tone(110, level: 0.8).samples + tone(110, level: 0.08).samples)
    #expect(wave.window(at: 1).max()! > 0.7)
    #expect(wave.window(at: 3).max()! < 0.2)
}

/// Only the samples are kept: what full level is comes from them again.
@Test func comesBackFromItsSamples() throws {
    let wave = tone(110, level: 0.05)
    let data = try JSONEncoder().encode(wave)
    let kept = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Array(kept.keys) == ["samples"])
    #expect(try JSONDecoder().decode(Waveform.self, from: data) == wave)
}
