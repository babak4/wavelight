import Accelerate
import Foundation
import WaveCore

private let hop = Int(outputRate) / 100

/// Finds the pitched notes, in order of time. Takes 48 kHz mono samples.
///
/// Times are those of the onsets, counted from the first sample. Strengths are 0...1, against the loudest
/// notes within 30 s and the loudest of all these samples. Clarity, also 0...1, is how far a note stands
/// out from what else is sounding; the doubtful ones are low.
func detectNotes(_ samples: [Float]) -> [NoteEvent] {
    let undrummed = withoutKicks(samples, at: detectKicks(samples).map(\.time))
    let s = spectrogram(undrummed, window: 2048)
    let starts = onsets(in: s)
    let transform = Transform(size: transformSize)
    let found = concurrentMap(starts.count) { number -> [Candidate] in
        let next = number + 1 < starts.count ? starts[number + 1].frame : starts[number].frame + 20
        return candidates(in: undrummed, at: starts[number], until: next, transform)
    }.flatMap { $0 }
    return notes(from: found, s)
}

// MARK: - Onsets

/// A moment at which something new begins.
private struct Onset {
    let frame: Int
    /// How suddenly: the climb in level there, as a share of the level it climbs to.
    let sharpness: Float
}

/// Onsets less sharp than this are swells, or one held sound beating against another.
private let leastSharp: Float = 0.1

/// Where the spectrum suddenly gains, below 5 kHz, which is above any note and below the noise of cymbals.
private func onsets(in s: Spectrogram) -> [Onset] {
    let bins = 1..<214
    let count = s.frames.count
    let silence = [Float](repeating: 0, count: s.window / 2 + 1)
    func frame(_ index: Int) -> [Float] { s.frames.indices.contains(index) ? s.frames[index] : silence }

    let climbs = (0..<count).map { index -> Float in
        let now = frame(index + 1), before = frame(index - 1), earlier = frame(index - 2)
        // Against the neighbouring bins too, so that a wavering pitch does not pass for a new one.
        return bins.reduce(0) { sum, bin in
            sum + max(0, now[bin] - max(before[bin - 1], before[bin], before[bin + 1], earlier[bin]))
        }
    }
    let levels = (0..<count).map { vDSP.sum(frame($0)[bins]) }

    return (0..<count).compactMap { index in
        // The fastest climb within 50 ms either way; of equal ones, the first.
        let climb = climbs[index]
        guard climb > 0.004,
              climbs[max(index - 5, 0)..<index].allSatisfy({ $0 < climb }),
              climbs[index..<min(index + 6, count)].allSatisfy({ $0 <= climb })
        else { return nil }
        let sharpness = climb / levels[index..<min(index + 6, count)].max()!
        return sharpness > leastSharp ? Onset(frame: index, sharpness: sharpness) : nil
    }
}

// MARK: - Pitches

/// Zero-padded well past the longest piece looked at, so that peaks can be placed between its true bins.
private let transformSize = 32_768
private let binWidth = outputRate / Double(transformSize)
/// Samples looked at from an onset, 85-170 ms: as far as the next onset, within these bounds.
private let shortestPiece = 4096
private let longestPiece = 8192

/// A peak in the spectrum just after an onset.
private struct Peak {
    let frequency: Double
    let amplitude: Float
    /// How much of the amplitude was not there just before the onset, and is not yet put down to a note.
    var fresh: Float
    /// The amplitude over the average of the spectrum around it.
    let prominence: Float
}

/// The amplitudes, as of sines, in the `length` samples from `first`.
private func spectrum(of samples: [Float], from first: Int, length: Int, _ transform: Transform) -> [Float] {
    var piece = [Float](repeating: 0, count: transform.size)
    let lower = max(first, 0), upper = min(first + length, samples.count)
    if lower < upper { piece.replaceSubrange(lower - first..<upper - first, with: samples[lower..<upper]) }
    let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: length,
                           isHalfWindow: false)
    vDSP.multiply(piece[0..<length], hann, result: &piece[0..<length])
    // The transform returns twice the sum.
    return vDSP.multiply(1 / vDSP.sum(hann), transform.magnitudes(of: piece))
}

/// The peaks between 40 Hz and 6 kHz after sample `start`, lowest first.
private func peaks(in samples: [Float], at start: Int, length: Int, _ transform: Transform) -> [Peak] {
    let after = spectrum(of: samples, from: start, length: length, transform)
    // What was still sounding in the 85 ms that ended 5 ms before. No longer, or a note struck again would
    // be hidden by its own last striking.
    let before = spectrum(of: samples, from: start - shortestPiece - hop / 2, length: shortestPiece, transform)
    let range = Int(40 / binWidth)..<Int(6000 / binWidth)
    let least = max(0.03 * vDSP.maximum(after[range]), 0.0005)
    // Half the width of the main lobe and its first side lobes.
    let lobes = Int((3.5 * outputRate / Double(length) / binWidth).rounded())

    return range.compactMap { bin -> Peak? in
        let here = after[bin]
        guard here > least, here > after[bin - 1], here >= after[bin + 1],
              // Not a side lobe of a much louder peak.
              vDSP.maximum(after[max(bin - lobes, 0)...bin + lobes]) * 0.08 <= here
        else { return nil }

        // A parabola through the logarithms places the peak between the bins.
        let left = log(max(after[bin - 1], 1e-9)), middle = log(here), right = log(max(after[bin + 1], 1e-9))
        let offset = 0.5 * (left - right) / (left - 2 * middle + right)
        let amplitude = exp(middle - 0.25 * (left - right) * offset)
        let frequency = (Double(bin) + Double(offset)) * binWidth

        let slack = max(2, Int((frequency * 0.015 / binWidth).rounded()))
        let old = vDSP.maximum(before[max(bin - slack, 0)...bin + slack])
        let wide = max(8, Int((frequency * 0.3 / binWidth).rounded()))
        let around = vDSP.mean(after[max(bin - wide, 0)..<bin + wide])
        // Sounds that are in step add as they are, and unrelated ones as their squares do. Taking them away
        // halfway between the two neither loses a note struck over a held one nor makes much of its wavering.
        return Peak(frequency: frequency, amplitude: amplitude,
                    fresh: pow(max(0, pow(amplitude, 1.5) - pow(old, 1.5)), 1 / 1.5),
                    prominence: amplitude / around)
    }
}

// MARK: - Notes

/// Something that may be a note.
private struct Candidate {
    let frame: Int
    /// MIDI note number, whole.
    let pitch: Double
    /// The amplitude of what is new at the note's frequency and its overtones together.
    let amplitude: Float
    let prominence: Float
    let sharpness: Float
}

/// The most that a note's overtones, from the second up, are likely to reach against its fundamental.
private let overtoneLimits: [Float] = [0.45, 0.45, 0.3, 0.35, 0.25, 0.25, 0.2, 0.2, 0.2,
                                       0.15, 0.15, 0.15, 0.15, 0.15, 0.15]

/// What may be notes among what begins at `onset`, MIDI 28-100.
private func candidates(in samples: [Float], at onset: Onset, until next: Int,
                        _ transform: Transform) -> [Candidate] {
    let length = min(max((next - onset.frame) * hop, shortestPiece), longestPiece)
    var peaks = peaks(in: samples, at: onset.frame * hop, length: length, transform)
    var found: [Candidate] = []

    // From the lowest up, each note accounts for as much of the peaks at its overtones as it plausibly can.
    // What is left of them may be notes of their own.
    for number in peaks.indices {
        let peak = peaks[number]
        let pitch = (69 + 12 * log2(peak.frequency / 440)).rounded()
        // More than -48 dB of it must be new, and a fair part of what is there.
        guard (28...100).contains(pitch), peak.fresh > 0.004, peak.fresh > 0.35 * peak.amplitude else { continue }

        var energy = peak.fresh * peak.fresh
        var other = number + 1
        for (index, limit) in overtoneLimits.enumerated() {
            let wanted = peak.frequency * Double(index + 2)
            let tolerance = max(wanted * 0.02, 4)
            while other < peaks.count, peaks[other].frequency < wanted - tolerance { other += 1 }
            var near = other
            while near < peaks.count, peaks[near].frequency <= wanted + tolerance {
                let taken = min(peaks[near].fresh, limit * peak.fresh)
                energy += taken * taken
                peaks[near].fresh -= taken
                near += 1
            }
        }
        let candidate = Candidate(frame: onset.frame, pitch: pitch, amplitude: sqrt(energy),
                                  prominence: peak.prominence, sharpness: onset.sharpness)
        // Two peaks within a semitone are one note: the louder.
        if found.last?.pitch != pitch {
            found.append(candidate)
        } else if candidate.amplitude > found[found.count - 1].amplitude {
            found[found.count - 1] = candidate
        }
    }
    return found
}

/// Rates the candidates against each other.
private func notes(from found: [Candidate], _ s: Spectrogram) -> [NoteEvent] {
    /// How loud the loud ones are: all but the top twentieth are quieter. Never less than -40 dB, so that
    /// next to nothing is not made much of.
    func loud(_ amplitudes: [Float]) -> Float {
        guard !amplitudes.isEmpty else { return 0.01 }
        return max(amplitudes.sorted()[(amplitudes.count - 1) * 19 / 20], 0.01)
    }
    let whole = loud(found.map(\.amplitude))
    // 15 s either way, in frames.
    let reach = 1500
    var first = 0, end = 0

    return found.map { candidate in
        while found[first].frame < candidate.frame - reach { first += 1 }
        while end < found.count, found[end].frame <= candidate.frame + reach { end += 1 }
        let nearby = loud(found[first..<end].map(\.amplitude))

        let strength = 0.5 * candidate.amplitude / nearby + 0.5 * candidate.amplitude / whole
        // A note shows if it is loud enough and clear of its surroundings, and began suddenly. Either
        // failing makes it doubtful.
        let standing = candidate.amplitude / nearby * min(sqrt(candidate.prominence / 2), 1.3) / 0.7
        let suddenness = (candidate.sharpness - leastSharp) / (2 * leastSharp)
        return NoteEvent(time: Double(candidate.frame) * s.hop, duration: duration(of: candidate, s),
                         pitch: candidate.pitch, strength: min(strength, 1),
                         clarity: max(0, min(standing, suddenness, 1)))
    }
}

/// How long the note's fundamental stays above a quarter of its first level, up to 4 s. Rough for low
/// notes, which the short frames cannot tell apart.
private func duration(of candidate: Candidate, _ s: Spectrogram) -> Double {
    let bin = max(Int((440 * pow(2, (candidate.pitch - 69) / 12) * Double(s.window) / outputRate).rounded()), 1)
    func level(_ frame: Int) -> Float { s.frames[frame][bin - 1...bin + 1].max()! }
    let last = min(candidate.frame + 400, s.frames.count - 1)
    let start = (candidate.frame...min(candidate.frame + 6, last)).max { level($0) < level($1) }!
    let quarter = level(start) / 4
    let end = (start...last).first { level($0) < quarter } ?? last
    return Double(max(end - candidate.frame, 1)) * s.hop
}

// MARK: - Bass drums

private let beforeKick = Int(outputRate) / 50
/// Above a bass drum's sweep, and above the overtones that a bass note struck with every drum would leave
/// behind, which would otherwise be heard as notes of their own.
private let drumCeiling = 700.0
private let kickLength = Int(outputRate) * 25 / 100

/// What is below `drumCeiling`, with nothing delayed.
private func bottom(of samples: [Float]) -> [Float] {
    let reach = 240
    var filter = (-reach...reach).map { offset -> Float in
        let x = 2 * drumCeiling / outputRate * Double(offset)
        let sinc = offset == 0 ? 1 : sin(.pi * x) / (.pi * x)
        return Float(sinc * (0.5 + 0.5 * cos(.pi * Double(offset) / Double(reach + 1))))
    }
    filter = vDSP.divide(filter, vDSP.sum(filter))
    let silence = [Float](repeating: 0, count: reach)
    return vDSP.downsample(silence + samples + silence, decimationFactor: 1, filter: filter)
}

/// The song with its bass drums taken away, so that their sweeps are not heard as notes and do not hide
/// the bass. A song's bass drum mostly sounds the same each time, while what plays with it changes: the
/// middle value of each sample over all the strikes is the drum alone. A note that is the same at every
/// strike counts as part of the drum.
private func withoutKicks(_ samples: [Float], at times: [Double]) -> [Float] {
    // Fewer strikes than this cannot be told from what plays with them.
    guard times.count >= 4 else { return samples }
    // Only the bottom of the drum is taken away, where it sweeps.
    let low = bottom(of: samples)
    func piece(from first: Int, count: Int) -> [Float] {
        (first..<first + count).map { low.indices.contains($0) ? low[$0] : 0 }
    }
    var starts = times.map { Int(($0 * outputRate).rounded()) - beforeKick }
    let compared = beforeKick + Int(outputRate) / 10, reach = Int(outputRate) / 80

    // First against a typical strike, then against the drum that came of that, which holds nothing else.
    var reference = piece(from: starts[starts.count / 2], count: compared)
    var drum: [Float] = [], gains: [Float] = []
    for _ in 0..<3 {
        // Line the strikes up, to the sample: their times are only known to 10 ms.
        for number in starts.indices {
            let around = piece(from: starts[number] - reach, count: compared + 2 * reach)
            let likeness = vDSP.correlate(around, withKernel: reference)
            starts[number] += Int(vDSP.indexOfMaximum(likeness).0) - reach
        }
        // How loud each strike is against it: the middle ratio where it is loudest, which what else is
        // sounding pushes up as often as down.
        let loud = 0.3 * vDSP.maximumMagnitude(reference)
        let telling = reference.indices.filter { abs(reference[$0]) > loud }
        gains = starts.map { start in
            let strike = piece(from: start, count: compared)
            let ratios = telling.map { strike[$0] / reference[$0] }.sorted()
            return max(ratios.isEmpty ? 1 : ratios[ratios.count / 2], 0.1)
        }

        let strikes = zip(starts, gains).map { vDSP.multiply(1 / $1, piece(from: $0, count: kickLength)) }
        drum = (0..<kickLength).map { index in
            let values = strikes.map { $0[index] }.sorted()
            return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
        reference = Array(drum.prefix(compared))
    }
    // Ends it gently.
    let fade = Int(outputRate) / 100
    for index in 0..<fade { drum[kickLength - 1 - index] *= Float(index) / Float(fade) }

    var rest = samples
    for (start, gain) in zip(starts, gains) {
        for index in max(-start, 0)..<max(min(kickLength, rest.count - start), 0) {
            rest[start + index] -= gain * drum[index]
        }
    }
    return rest
}
