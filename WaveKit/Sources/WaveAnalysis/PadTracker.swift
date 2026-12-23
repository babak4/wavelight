import Accelerate
import WaveCore

/// Finds the pads: what is held longer than 0.5 s at one pitch. There is a frame for every 0.1 s of the 48 kHz
/// mono samples, from the first. Levels are 0...1, and pitches, up to 3, are strongest first.
func trackPads(_ samples: [Float]) -> [PadFrame] {
    ratePads(padFrames(samples), loud: loudMeanSquare(meanSquares(samples)))
}

/// The pads before they are weighed against the rest of the song: each level is the amplitude of what is held.
func padFrames(_ samples: [Float]) -> [PadFrame] {
    let count = (samples.count + curveStep - 1) / curveStep
    let transform = Transform(size: transformSize)
    // 170 ms around each moment: long enough to tell the notes of a chord apart.
    let window = 8192
    // Every bin that is looked at, and those around it that it is compared with.
    let bins = highestBin + neighbourhood + 1
    let spectra = concurrentMap(count) { frame in
        Array(spectrum(of: samples, from: frame * curveStep - window / 2, length: window, transform)[..<bins])
    }
    let held = heldPart(of: spectra)
    return concurrentMap(count) { frame in
        let tones = tones(in: held[frame])
        let amplitude = sqrt(tones.reduce(0) { $0 + $1.amplitude * $1.amplitude })
        return PadFrame(level: amplitude, pitches: pitches(of: tones))
    }
}

/// Levels against the loudest that is held in the whole song, or against half the amplitude of the song's loud
/// parts if that is more. So a song whose held sounds are all faint ones does not have them made much of.
/// `loud` is the song's `loudMeanSquare`.
func ratePads(_ frames: [PadFrame], loud: Float) -> [PadFrame] {
    guard !frames.isEmpty else { return [] }
    let levels = frames.map(\.level).sorted()
    let full = max(levels[(levels.count - 1) * 19 / 20], 0.5 * sqrt(loud))
    return frames.map { frame in
        let level = min(frame.level / full, 1)
        // What is next to nothing has no shape.
        return PadFrame(level: level, pitches: level < 0.05 ? [] : frame.pitches)
    }
}

// MARK: - What is held

/// The frames on each side that, with the one in the middle, are 0.6 s from first to last.
private let halfHold = 3

/// What of each frequency lasts: the most that it stays at or above throughout some run of frames that
/// includes the moment. Plucked notes and drums die away too soon to count, while a slow swell is followed
/// exactly on its way up and down.
private func heldPart(of spectra: [[Float]]) -> [[Float]] {
    /// Of the frames within reach of each, the least or the most. There is silence beyond the ends.
    func each(_ frames: [[Float]], _ combine: @Sendable ([Float], [Float]) -> [Float]) -> [[Float]] {
        let silence = [Float](repeating: 0, count: frames.first?.count ?? 0)
        return concurrentMap(frames.count) { middle in
            (middle - halfHold + 1...middle + halfHold).reduce(
                frames.indices.contains(middle - halfHold) ? frames[middle - halfHold] : silence
            ) { combine($0, frames.indices.contains($1) ? frames[$1] : silence) }
        }
    }
    return each(each(spectra) { vDSP.minimum($0, $1) }) { vDSP.maximum($0, $1) }
}

// MARK: - Pitches

private struct Tone {
    let frequency: Double
    var amplitude: Float
}

/// 100 Hz to 5 kHz. Lower than that a bass line, whose notes are too close together there to be told apart, would
/// look like one held note.
private let lowestBin = Int(100 / binWidth), highestBin = Int(5000 / binWidth)
/// The bins on each side that a peak has to stand out from.
private let neighbourhood = 30
/// The quietest tone, as an amplitude: -66 dB.
private let quietestTone: Float = 0.0005

/// The peaks that stand out of a spectrum, lowest first. Noise has no such peaks to speak of.
private func tones(in spectrum: [Float]) -> [Tone] {
    (lowestBin...highestBin).compactMap { bin in
        let here = spectrum[bin]
        guard here > quietestTone, here > spectrum[bin - 1], here >= spectrum[bin + 1],
              here > 3 * vDSP.mean(spectrum[max(bin - neighbourhood, 0)...bin + neighbourhood]),
              // Not a side lobe of a much louder peak.
              vDSP.maximum(spectrum[bin - 15...bin + 15]) * 0.08 <= here
        else { return nil }
        // A parabola through the logarithms places the peak between the bins.
        let left = log(max(spectrum[bin - 1], 1e-9)), middle = log(here), right = log(max(spectrum[bin + 1], 1e-9))
        let offset = 0.5 * (left - right) / (left - 2 * middle + right)
        return Tone(frequency: (Double(bin) + Double(offset)) * binWidth, amplitude: here)
    }
}

/// The most that the second harmonic of a note, and those above it, are likely to reach against it.
private let harmonicLimits: [Float] = [1, 0.7, 0.5, 0.35, 0.25]

/// The MIDI note numbers of up to 3 tones, strongest first. From the lowest up, each takes from the tones at
/// its harmonics what they are likely to owe to it, so that a chord is not mistaken for the overtones of its
/// lowest note.
private func pitches(of found: [Tone]) -> [Double] {
    var tones = found
    for number in tones.indices {
        // As it is by now: what was only an overtone of a lower tone has nothing of its own to claim.
        let tone = tones[number]
        for (index, limit) in harmonicLimits.enumerated() {
            let wanted = tone.frequency * Double(index + 2)
            for other in number + 1..<tones.count where abs(tones[other].frequency / wanted - 1) < 0.02 {
                tones[other].amplitude = max(tones[other].amplitude - limit * tone.amplitude, 0)
            }
        }
    }

    let strongest = tones.map(\.amplitude).max() ?? 0
    var pitches: [Double] = []
    for tone in tones.sorted(by: { $0.amplitude > $1.amplitude }) {
        guard pitches.count < 3, tone.amplitude > 0.2 * strongest else { break }
        let pitch = 69 + 12 * log2(tone.frequency / 440)
        // Two peaks within half a semitone are one note, a little out of tune with itself.
        if pitches.allSatisfy({ abs($0 - pitch) > 0.5 }) { pitches.append(pitch) }
    }
    return pitches
}
