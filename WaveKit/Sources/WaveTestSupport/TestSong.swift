import AVFoundation
import Accelerate
import WaveCore

private let rate = 48_000.0
private let beat = 60.0 / 106
private let sixteenth = beat / 4

/// The chords of the approved mockup, two bars each.
private let chords = [[38, 45, 53, 57], [34, 41, 50, 53], [41, 48, 53, 57], [36, 43, 52, 55]]
private let arpeggioOrder = [0, 2, 1, 3, 2, 1, 3, 2, 0, 3, 1]
private let arpeggioOctaves = [12, 24, 12, 24, 36]
private let bassLine = [0, 12, 0, 7, 12, 0, 15, 7]

/// How long a plucked note is held, and how long its sound lasts.
private let noteLength = 0.2
private let noteSound = noteLength + 0.1
private let echoDelay = 3 * sixteenth
private let echoLevel: Float = 0.4
private let kickSound = 0.35
private let hatSound = 0.08

/// The sustained sound at one moment.
public struct PadFrame: Equatable, Sendable {
    public var level: Float
    /// Up to 3 MIDI note numbers, strongest first.
    public var pitches: [Double]
}

/// A synthesised song whose every note and hit is known, for testing what the analysis finds.
///
/// Strengths are the loudness each sound was played at, 0...1. The sounds are those of the approved mockup.
public struct TestSong: Sendable {
    /// What was played. `loudness` is left empty, and `notes` holds no echoes and no pad chords.
    public var truth: Score
    /// The repeats of notes in `truth.notes`, at the times they sound.
    public var echoes: [NoteEvent] = []
    /// The pad chords that were played, one entry per 0.1 s from time 0. Empty in a song without pads.
    public var pads: [PadFrame] = []
    /// Mono, 48 kHz.
    public var samples: [Float]

    /// The part of `fullMix()` where nothing but hiss sounds.
    public static let fullMixGap: ClosedRange<Double> = 14...17

    /// A sawtooth arpeggio, MIDI 45-84, in sixteenths at 106 bpm.
    public static func sequence(seconds: Double = 20) -> TestSong {
        var song = TestSong(seconds: seconds)
        song.addArpeggio(in: 0...seconds)
        return song
    }

    /// A kick on every beat over a bass line in eighths, MIDI 34-50, each bass note echoed a dotted eighth later.
    /// Without the kick, everything else is the same.
    public static func kickOverBass(withKick: Bool = true, seconds: Double = 20) -> TestSong {
        var song = TestSong(seconds: seconds)
        song.addBass(in: 0...seconds)
        if withKick { song.addKicks(in: 0...seconds) }
        return song
    }

    /// Two slow three-note chords and no drums.
    public static func padsOnly() -> TestSong {
        var song = TestSong(seconds: 20)
        song.addPads(in: 0...20)
        return song
    }

    /// Bursts of high noise in eighths, with no pitch.
    public static func hats() -> TestSong {
        var song = TestSong(seconds: 20)
        var random = SeededRandom(seed: 1)
        song.addHats(in: 0...20, random: &random)
        return song
    }

    /// Everything above together, with hiss at -50 dB, stopping altogether for `fullMixGap`.
    public static func fullMix() -> TestSong {
        var song = TestSong(seconds: 30)
        var random = SeededRandom(seed: 2)
        for span in [0...fullMixGap.lowerBound, fullMixGap.upperBound...30] {
            song.addArpeggio(in: span)
            song.addBass(in: span)
            song.addKicks(in: span)
            song.addPads(in: span)
            song.addHats(in: span, random: &random)
        }
        song.truth.notes.sort { $0.time < $1.time }
        // Evenly spread noise has a root mean square of its peak over the square root of 3.
        let peak = powf(10, -50 / 20) * sqrtf(3)
        for index in song.samples.indices { song.samples[index] += noise(&random) * peak }
        return song
    }

    /// Short broadband clicks, the first at time `every`, listed in `truth.hits`.
    public static func clicks(every: Double, count: Int) -> TestSong {
        var song = TestSong(seconds: every * Double(count + 1))
        var random = SeededRandom(seed: 3)
        for number in 0..<count {
            let time = every * Double(number + 1)
            var click = vDSP.multiply((0..<96).map { _ in noise(&random) },
                                      decay(from: 0.9, to: 0.001, over: 0.002, count: 96))
            click[0] = 0.9
            song.add(click, at: time)
            song.truth.hits.append(HitEvent(time: time, strength: 1))
        }
        return song
    }

    /// The entry of `pads` nearest a time, clamped at the ends, and silence in a song without pads.
    public func pad(at time: Double) -> PadFrame {
        guard !pads.isEmpty else { return PadFrame(level: 0, pitches: []) }
        return pads[min(max(Int((time * 10).rounded()), 0), pads.count - 1)]
    }

    /// Saves the song as a 32-bit float WAV file, so that reading it back gives the same samples.
    public func write(to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: source.count) }
        }
        try file.write(from: buffer)
        file.close()
    }
}

// MARK: - The parts

private extension TestSong {
    init(seconds: Double) {
        samples = [Float](repeating: 0, count: Int((seconds * rate).rounded()))
        truth = Score(duration: Double(samples.count) / rate)
    }

    mutating func add(_ sound: [Float], at time: Double, level: Float = 1) {
        let start = Int((time * rate).rounded())
        let count = min(sound.count, samples.count - start)
        guard count > 0 else { return }
        var level = level
        samples.withUnsafeMutableBufferPointer { samples in
            guard let target = samples.baseAddress else { return }
            vDSP_vsma(sound, 1, &level, target + start, 1, target + start, 1, vDSP_Length(count))
        }
    }

    mutating func addArpeggio(in span: ClosedRange<Double>) {
        for (step, time) in grid(span, every: 1, sounding: noteSound) {
            let chord = chord(at: step)
            var pitch = chord[arpeggioOrder[step % arpeggioOrder.count]]
                + arpeggioOctaves[step % arpeggioOctaves.count]
            while pitch > 84 { pitch -= 12 }
            while pitch < 45 { pitch += 12 }
            add(pluck(pitch, strength: 0.3, cutoff: (3200, 500)), at: time)
            truth.notes.append(NoteEvent(time: time, duration: noteLength, pitch: Double(pitch),
                                         strength: 0.3, clarity: 1))
        }
    }

    mutating func addBass(in span: ClosedRange<Double>) {
        for (step, time) in grid(span, every: 2, sounding: echoDelay + noteSound) {
            var pitch = chord(at: step)[0] + bassLine[step / 2 % bassLine.count]
            while pitch > 50 { pitch -= 12 }
            let sound = pluck(pitch, strength: 0.5, cutoff: (1100, 160))
            let note = NoteEvent(time: time, duration: noteLength, pitch: Double(pitch),
                                 strength: 0.5, clarity: 1)
            add(sound, at: time)
            truth.notes.append(note)

            var echo = note
            echo.time += echoDelay
            echo.strength *= echoLevel
            add(sound, at: echo.time, level: echoLevel)
            echoes.append(echo)
        }
    }

    /// A sine that drops from 120 to 42 Hz, on every beat, the first of each four the loudest.
    mutating func addKicks(in span: ClosedRange<Double>) {
        let sweep = 0.09, fall = log(42.0 / 120)
        let sine: [Float] = (0..<Int(kickSound * rate)).map { index in
            let time = Double(index) / rate
            var cycles = 120 * sweep / fall * (exp(fall * min(time, sweep) / sweep) - 1)
            cycles += 42 * max(time - sweep, 0)
            return Float(sin(2 * .pi * cycles))
        }
        let thump = vDSP.multiply(sine, decay(from: 0.6, to: 0.001, over: 0.32, count: sine.count))
        for (step, time) in grid(span, every: 4, sounding: kickSound) {
            let strength: Float = step % 16 == 0 ? 1 : 0.75
            add(thump, at: time, level: strength)
            truth.kicks.append(HitEvent(time: time, strength: strength))
        }
    }

    /// Two chords that share the span, each swelling as it brightens and then fading into the next.
    mutating func addPads(in span: ClosedRange<Double>) {
        let empty = PadFrame(level: 0, pitches: [])
        let frames = Int((truth.duration * 10).rounded(.up))
        pads += Array(repeating: empty, count: max(frames - pads.count, 0))

        let length = (span.upperBound - span.lowerBound - 0.8) / 2
        let count = Int(((length + 0.8) * rate).rounded())
        let envelope = ramps([(0, 0), (1.3, 1), (length - 0.6, 1), (length + 0.8, 0)], count: count)
        let cutoff = ramps([(0, 350), (length / 2, 1300), (length, 400)], count: count)

        for number in 0..<2 {
            let start = span.lowerBound + Double(number) * length
            let pitches = chords[number].dropFirst().map { $0 + 12 }
            var wave = [Float](repeating: 0, count: count)
            for pitch in pitches {
                for cents in [-6.0, 5] {
                    vDSP.add(wave, sawtooth(hertz(pitch) * pow(2, cents / 1200), count: count), result: &wave)
                }
            }
            // The six saws share one filter setting, so they can be filtered together.
            wave = filtered(wave, .lowpass, resonance: 1, cutoff: { cutoff[$0] })
            add(vDSP.multiply(wave, envelope), at: start, level: 0.028)

            for frame in pads.indices {
                let index = Int(((Double(frame) / 10 - start) * rate).rounded())
                if envelope.indices.contains(index), envelope[index] > pads[frame].level {
                    pads[frame] = PadFrame(level: envelope[index], pitches: pitches.map(Double.init))
                }
            }
        }
    }

    /// Noise above 7 kHz, in eighths, the off-beats the louder.
    mutating func addHats(in span: ClosedRange<Double>, random: inout SeededRandom) {
        let count = Int(hatSound * rate)
        let envelope = decay(from: 0.3, to: 0.001, over: hatSound, count: count)
        for (step, time) in grid(span, every: 2, sounding: hatSound) {
            let strength: Float = step % 4 == 0 ? 0.6 : 1
            let hiss = (0..<count).map { _ in noise(&random) }
            let burst = filtered(hiss, .highpass, resonance: 0, cutoff: { _ in 7000 })
            add(vDSP.multiply(burst, envelope), at: time, level: strength)
            truth.hits.append(HitEvent(time: time, strength: strength))
        }
    }

    /// The sixteenths of the span, counted from its start, at which a sound lasting `sounding` seconds
    /// can begin and still end within the span.
    func grid(_ span: ClosedRange<Double>, every: Int, sounding: Double) -> [(step: Int, time: Double)] {
        let last = Int((span.upperBound - span.lowerBound - sounding) / sixteenth)
        return stride(from: 0, through: last, by: every).map { ($0, span.lowerBound + Double($0) * sixteenth) }
    }

    func chord(at step: Int) -> [Int] {
        chords[step / 32 % chords.count]
    }
}

// MARK: - Sounds

/// A sawtooth and a slightly sharp square through a resonant filter that closes as the note dies.
private func pluck(_ pitch: Int, strength: Float, cutoff: (from: Float, to: Float)) -> [Float] {
    let count = Int(noteSound * rate)
    let frequency = hertz(pitch)
    let square = vDSP.subtract(sawtooth(frequency * 1.004, count: count),
                               sawtooth(frequency * 1.004, count: count, phase: 0.5))
    let closing = decay(from: cutoff.from, to: cutoff.to, over: noteLength, count: count)
    let wave = filtered(vDSP.add(sawtooth(frequency, count: count), square), .lowpass, resonance: 7,
                        cutoff: { closing[$0] })
    let attack = ramps([(0, 0), (0.005, 1)], count: count)
    var envelope = [Float](repeating: strength * 0.22, count: count)
    let attackCount = Int(0.005 * rate)
    let fading = decay(from: strength * 0.22, to: 0.0005, over: noteLength + 0.075, count: count - attackCount)
    envelope.replaceSubrange(attackCount..., with: fading)
    return vDSP.multiply(wave, vDSP.multiply(attack, envelope))
}

private func hertz(_ pitch: Int) -> Double {
    440 * pow(2, Double(pitch - 69) / 12)
}

/// The next number, -1..<1.
private func noise(_ random: inout SeededRandom) -> Float {
    Float(random.next() * 2 - 1)
}

/// A sawtooth between -1 and 1 that starts `phase` of the way through its cycle.
func sawtooth(_ frequency: Double, count: Int, phase: Double = 0) -> [Float] {
    let step = frequency / rate
    let cycles = vDSP.ramp(withInitialValue: phase, increment: step, count: count)
    var fraction = [Double](repeating: 0, count: count)
    vDSP_vfracD(cycles, 1, &fraction, 1, vDSP_Length(count))
    var wave = vDSP.doubleToFloat(vDSP.add(-1, vDSP.multiply(2, fraction)))

    // Round off the sample either side of each drop (PolyBLEP), or it would alias into false pitches. Only
    // the samples around each expected drop are visited, but the correction reads the same fraction as the
    // wave, so the two always agree on which side of the drop a sample is. Needs a period over 4 samples.
    var drop = -phase / step
    while drop < Double(count + 1) {
        let near = Int(drop.rounded(.down))
        for index in max(near - 1, 0)..<max(min(near + 3, count), 0) {
            let t = fraction[index]
            if t < step {
                let past = Float(t / step)
                wave[index] -= 2 * past - past * past - 1
            } else if t > 1 - step {
                let short = Float((t - 1) / step)
                wave[index] -= short * short + 2 * short + 1
            }
        }
        drop += 1 / step
    }
    return wave
}

private enum FilterKind { case lowpass, highpass }

/// A second-order filter as Web Audio defines it, with `resonance` in decibels. The cutoff, in Hz, is
/// read every 64 samples.
private func filtered(_ input: [Float], _ kind: FilterKind, resonance: Double,
                      cutoff: (Int) -> Float) -> [Float] {
    // vDSP keeps the filter's history in the two samples before the ones it writes.
    let padded = [0, 0] + input
    var output = [Float](repeating: 0, count: padded.count)
    let damping = 2 * pow(10, resonance / 20)
    padded.withUnsafeBufferPointer { source in
        output.withUnsafeMutableBufferPointer { target in
            guard let source = source.baseAddress, let target = target.baseAddress else { return }
            for start in stride(from: 0, to: input.count, by: 64) {
                let angle = 2 * .pi * Double(cutoff(start)) / rate
                let cosine = cos(angle), alpha = sin(angle) / damping
                let middle = kind == .lowpass ? 1 - cosine : -(1 + cosine)
                let outer = abs(middle) / 2
                let coefficients = [outer, middle, outer, -2 * cosine, 1 - alpha].map { Float($0 / (1 + alpha)) }
                vDSP_deq22(source + start, 1, coefficients, target + start, 1,
                           vDSP_Length(min(64, input.count - start)))
            }
        }
    }
    return Array(output.dropFirst(2))
}

/// Straight lines between (seconds, value) points, holding the last value beyond them.
private func ramps(_ points: [(time: Double, value: Float)], count: Int) -> [Float] {
    var curve = [Float](repeating: points.last?.value ?? 0, count: count)
    curve.withUnsafeMutableBufferPointer { curve in
        guard let base = curve.baseAddress else { return }
        for (from, to) in zip(points, points.dropFirst()) {
            let first = Int((from.time * rate).rounded()), end = Int((to.time * rate).rounded())
            guard first < min(end, count) else { continue }
            var value = from.value, step = (to.value - from.value) / Float(end - first)
            vDSP_vramp(&value, &step, base + first, 1, vDSP_Length(min(end, count) - first))
        }
    }
    return curve
}

/// An exponential glide from one positive value to another, which then holds.
private func decay(from: Float, to: Float, over seconds: Double, count: Int) -> [Float] {
    vForce.exp(ramps([(0, log(from)), (seconds, log(to))], count: count))
}

// MARK: - Scoring

/// How well a list of found times agrees with the true ones.
public struct Match {
    public let found, missed, extra: Int
}

/// Pairs each found time with at most one true time no more than `within` seconds away.
public func match(_ found: [Double], _ truth: [Double], within: Double) -> Match {
    let found = found.sorted(), truth = truth.sorted()
    var next = 0, matched = 0, pairs = 0
    // Both lists are in order, so taking the earliest possible partner makes the most pairs.
    while next < found.count && matched < truth.count {
        if abs(found[next] - truth[matched]) <= within {
            pairs += 1
            next += 1
            matched += 1
        } else if found[next] < truth[matched] {
            next += 1
        } else {
            matched += 1
        }
    }
    return Match(found: pairs, missed: truth.count - pairs, extra: found.count - pairs)
}
