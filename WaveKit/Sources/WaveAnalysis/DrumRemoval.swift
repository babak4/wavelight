import Accelerate
import Foundation

/// Samples of a strike looked at from before it.
let beforeKick = Int(outputRate) / 50
/// Above a bass drum's sweep, and above the overtones that a bass note struck with every drum would leave
/// behind, which would otherwise be heard as notes of their own.
let drumCeiling = 700.0
private let kickLength = Int(outputRate) * 25 / 100

/// What is below a frequency, with nothing delayed. A filter that reaches further cuts more sharply.
func bottom(of samples: [Float], below ceiling: Double = drumCeiling, reach: Int = 240) -> [Float] {
    var filter = (-reach...reach).map { offset -> Float in
        let x = 2 * ceiling / outputRate * Double(offset)
        let sinc = offset == 0 ? 1 : sin(.pi * x) / (.pi * x)
        return Float(sinc * (0.5 + 0.5 * cos(.pi * Double(offset) / Double(reach + 1))))
    }
    filter = vDSP.divide(filter, vDSP.sum(filter))
    let silence = [Float](repeating: 0, count: reach)
    return vDSP.downsample(silence + samples + silence, decimationFactor: 1, filter: filter)
}

/// The middle value of each sample over several stretches of sound.
private func middle(of pieces: [[Float]]) -> [Float] {
    pieces[0].indices.map { index in
        let values = pieces.map { $0[index] }.sorted()
        return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
    }
}

/// A song with its bass drums taken away.
struct Undrummed {
    var rest: [Float]
    /// What was taken away. Empty if there was nothing to take.
    var taken: [Float] = []
}

/// How many samples before `noticed` a typical strike begins. 0 if that cannot be told.
private func beginning(of strike: [Float], before noticed: Int) -> Int {
    let block = 240, clear = 0.25 * vDSP.maximumMagnitude(strike)
    var first = noticed
    while first >= block, vDSP.maximumMagnitude(strike[first - block..<first]) > clear { first -= block }
    return first >= block ? noticed - first : 0
}

/// The song with its bass drums taken away, so that their sweeps are not heard as notes and do not hide
/// the bass. A song's bass drum mostly sounds the same each time, while what plays with it changes: the
/// middle value of each sample over all the strikes is the drum, and whatever is played with most strikes.
/// `Drum` tells the two apart.
func removingKicks(_ samples: [Float], at times: [Double]) -> Undrummed {
    // Fewer strikes than this cannot be told from what plays with them.
    guard times.count >= 4 else { return Undrummed(rest: samples) }
    // Only the bottom of the drum is taken away, where it sweeps.
    let low = bottom(of: samples)
    func piece(from first: Int, count: Int) -> [Float] {
        (first..<first + count).map { low.indices.contains($0) ? low[$0] : 0 }
    }
    var starts = times.map { Int(($0 * outputRate).rounded()) - beforeKick }
    let compared = beforeKick + Int(outputRate) / 10, lead = Int(outputRate) * 8 / 100, reach = Int(outputRate) / 25

    // First against a typical strike, then against the drum that came of that, which holds nothing else.
    var reference = piece(from: starts[starts.count / 2], count: compared)
    var drum: [Float] = [], gains: [Float] = [], strikes: [[Float]] = []
    for _ in 0..<3 {
        // Line the strikes up, to the sample: their times are only known to 10 ms.
        for number in starts.indices {
            let around = piece(from: starts[number] - reach, count: compared + 2 * reach)
            let likeness = vDSP.correlate(around, withKernel: reference)
            starts[number] += Int(vDSP.indexOfMaximum(likeness).0) - reach
        }
        // A strike that takes long to fall is noticed late: go back to where it begins.
        let early = beginning(of: middle(of: starts.map { piece(from: $0 - lead, count: lead + compared) }), before: lead + beforeKick)
        for number in starts.indices { starts[number] -= early }
        reference = middle(of: starts.map { piece(from: $0, count: compared) })
        // How loud each strike is against it: the middle ratio where it is loudest, which what else is
        // sounding pushes up as often as down.
        let loud = 0.3 * vDSP.maximumMagnitude(reference)
        let telling = reference.indices.filter { abs(reference[$0]) > loud }
        gains = starts.map { start in
            let strike = piece(from: start, count: compared)
            let ratios = telling.map { strike[$0] / reference[$0] }.sorted()
            return max(ratios.isEmpty ? 1 : ratios[ratios.count / 2], 0.1)
        }

        strikes = zip(starts, gains).map { vDSP.multiply(1 / $1, piece(from: $0, count: kickLength)) }
        drum = middle(of: strikes)
        reference = Array(drum.prefix(compared))
    }
    let found = Drum(typical: drum, strikes: strikes) { range in
        // Only the strikes that the next does not cut short.
        let long = starts.indices.filter { $0 + 1 == starts.count || starts[$0 + 1] - starts[$0] > range.upperBound }
        guard long.count >= 4 else { return nil }
        return middle(of: long.map { vDSP.multiply(1 / gains[$0], piece(from: starts[$0] + range.lowerBound, count: range.count)) })
    }
    let kick = found.sound
    var rest = samples
    for (number, (start, gain)) in zip(starts, gains).enumerated() {
        // The next strike cuts this one off.
        let next = number + 1 < starts.count ? starts[number + 1] - start : kick.count
        let length = min(kick.count, max(next, 0))
        for index in max(-start, 0)..<max(min(length, rest.count - start), 0) {
            let fade = length < kick.count ? min(Float(length - index) / 480, 1) : 1
            rest[start + index] -= gain * fade * kick[index]
        }
    }
    if found.distorted {
        // The overtones of the start of a distorted drum go on above the ceiling. They are gone when the sweep is half over.
        let above = vDSP.subtract(samples, low)
        let count = min(beforeKick + Int(outputRate * max(0.06, 3 * found.fall)), kickLength)
        let typical = middle(of: zip(starts, gains).map { start, gain in
            (start..<start + count).map { above.indices.contains($0) ? above[$0] / gain : 0 }
        })
        for (start, gain) in zip(starts, gains) {
            for index in 0..<count where rest.indices.contains(start + index) {
                rest[start + index] -= gain * typical[index] * min(Float(count - index) / 960, 1)
            }
        }
    }
    return Undrummed(rest: rest, taken: vDSP.subtract(samples, rest))
}

