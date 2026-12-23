import Accelerate
import Foundation
import WaveCore

/// Finds the bass drums, and the other hits: unpitched sounds above 1.5 kHz. Takes 48 kHz mono samples.
/// Times are those of the onsets, counted from the first sample. Strengths are 0...1, against the strongest
/// of their kind in these samples.
func detectHits(_ samples: [Float]) -> (kicks: [HitEvent], hits: [HitEvent]) {
    let found = hitRises(samples)
    return (rateRises(found.kicks), rateHits(found.hits))
}

/// The bass drums alone, as `detectHits` finds them. Much quicker, as nothing has to be separated.
func detectKicks(_ samples: [Float]) -> [HitEvent] {
    rateRises(kickRises(in: samples, spectrogram(samples, window: 2048)))
}

/// What may be bass drums and other hits, before they are weighed against the rest of the song. A caller
/// analysing a song in pieces joins these, and then rates them all together.
func hitRises(_ samples: [Float]) -> (kicks: [Rise], hits: [Rise]) {
    let whole = spectrogram(samples, window: 2048)
    return (kickRises(in: samples, whole), highRises(in: split(whole).percussive))
}

// MARK: - Rises

/// A sudden rise in the level of a band of frequencies.
struct Rise: Sendable {
    /// The frame at which the level climbs fastest, which is about where the sound begins. A caller joining pieces
    /// of a song adds where the piece begins.
    var frame: Int
    /// How far the level climbs.
    let size: Float
    /// Whether it sounds like the kind of drum looked for.
    var isDrum = false
}

/// The sudden rises among `bins`, of at least `floor`.
private func rises(in s: Spectrogram, bins: Range<Int>, floor: Float) -> [Rise] {
    let levels = s.frames.map { sqrt(vDSP.sumOfSquares($0[bins])) }
    // The song counts as silent beyond its ends.
    func level(_ frame: Int) -> Float { levels.indices.contains(frame) ? levels[frame] : 0 }
    let climbs = levels.indices.map { level($0 + 1) - level($0 - 1) }

    return levels.indices.compactMap { frame -> Rise? in
        // The fastest climb within 80 ms either way; of equal ones, the first.
        let climb = climbs[frame]
        guard climb > 0,
              climbs[max(frame - 8, 0)..<frame].allSatisfy({ $0 < climb }),
              climbs[frame..<min(frame + 9, climbs.count)].allSatisfy({ $0 <= climb })
        else { return nil }
        let before = (frame - 6..<frame).map(level).min() ?? 0
        let peak = (frame...frame + 6).map(level).max()!
        // Two low notes that beat against each other swell again and again, no louder than the last time.
        let recent = (frame - 11..<frame - 3).map(level).max()!
        // A small swell on top of a loud sound is not sudden.
        return peak - before >= max(floor, before / 4) && peak > recent * 1.05
            ? Rise(frame: frame, size: peak - before) : nil
    }
}

/// An event for each drum among the rises of a song that is not far short of the biggest rise, as strong as
/// its size is against the strongest of them.
func rateRises(_ rises: [Rise]) -> [HitEvent] {
    // The third biggest, so that one freak bang cannot silence everything else.
    let biggest = rises.map(\.size).sorted(by: >).prefix(3).last ?? 0
    let drums = rises.filter { $0.isDrum && $0.size >= biggest * 0.15 }
    let sizes = drums.map(\.size).sorted()
    guard !sizes.isEmpty else { return [] }
    let strongest = sizes[(sizes.count - 1) * 9 / 10]
    return drums.map { HitEvent(time: Double($0.frame) * frameTime, strength: min($0.size / strongest, 1)) }
}

/// Seconds from the frame where the level of a hit climbs fastest to where the hit begins. Each frame looks 21 ms
/// ahead, so the climb is under way before the hit is reached. Measured, on average over where a hit falls between
/// two frames: by 9 to 11 ms for a click or noise that dies within 40 ms, 6 to 8 ms for noise that dies over 80 to
/// 300 ms, 4 ms with a 5 ms attack and 1 ms with a 10 ms one. This value brings every sudden hit to within half a
/// video frame; a slowly starting one is then up to 11 ms late. Bass drums and notes have no such common lead: how
/// each starts matters more.
private let hitLead = 0.0075

/// The events for the other hits of a song, as `rateRises` gives them, at the times they begin.
func rateHits(_ rises: [Rise]) -> [HitEvent] {
    rateRises(rises).map { HitEvent(time: $0.time + hitLead, strength: $0.strength) }
}

// MARK: - Bass drums

/// The quietest low sound that can be a kick, as an amplitude: -40 dB.
private let lowFloor: Float = 0.01
/// The highest frequency a kick can have fallen to.
private let highestKickFrequency = 125.0

private func kickRises(in samples: [Float], _ s: Spectrogram) -> [Rise] {
    // Bins 1...5 are 23-117 Hz.
    var candidates = rises(in: s, bins: 1..<6, floor: lowFloor)
    guard !candidates.isEmpty else { return [] }
    let low = LowSound(samples)
    for index in candidates.indices {
        candidates[index].isDrum = low.isKick(at: Double(candidates[index].frame) * s.hop)
    }
    return candidates
}

/// The bottom of the song, at 2000 samples a second, and the pitch of what starts in it.
private struct LowSound {
    private static let step = 24
    private static let rate = outputRate / Double(step)
    /// Samples each pitch is measured over: 40 ms.
    private static let window = 80
    private static let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                          count: window, isHalfWindow: false)
    /// Quarter semitones from 30 to 200 Hz.
    private static let frequencies = (0...131).map { 30 * pow(2, Double($0) / 48) }
    private static let waves = frequencies.map { frequency -> (cosine: [Float], sine: [Float]) in
        let angles = (0..<window).map { Float(2 * .pi * frequency * Double($0) / rate) }
        return (vForce.cos(angles), vForce.sin(angles))
    }

    private let samples: [Float]
    private let tones = ToneFit(rate: Self.rate)

    init(_ song: [Float]) {
        // A windowed sinc that passes what is below 250 Hz. It is symmetrical and centred on the sample
        // it makes, so nothing is delayed.
        let reach = 240
        var filter = (-reach...reach).map { offset -> Float in
            let x = 2 * 250 / outputRate * Double(offset)
            let sinc = offset == 0 ? 1 : sin(.pi * x) / (.pi * x)
            return Float(sinc * (0.5 + 0.5 * cos(.pi * Double(offset) / Double(reach + 1))))
        }
        filter = vDSP.divide(filter, vDSP.sum(filter))
        let silence = [Float](repeating: 0, count: reach)
        samples = vDSP.downsample(silence + song + silence, decimationFactor: Self.step, filter: filter)
    }

    func isKick(at time: Double) -> Bool {
        let onset = Int((time * Self.rate).rounded())
        // A sound out of near silence whose cycles can be seen to grow longer needs no more asking.
        if fallsCycleByCycle(from: onset) { return true }
        // Otherwise it must be more than a steady note beginning, and its pitch must be seen to fall, or
        // not to hold at all.
        return !isNote(from: onset) && fallsOrWanders(from: onset)
    }

    /// Whether what begins at `onset` is a steady note. So it is taken to be if the song ends too soon to tell.
    private func isNote(from onset: Int) -> Bool {
        // It is looked for 50-140 ms after the onset, and then in the 100 ms from 5 ms after it, against
        // the 150 ms that ended 10 ms before.
        guard onset + 280 <= samples.count else { return true }
        return steadyNoteExplains(piece(onset + 10, 200), before: piece(onset - 320, 300),
                                  later: piece(onset + 100, 180), using: tones, quietest: lowFloor)
    }

    /// The amplitude at each of `frequencies` over the window that starts at sample `first`.
    private func spectrum(from first: Int) -> [Float] {
        var piece = (first..<first + Self.window).map { samples.indices.contains($0) ? samples[$0] : 0 }
        // Take away any offset, weighted as the window will weigh it, so that it does not pass for a low tone.
        piece = vDSP.add(-vDSP.dot(piece, Self.hann) / vDSP.sum(Self.hann), piece)
        vDSP.multiply(piece, Self.hann, result: &piece)
        let scale = 2 / vDSP.sum(Self.hann)
        return Self.waves.map { scale * hypot(vDSP.dot(piece, $0.cosine), vDSP.dot(piece, $0.sine)) }
    }

    /// Whether the strongest low frequency of what is new falls, going by 40 ms windows, or never holds.
    private func fallsOrWanders(from onset: Int) -> Bool {
        // Whatever else is sounding is taken away, so that the pitch is that of the new sound. It is measured
        // up to 10 ms before the onset, and may be dying away: by how much it lost over the 40 ms before that.
        let measured = onset - Self.window - 20
        let already = spectrum(from: measured)
        let earlier = spectrum(from: measured - Self.window)
        let remains = min(vDSP.sum(already) / max(vDSP.sum(earlier), 1e-9), 1)

        /// The strongest low frequency of what is new in the window at `start`, in semitones above 30 Hz.
        func pitch(from start: Int) -> (pitch: Double, level: Float) {
            let left = powf(remains, Float(start - measured) / Float(Self.window))
            let new = vDSP.subtract(spectrum(from: start), vDSP.multiply(left, already))
            let (index, level) = vDSP.indexOfMaximum(new)
            return (Double(index) / 4, level)
        }

        // Every 10 ms for 0.2 s, as far as the samples go.
        let heard = stride(from: onset, through: onset + 400, by: 20)
            .prefix { $0 + Self.window <= samples.count }
            .map(pitch)
        // It takes windows 0 and 40 ms after the onset to hear a fall.
        guard heard.count > 4 else { return false }
        let later = heard[4]
        // Only the first few, or the next note would count.
        let loudest = heard.prefix(5).map(\.level).max()!
        let settled = 30 * pow(2, later.pitch / 12)
        guard loudest >= lowFloor, settled <= highestKickFrequency, later.pitch > 0 else { return false }

        let audible = max(lowFloor / 4, loudest * 0.03)
        // The onset may be placed a little late, after the steepest part of a quick fall, so look just
        // before it too.
        let before = pitch(from: onset - 20)
        let began = before.level >= audible ? max(before.pitch, heard[0].pitch) : heard[0].pitch
        if later.level >= audible, began - later.pitch > 2 { return true }
        // Too close to the end to tell whether it holds its pitch.
        guard heard.count > 10 else { return false }
        return !holdsAPitch(heard.map { $0.level >= audible ? $0.pitch : nil })
    }

    /// Whether the pitch stays put, to a semitone either way, for 100 ms: seven windows in a row.
    private func holdsAPitch(_ pitches: [Double?]) -> Bool {
        (0...pitches.count - 7).contains { start in
            let run = pitches[start..<start + 7].compactMap { $0 }
            return run.count == 7 && run.max()! - run.min()! <= 2
        }
    }

    /// The sample at `index`, the song being silent beyond its ends.
    private func sample(_ index: Int) -> Float { samples.indices.contains(index) ? samples[index] : 0 }

    private func piece(_ first: Int, _ count: Int) -> [Float] { (first..<first + count).map(sample) }

    private func loudest(_ range: Range<Int>) -> Float { range.map { abs(sample($0)) }.max()! }

    /// Whether a sound that begins out of near silence falls by more than 2 semitones, going by the time
    /// between one crossing of zero and the next: half a cycle each, far finer than any window.
    private func fallsCycleByCycle(from onset: Int) -> Bool {
        let peak = loudest(onset..<onset + 120)
        // Where two sounds together cross zero says nothing about the pitch of either.
        guard peak >= lowFloor, loudest(onset - 120..<onset - 40) < 0.08 * peak,
              let first = (onset - 40..<onset + 40).first(where: { abs(sample($0)) > 0.1 * peak })
        else { return false }

        // Where the sound begins, and then each crossing, to a fraction of a sample.
        var crossings = [Double(first)]
        var swing: Float = 0
        for index in first..<max(first, min(onset + 260, samples.count - 1)) {
            let here = samples[index], next = samples[index + 1]
            swing = max(swing, abs(here))
            // Ripples about zero, far smaller than the sound, are not its cycles.
            if (here > 0) != (next > 0), swing > 0.05 * peak {
                crossings.append(Double(index) + Double(here / (here - next)))
                swing = 0
            }
        }
        /// The pitch of each half cycle, in semitones above 1 Hz.
        let pitches = zip(crossings.dropFirst(), crossings).map { 12 * log2(Self.rate / (2 * ($0 - $1))) }

        // What it has come down to: those that end 40 to 100 ms after the onset.
        let late = pitches.indices.filter { (Double(onset + 80)...Double(onset + 200)).contains(crossings[$0 + 1]) }
        guard let from = late.first, from >= 3 else { return false }
        let settled = late.map { pitches[$0] }.sorted()[late.count / 2]
        guard (30...highestKickFrequency).contains(pow(2, settled / 12)) else { return false }

        func fallsSteadily(from start: Int) -> Bool {
            (start + 1...from).allSatisfy { pitches[$0] <= pitches[$0 - 1] + 0.3 }
        }
        // The first half cycle is only as sure as the start found for it, so a fall that depends on it has
        // to be seen in the second too.
        return pitches[1] - settled > 2 && fallsSteadily(from: 1)
            || pitches[0] - settled > 2 && pitches[1] - settled > 0.5 && fallsSteadily(from: 0)
    }
}

// MARK: - Other hits

/// The quietest hit, as the level of everything above 1.5 kHz.
private let highFloor: Float = 0.015

private func highRises(in percussive: Spectrogram) -> [Rise] {
    // Bin 64 is 1.5 kHz. The last bin, at half the sample rate, is left out so the rest divide into whole
    // bands of 750 Hz.
    let bins = 64..<percussive.window / 2
    var found = rises(in: percussive, bins: bins, floor: highFloor)
    for index in found.indices {
        // Two frames on, the window holds as much of the new sound as it will before that starts to die.
        let after = percussive.frames[min(found[index].frame + 2, percussive.frames.count - 1)]
        found[index].isDrum = flatness(of: after[bins]) > 0.4
    }
    return found
}

/// How evenly the energy is spread between neighbouring frequencies, 0...1. Noise is about 0.6, and the
/// separate overtones of a pitched sound are near 0. It is judged over 750 Hz at a time, so that a sound
/// being brighter or duller overall makes no difference.
private func flatness(of magnitudes: ArraySlice<Float>) -> Float {
    var geometric: Float = 0, arithmetic: Float = 0
    for start in stride(from: magnitudes.startIndex, to: magnitudes.endIndex, by: 32) {
        let power = magnitudes[start..<min(start + 32, magnitudes.endIndex)].map { $0 * $0 + 1e-12 }
        arithmetic += vDSP.mean(power)
        geometric += exp(vDSP.mean(vForce.log(power)))
    }
    return arithmetic > 0 ? geometric / arithmetic : 0
}
