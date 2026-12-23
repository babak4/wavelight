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
    rateNotes(noteCandidates(samples, kicks: detectKicks(samples)))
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
    /// The amplitude of the loudest peak sounding with it.
    let loudest: Float
    /// The amplitude of what is new in the first 40 ms: the more, the nearer the note's start is to `time`.
    let promptness: Float
    /// 0...1, and over a half if it began suddenly enough to be struck.
    let suddenness: Float
}

/// What may be notes in 48 kHz mono samples, in order of time. `kicks` are those that `detectKicks` finds in
/// them. See `noteSettlingTime`.
func noteCandidates(_ samples: [Float], kicks: [HitEvent]) -> [NoteCandidate] {
    let drums = removingKicks(samples, at: kicks.map(\.time))
    let s = spectrogram(drums.rest, window: 2048)
    let starts = onsets(in: s)
    let transform = Transform(size: transformSize)
    let found = concurrentMap(starts.count) { number -> [NoteCandidate] in
        let next = number + 1 < starts.count ? starts[number + 1] : starts[number] + 20
        return candidates(in: drums.rest, at: starts[number], until: next, s, transform, drums.taken)
    }.flatMap { $0 }
    return distinct(found.sorted { $0.time < $1.time })
}

/// The same pitch again within 80 ms is the same note, heard at two onsets or in two pieces of a song that
/// overlap: the first stands, unless the note clearly began at the second. Takes candidates in order of time.
func distinct(_ found: [NoteCandidate]) -> [NoteCandidate] {
    var kept: [NoteCandidate] = []
    var latest: [Double: Int] = [:]
    for candidate in found {
        if let index = latest[candidate.pitch], candidate.time - kept[index].time < 0.085 {
            if candidate.promptness > 1.5 * kept[index].promptness { kept[index] = candidate }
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
        // A note shows if it is loud enough, against its surroundings and what else is sounding, and began
        // suddenly. Either failing makes it doubtful.
        let standing = candidate.amplitude / max(nearby, 1.5 * candidate.loudest) * min(sqrt(candidate.prominence / 2), 1.3) / 0.5
        return NoteEvent(time: candidate.time, duration: candidate.duration, pitch: candidate.pitch,
                         strength: min(strength, 1), clarity: max(0, min(standing, candidate.suddenness, 1)))
    }
}

// MARK: - Onsets

/// Low, so that a note struck over loud held sounds is not passed over. Whether each pitch there is new is
/// judged by itself.
private let leastSharp: Float = 0.02

/// The frames where the spectrum suddenly gains, below 5 kHz, which is above any note and below the noise of cymbals.
private func onsets(in s: Spectrogram) -> [Int] {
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
        // How suddenly: the climb in level there, as a share of the level it climbs to.
        return climb / levels[index..<min(index + 6, count)].max()! > leastSharp ? index : nil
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
    /// What of it was new in the first 40 ms.
    let prompt: Float
    /// What is new here over the most that is new within 10 Hz: 1 at the frequency of something new.
    let own: Float
    /// The amplitude over the average of the spectrum around it.
    let prominence: Float
    /// The energy around it and its overtones, just after the onset over just before.
    let gain: Float
    /// Whether it swelled up after a gap.
    let swells: Bool
}

/// Tells what began at a moment from what was already sounding, frequency by frequency.
///
/// A held sound may waver, but slowly: how it goes, seen at its own frequency, is a gentle curve through the
/// moment. A struck note is a step. The weights here find the height of the step, blind to any straight line.
private struct StepFinder: Sendable {
    /// Samples looked at to either side of the moment.
    let reach: Int
    let weights: [Float]

    /// The step is somewhere within `unsure` samples of the moment. What was sounding is a line of this order.
    init(reach: Int, unsure: Int, order: Int) {
        self.reach = reach
        let position = (0..<2 * reach).map { (Double($0) + 0.5) / Double(reach) - 1 }
        let gentle = position.map { pow(cos(.pi * $0 / 2), 2) }
        func sum(_ a: [Double], _ b: [Double]) -> Double { a.indices.reduce(0) { $0 + gentle[$1] * a[$1] * b[$1] } }

        let edge = Double(unsure) / Double(reach)
        var shape = position.map { abs($0) < edge ? sin(.pi * $0 / edge / 2) : $0 < 0 ? -1 : 1 }
        // Take from the step what each line has in common with it.
        var lines: [[Double]] = []
        for power in 0...order {
            var line = position.map { pow($0, Double(power)) }
            for other in lines {
                let share = sum(line, other) / sum(other, other)
                line = line.indices.map { line[$0] - share * other[$0] }
            }
            let share = sum(shape, line) / sum(line, line)
            shape = shape.indices.map { shape[$0] - share * line[$0] }
            lines.append(line)
        }
        // A step of 1 is to give 1.
        let whole = sum(shape, position.map { $0 < 0 ? 0 : 1 })
        weights = shape.indices.map { Float(gentle[$0] * shape[$0] / whole) }
    }

    /// Finds how much began.
    static let step = StepFinder(reach: 6144, unsure: 960, order: 1)
    /// Finds how much began at once. It is less able to tell it from what was sounding.
    static let prompt = StepFinder(reach: 2048, unsure: 480, order: 0)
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

/// `count` samples from `first`, with silence before the song and after it.
private func stretch(of samples: [Float], from first: Int, count: Int) -> [Float] {
    if first >= 0, first + count <= samples.count { return Array(samples[first..<first + count]) }
    return (first..<first + count).map { samples.indices.contains($0) ? samples[$0] : 0 }
}

/// The levels of a sine and of its first two overtones at some samples, seen through windows of `count` samples.
private func levels(of frequency: Double, in samples: [Float], at centres: [Int], window count: Int) -> [[Float]] {
    let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
    return (1...3).map { number in
        let angle = (0..<count).map { Float(2 * .pi * frequency * Double(number) / outputRate * Double($0)) }
        let cosine = vDSP.multiply(hann, vForce.cos(angle)), sine = vDSP.multiply(hann, vForce.sin(angle))
        return centres.map { centre in
            let piece = stretch(of: samples, from: centre - count / 2, count: count)
            return hypot(vDSP.dot(piece, cosine), vDSP.dot(piece, sine))
        }
    }
}

/// How suddenly a frequency begins at an onset. A struck note jumps, however loud it was a moment ago. A held
/// sound that swells, beats or trembles climbs more slowly.
private func suddenness(of frequency: Double, in samples: [Float], at start: Int) -> Float {
    // Every 5 ms, from 60 ms before the onset to 60 ms after it.
    let centres = (-12...12).map { start + $0 * 240 }
    func most(_ levels: [Float]) -> Float { max(vDSP.maximum(levels[13...]), 1e-9) }
    /// The most that comes within 25 ms.
    func fastest(_ levels: [Float]) -> Float { (10..<22).reduce(0) { max($0, levels[$1] - levels[$1 - 5]) } }
    func together(_ levels: [[Float]]) -> [Float] {
        centres.indices.map { index in sqrt(levels.reduce(0) { $0 + $1[index] * $1[index] }) }
    }
    let short = levels(of: frequency, in: samples, at: centres, window: 1024), all = together(short)
    let long = together(levels(of: frequency, in: samples, at: centres, window: 2048))
    // Of the level it reaches, and of what it climbs to get there.
    let ofLevel = min(fastest(short[0]) / most(short[0]), fastest(all) / most(all))
    let ofClimb = fastest(long) / max(most(long) - vDSP.minimum(long[..<13]), 1e-9)
    return ofLevel + 1.45 * min(ofClimb, 1)
}

/// The most that comes within 25 ms of the level that a frequency reaches by 0.2 s after an onset.
private func climb(of frequency: Double, in samples: [Float], at start: Int) -> Float {
    let levels = levels(of: frequency, in: samples, at: (-1...8).map { start + $0 * 1200 }, window: 1024)[0]
    return levels.indices.dropFirst().reduce(0) { max($0, levels[$1] - levels[$1 - 1]) } / max(vDSP.maximum(levels), 1e-9)
}

/// The least that is heard of a frequency in the 0.15 s before an onset, over the most in the 0.1 s after it.
/// Between two notes there is next to nothing. Its overtones are counted in, as vibrato and detune leave one of
/// them sounding. A `low` note is looked at by itself, in a longer window, or its neighbours would be heard too.
private func gap(of frequency: Double, in samples: [Float], before start: Int, low: Bool) -> Float {
    let all = levels(of: frequency, in: samples, at: (-15...10).map { start + $0 * 480 }, window: low ? 4096 : 1024)
    let together = low ? all[0] : all[0].indices.map { index in sqrt(all.reduce(0) { $0 + $1[index] * $1[index] }) }
    return vDSP.minimum(together[...15]) / max(vDSP.maximum(together[15...]), 1e-9)
}

/// The peaks between 40 Hz and 6 kHz after the onset at `frame`, lowest first. `taken` is the drums that were
/// taken out of `samples`.
private func peaks(in samples: [Float], at frame: Int, length: Int, _ s: Spectrogram, _ transform: Transform,
                   _ taken: [Float]) -> [Peak] {
    let start = frame * hop
    let after = spectrum(of: samples, from: start, length: length, transform)
    let before = spectrum(of: samples, from: start - shortestPiece - hop / 2, length: shortestPiece, transform)
    // Taking away a drum is never quite exact.
    let drum = taken.isEmpty ? [] : spectrum(of: taken, from: start, length: length, transform)

    /// The transform of the samples from `start + offset`, weighted, with phases counted from `start`.
    func weighted(_ weights: [Float], from offset: Int) -> (real: [Float], imaginary: [Float]) {
        var piece = [Float](repeating: 0, count: transform.size)
        for index in weights.indices where samples.indices.contains(start + offset + index) {
            piece[(offset + index + transform.size) % transform.size] = weights[index] * samples[start + offset + index]
        }
        return transform.values(of: piece)
    }
    let steps = weighted(StepFinder.step.weights, from: -StepFinder.step.reach)
    let prompts = weighted(StepFinder.prompt.weights, from: -StepFinder.prompt.reach)
    let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: StepFinder.step.reach,
                           isHalfWindow: false)
    let present = weighted(vDSP.multiply(1 / vDSP.sum(hann), hann), from: 0)

    /// The energy within a semitone of a frequency and of its first overtones. Vibrato moves it about in there.
    func energy(_ levels: [Float], _ frequency: Double) -> Float {
        (1...6).map { frequency * Double($0) }.filter { $0 < 18_000 }.reduce(0) { sum, wanted in
            let slack = max(wanted * 0.0595, 12)
            return sum + vDSP.sumOfSquares(levels[Int((wanted - slack) / binWidth)...Int((wanted + slack) / binWidth)])
        }
    }
    let soon = length == shortestPiece ? after : spectrum(of: samples, from: start, length: shortestPiece, transform)

    let range = Int(40 / binWidth)..<Int(6000 / binWidth)
    let least = max(0.03 * vDSP.maximum(after[range]), 0.0005)
    // Half the width of the main lobe and its first side lobes.
    let lobes = Int((3.5 * outputRate / Double(length) / binWidth).rounded())
    let near = Int((10 / binWidth).rounded())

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

        /// How much of a step is in the phase of what is there after it. A sound that ends is a step too, but
        /// not in that phase.
        func along(_ steps: (real: [Float], imaginary: [Float])) -> Float {
            let real = present.real[bin], imaginary = present.imaginary[bin]
            return max((steps.real[bin] * real + steps.imaginary[bin] * imaginary) / max(hypot(real, imaginary), 1e-9), 0)
        }
        let new = along(steps), prompt = along(prompts)
        let step = hypot(steps.real[bin], steps.imaginary[bin])
        // What is new stands at its own frequency. Beside a held one there is only the edge of it.
        let own = step / (bin - near...bin + near).reduce(Float(0)) { max($0, hypot(steps.real[$1], steps.imaginary[$1])) }
        let gain = energy(soon, frequency) / max(energy(before, frequency), 1e-12)
        let wide = max(8, Int((frequency * 0.3 / binWidth).rounded()))
        let around = vDSP.mean(after[max(bin - wide, 0)..<bin + wide])
        // A note may swell up in a tenth of a second, after a moment without anything at its pitch.
        // The gap between low notes is hard to see, and what else is near them fills it.
        let low = frequency < 200
        // Where a drum was louder, what is left of it may swell too.
        let swells = own > 0.15 && gain > (low ? 4 : 16)
            && (drum.isEmpty || vDSP.maximum(drum[bin - near...bin + near]) < amplitude)
            && gap(of: frequency, in: samples, before: start, low: low) < (low ? 0.3 : 0.15)
            && climb(of: frequency, in: samples, at: start) > 0.2
        let fresh = max(min(new, amplitude), swells ? amplitude - vDSP.maximum(before[bin - near...bin + near]) : 0)
        return Peak(frequency: frequency, amplitude: amplitude,
                    fresh: own > 0.2 || swells ? max(fresh - 0.1 * (drum.isEmpty ? 0 : drum[bin]), 0) : 0,
                    prompt: prompt, own: own, prominence: amplitude / around, gain: gain, swells: swells)
    }
}

// MARK: - Notes

/// The most that a note's overtones, from the second up, are likely to reach against its fundamental.
private let overtoneLimits: [Float] = [0.55, 0.45, 0.3, 0.35, 0.25, 0.25, 0.2, 0.2, 0.2,
                                       0.15, 0.15, 0.15, 0.15, 0.15, 0.15]

/// The peaks at the overtones of `frequency`, with the most that each is likely to reach against it.
private func overtones(of frequency: Double, among peaks: [Peak], after number: Int) -> [(peak: Int, most: Float)] {
    var found: [(Int, Float)] = []
    var other = number + 1
    for (index, limit) in overtoneLimits.enumerated() {
        let wanted = frequency * Double(index + 2)
        let tolerance = max(wanted * 0.02, 4)
        while other < peaks.count, peaks[other].frequency < wanted - tolerance { other += 1 }
        var near = other
        while near < peaks.count, peaks[near].frequency <= wanted + tolerance {
            found.append((near, limit))
            near += 1
        }
    }
    return found
}

/// What may be notes among what begins at `onset`, MIDI 28-100.
private func candidates(in samples: [Float], at onset: Int, until next: Int, _ s: Spectrogram,
                        _ transform: Transform, _ taken: [Float]) -> [NoteCandidate] {
    let length = min(max((next - onset) * hop, shortestPiece), longestPiece)
    var peaks = peaks(in: samples, at: onset, length: length, s, transform, taken)
    let loudest = peaks.map(\.amplitude).max() ?? 0
    var found: [NoteCandidate] = []

    // What the overtones of what was already sounding may reach.
    var held = [Float](repeating: 0, count: peaks.count)
    for number in peaks.indices {
        let old = peaks[number].amplitude - peaks[number].fresh
        for (other, most) in overtones(of: peaks[number].frequency, among: peaks, after: number) where old > 0.001 {
            held[other] += most * old
        }
    }
    // Held sounds waver, and their overtones faster than they do. A rise at an overtone of a held sound is
    // likely that.
    let shares = peaks.indices.map { held[$0] / max(peaks[$0].fresh, 1e-6) }
    /// 0...1, and over a half if it was struck. The weights are those that best told struck notes from held
    /// sounds with vibrato, tremolo or detune, in made-up mixes.
    func struck(_ number: Int) -> Float {
        let peak = peaks[number]
        if peak.swells, shares[number] < 0.8 { return 1 }
        let score = suddenness(of: peak.frequency, in: samples, at: onset * hop)
            + (peak.gain < 1 ? 0.4 : 0.17) * log2(min(max(peak.gain, 0.25), 16)) - 0.25 * min(shares[number], 2)
        return min(max((score - 1.84) / 0.12 + 0.5, 0), 1)
    }

    // From the lowest up, each note accounts for as much of the peaks at its overtones as it plausibly can.
    // What is left of them may be notes of their own.
    for number in peaks.indices {
        let peak = peaks[number]
        let pitch = (69 + 12 * log2(peak.frequency / 440)).rounded()
        // More than -48 dB of it must be new, and a fair part of what is there.
        guard (28...100).contains(pitch), peak.fresh > 0.004, peak.fresh > 0.35 * peak.amplitude else { continue }

        var energy = peak.fresh * peak.fresh
        for (other, most) in overtones(of: peak.frequency, among: peaks, after: number) {
            let taken = min(peaks[other].fresh, most * peak.fresh)
            energy += taken * taken
            peaks[other].fresh -= taken
        }
        let candidate = NoteCandidate(time: Double(onset) * s.hop, duration: duration(of: pitch, from: onset, s),
                                      pitch: pitch, amplitude: sqrt(energy), prominence: peak.prominence,
                                      loudest: loudest, promptness: peak.prompt, suddenness: struck(number))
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
