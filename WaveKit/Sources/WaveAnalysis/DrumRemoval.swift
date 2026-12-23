import Accelerate
import Foundation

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

/// A song with its bass drums taken away.
struct Undrummed {
    var rest: [Float]
    /// Notes that were taken away with the drum, being the same at most strikes.
    var notes: [NoteCandidate] = []
}

/// The song with its bass drums taken away, so that their sweeps are not heard as notes and do not hide
/// the bass. A song's bass drum mostly sounds the same each time, while what plays with it changes: the
/// middle value of each sample over all the strikes is the drum alone. A note that is the same at most
/// strikes is taken away with it, and is then looked for in what was taken.
func removingKicks(_ samples: [Float], at times: [Double]) -> Undrummed {
    // Fewer strikes than this cannot be told from what plays with them.
    guard times.count >= 4 else { return Undrummed(rest: samples) }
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
    return Undrummed(rest: rest, notes: notes(struckWith: drum, at: starts, times: times, in: low))
}

// MARK: - Notes struck with the drum

/// The part of a strike that is read for a note, from its start: after the sweep is over.
private let afterSweep = beforeKick + Int(outputRate) * 6 / 100
private let steadyLength = kickLength - afterSweep

/// A note that sounds with the drum at most of its strikes is in `drum`. A drum ends as a bare tone, or nearly
/// one, so a tone with a strong third harmonic after the sweep is such a note. It is returned for each strike
/// that has it.
private func notes(struckWith drum: [Float], at starts: [Int], times: [Double], in low: [Float]) -> [NoteCandidate] {
    let transform = Transform(size: transformSize)
    let steady = spectrum(of: drum, from: afterSweep, length: steadyLength, transform)

    /// The strongest amplitude within 2% of `frequency`, and where it is.
    func peak(_ spectrum: [Float], near frequency: Double) -> (frequency: Double, amplitude: Float) {
        let slack = max(frequency * 0.02, 4)
        let bins = Int((frequency - slack) / binWidth)...Int((frequency + slack) / binWidth)
        let best = bins.max { spectrum[$0] < spectrum[$1] }!
        return (Double(best) * binWidth, spectrum[best])
    }

    // The lowest peak from 40 to 200 Hz with such a harmonic: a saw's or a square's is a third of its
    // fundamental. Weaker than half the drum's tail, it is only what the middle values left over.
    let least = max(0.004, 0.5 * vDSP.maximum(steady[Int(30 / binWidth)..<Int(400 / binWidth)]))
    let fundamental = (Int(40 / binWidth)..<Int(200 / binWidth)).first { bin in
        guard steady[bin] > least, steady[bin] > steady[bin - 1], steady[bin] >= steady[bin + 1] else { return false }
        return peak(steady, near: 3 * Double(bin) * binWidth).amplitude > 0.2 * steady[bin]
    }
    guard let fundamental else { return [] }
    let frequency = Double(fundamental) * binWidth
    let overtones = (2...6).map { peak(steady, near: Double($0) * frequency) }
        .filter { $0.amplitude > 0.1 * steady[fundamental] }
    let level = vDSP.sum(overtones.map(\.amplitude))
    // The steady part has died down some way. The overtones above the sweep, at the start of the strike,
    // tell how far.
    let whole = spectrum(of: drum, from: beforeKick, length: 8192, transform)
    let clear = overtones.filter { $0.frequency > 150 }
    let faded = clear.isEmpty ? 1
        : vDSP.sum(clear.map { peak(whole, near: $0.frequency).amplitude }) / vDSP.sum(clear.map(\.amplitude))
    let amplitude = sqrt(overtones.reduce(steady[fundamental] * steady[fundamental]) { $0 + $1.amplitude * $1.amplitude })
    let pitch = (69 + 12 * log2(frequency / 440)).rounded()

    return zip(starts, times).compactMap { start, time in
        // Only at the strikes that have it.
        let strike = spectrum(of: low, from: start + afterSweep, length: steadyLength, transform)
        let here = vDSP.sum(overtones.map { peak(strike, near: $0.frequency).amplitude })
        guard here > 0.5 * level else { return nil }
        return NoteCandidate(time: time, duration: Double(steadyLength) / outputRate, pitch: pitch,
                             amplitude: amplitude * faded * min(here / level, 1.5), prominence: 2, suddenness: 1)
    }
}
