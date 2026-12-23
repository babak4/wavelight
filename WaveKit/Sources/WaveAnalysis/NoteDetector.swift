import Accelerate
import Foundation
import WaveCore

private let hop = Int(outputRate) / 100

/// Samples at the start of a stretch of sound, other than a song's first, in which what was already sounding
/// looks new, as nothing is known of what came before. A caller that analyses a song in pieces must overlap
/// them by more than this, and drop the candidates this close to the start of each piece after the first.
let noteSettlingTime = 1.0

/// Finds the pitched notes, in order of time. Takes 48 kHz mono samples.
///
/// Times are those of the onsets, counted from the first sample. Strengths are 0...1, against the loudest
/// notes within 30 s and the loudest of all these samples. Clarity, also 0...1, is how far a note stands
/// out from what else is sounding; the doubtful ones are low.
func detectNotes(_ samples: [Float]) -> [NoteEvent] {
    rateNotes(noteCandidates(samples))
}

/// Something that may be a note, before it is weighed against the rest of the song.
struct NoteCandidate: Sendable {
    /// Seconds from the first sample. A caller joining pieces of a song adds where the piece begins.
    var time: Double
    let duration: Double
    /// MIDI note number, whole.
    let pitch: Double
    /// The amplitude of what is new at the note's frequency and its overtones together.
    let amplitude: Float
    /// The amplitude of its peak over the average of the spectrum around it.
    let prominence: Float
    /// 0...1, and over a half if it began suddenly enough to be struck.
    let suddenness: Float
}

/// What may be notes in 48 kHz mono samples, in order of time. See `noteSettlingTime`.
func noteCandidates(_ samples: [Float]) -> [NoteCandidate] {
    let drums = removingKicks(samples, at: detectKicks(samples).map(\.time))
    let s = spectrogram(drums.rest, window: 2048)
    let long = spectrogram(drums.rest, window: 4096)
    let starts = onsets(in: s)
    let transform = Transform(size: transformSize)
    let found = concurrentMap(starts.count) { number -> [NoteCandidate] in
        let next = number + 1 < starts.count ? starts[number + 1].frame : starts[number].frame + 20
        return candidates(in: drums.rest, at: starts[number], until: next, s, long, transform)
    }.flatMap { $0 }
    return distinct((found + drums.notes).sorted { $0.time < $1.time })
}

/// The same pitch again within 80 ms is the same note, heard at two onsets: the first stands, and takes
/// the louder of the two.
private func distinct(_ found: [NoteCandidate]) -> [NoteCandidate] {
    var kept: [NoteCandidate] = []
    var latest: [Double: Int] = [:]
    for candidate in found {
        if let index = latest[candidate.pitch], candidate.time - kept[index].time < 0.085 {
            if candidate.amplitude > kept[index].amplitude {
                let time = kept[index].time
                kept[index] = candidate
                kept[index].time = time
            }
        } else {
            latest[candidate.pitch] = kept.count
            kept.append(candidate)
        }
    }
    return kept
}

/// Rates the candidates of a whole song, in order of time, against each other.
func rateNotes(_ found: [NoteCandidate]) -> [NoteEvent] {
    /// How loud the loud ones are: all but the top twentieth are quieter. Never less than -40 dB, so that
    /// next to nothing is not made much of.
    func loud(_ amplitudes: [Float]) -> Float {
        guard !amplitudes.isEmpty else { return 0.01 }
        return max(amplitudes.sorted()[(amplitudes.count - 1) * 19 / 20], 0.01)
    }
    let whole = loud(found.map(\.amplitude))
    var first = 0, end = 0

    return found.map { candidate in
        // Within 15 s either way.
        while found[first].time < candidate.time - 15 { first += 1 }
        while end < found.count, found[end].time <= candidate.time + 15 { end += 1 }
        let nearby = loud(found[first..<end].map(\.amplitude))

        let strength = 0.5 * candidate.amplitude / nearby + 0.5 * candidate.amplitude / whole
        // A note shows if it is loud enough and clear of its surroundings, and began suddenly. Either
        // failing makes it doubtful.
        let standing = candidate.amplitude / nearby * min(sqrt(candidate.prominence / 2), 1.3) / 0.6
        return NoteEvent(time: candidate.time, duration: candidate.duration, pitch: candidate.pitch,
                         strength: min(strength, 1), clarity: max(0, min(standing, candidate.suddenness, 1)))
    }
}

// MARK: - Onsets

/// A moment at which something new begins.
private struct Onset {
    let frame: Int
    /// How suddenly: the climb in level there, as a share of the level it climbs to.
    let sharpness: Float
}

/// Low, so that a note struck over loud held sounds is not passed over. Whether each pitch there is new is
/// judged by itself.
private let leastSharp: Float = 0.02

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
let transformSize = 32_768
let binWidth = outputRate / Double(transformSize)
/// Samples looked at from an onset, 85-170 ms: as far as the next onset, within these bounds.
private let shortestPiece = 4096
private let longestPiece = 8192

/// A peak in the spectrum just after an onset.
private struct Peak {
    let frequency: Double
    let amplitude: Float
    /// How much of the amplitude was not there before the onset, and is not yet put down to a note.
    var fresh: Float
    /// The amplitude over the average of the spectrum around it.
    let prominence: Float
    /// 0...1, and over a half if this frequency shows that it was struck.
    let struck: Float
}

/// How a frequency's level ran up to an onset and just after it.
private struct Course {
    /// 150 ms before, 50 ms before, and 40 ms after.
    let earlier, before, after: Float
    /// The highest in the second before.
    let highest: Float
    /// The lowest just before, in short frames, which can find a short silence.
    let gap: Float

    /// `short` and `long` are the spectrograms of 2048 and 4096 samples.
    init(of frequency: Double, at frame: Int, _ short: Spectrogram, _ long: Spectrogram) {
        func level(_ s: Spectrogram, _ index: Int) -> Float {
            guard index >= 0 else { return 0 }
            let bin = max(Int((frequency * Double(s.window) / outputRate).rounded()), 1)
            return s.frames[min(index, s.frames.count - 1)][bin - 1...bin + 1].max()!
        }
        earlier = level(long, frame - 15)
        before = level(long, frame - 5)
        after = level(long, frame + 4)
        highest = (frame - 100...frame - 5).reduce(0) { max($0, level(long, $1)) }
        gap = (frame - 12...frame - 3).reduce(.greatestFiniteMagnitude) { min($0, level(short, $1)) }
    }
}

/// The amplitudes, as of sines, in the `length` samples from `first`.
func spectrum(of samples: [Float], from first: Int, length: Int, _ transform: Transform) -> [Float] {
    var piece = [Float](repeating: 0, count: transform.size)
    let lower = max(first, 0), upper = min(first + length, samples.count)
    if lower < upper { piece.replaceSubrange(lower - first..<upper - first, with: samples[lower..<upper]) }
    let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: length,
                           isHalfWindow: false)
    vDSP.multiply(piece[0..<length], hann, result: &piece[0..<length])
    // The transform returns twice the sum.
    return vDSP.multiply(1 / vDSP.sum(hann), transform.magnitudes(of: piece))
}

/// The peaks between 40 Hz and 6 kHz after the onset at `frame`, lowest first.
private func peaks(in samples: [Float], at frame: Int, length: Int, _ short: Spectrogram, _ long: Spectrogram,
                   _ transform: Transform) -> [Peak] {
    let start = frame * hop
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

        let course = Course(of: frequency, at: frame, short, long)
        let slack = max(2, Int((frequency * 0.015 / binWidth).rounded()))
        var old = vDSP.maximum(before[max(bin - slack, 0)...bin + slack])
        // A held sound wavers, and each swell of it looks new against the moment before. So unless the level
        // here falls away from the onset as a struck note's does, or there was silence just before, it must
        // be louder than it has been for a second.
        if course.after < 1.1 * amplitude, course.gap > 0.1 * amplitude { old = max(old, course.highest) }
        // Struck, if most of it arrived at once, on a level well below.
        let rise = (course.after - course.before) / amplitude
        let jump = course.after / max(course.earlier, 1e-4)
        let struck = min((rise - 0.6) / 0.4 + 0.5, log2(max(jump, 1e-4) / 2.5) / 2 + 0.5)
        let wide = max(8, Int((frequency * 0.3 / binWidth).rounded()))
        let around = vDSP.mean(after[max(bin - wide, 0)..<bin + wide])
        // Sounds that are in step add as they are, and unrelated ones as their squares do. Taking them away
        // halfway between the two neither loses a note struck over a held one nor makes much of its wavering.
        return Peak(frequency: frequency, amplitude: amplitude,
                    fresh: pow(max(0, pow(amplitude, 1.5) - pow(old, 1.5)), 1 / 1.5),
                    prominence: amplitude / around, struck: max(0, min(struck, 1)))
    }
}

// MARK: - Notes

/// The most that a note's overtones, from the second up, are likely to reach against its fundamental.
private let overtoneLimits: [Float] = [0.45, 0.45, 0.3, 0.35, 0.25, 0.25, 0.2, 0.2, 0.2,
                                       0.15, 0.15, 0.15, 0.15, 0.15, 0.15]

/// What may be notes among what begins at `onset`, MIDI 28-100.
private func candidates(in samples: [Float], at onset: Onset, until next: Int, _ short: Spectrogram,
                        _ long: Spectrogram, _ transform: Transform) -> [NoteCandidate] {
    let length = min(max((next - onset.frame) * hop, shortestPiece), longestPiece)
    var peaks = peaks(in: samples, at: onset.frame, length: length, short, long, transform)
    var found: [NoteCandidate] = []
    // A sudden onset in the whole sound is enough for any pitch that is new there.
    let sudden = max(0, min((onset.sharpness - 0.1) / 0.2, 1))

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
        let candidate = NoteCandidate(time: Double(onset.frame) * short.hop,
                                      duration: duration(of: pitch, from: onset.frame, short), pitch: pitch,
                                      amplitude: sqrt(energy), prominence: peak.prominence,
                                      suddenness: max(sudden, peak.struck))
        // Two peaks that round to the same semitone are one note: the louder.
        if found.last?.pitch != pitch {
            found.append(candidate)
        } else if candidate.amplitude > found[found.count - 1].amplitude {
            found[found.count - 1] = candidate
        }
    }
    return found
}

/// How long the note's fundamental stays above a quarter of its first level, up to 4 s. Rough for low
/// notes, which the short frames cannot tell apart.
private func duration(of pitch: Double, from frame: Int, _ s: Spectrogram) -> Double {
    let bin = max(Int((440 * pow(2, (pitch - 69) / 12) * Double(s.window) / outputRate).rounded()), 1)
    func level(_ index: Int) -> Float { s.frames[index][bin - 1...bin + 1].max()! }
    let last = min(frame + 400, s.frames.count - 1)
    let start = (frame...min(frame + 6, last)).max { level($0) < level($1) }!
    let quarter = level(start) / 4
    let end = (start...last).first { level($0) < quarter } ?? last
    return Double(max(end - frame, 1)) * s.hop
}
