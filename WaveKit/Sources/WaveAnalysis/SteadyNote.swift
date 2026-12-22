import Accelerate
import Foundation

/// A tone that was already sounding, and the amplitude it cannot go beyond.
struct SoundingTone {
    let frequency: Double
    let level: Float
}

/// Whether a steady note explains what is new in a low sound. `before` is what sounded just before it
/// began, `start` its first 100 ms, and `later` some way in, when a kick has finished sweeping.
///
/// The note is found in `later` and then fitted to `start`: first on its own, and failing that along with
/// the tones that were still sounding at the end of `before`. A note that begins is explained by this. A
/// kick is not, as its first cycles are higher than where it ends up.
func steadyNoteExplains(_ start: [Float], before: [Float], later: [Float], using tones: ToneFit,
                        quietest: Float) -> Bool {
    func explains(beside old: [SoundingTone]) -> Bool {
        let note = tones.note(in: later, beside: old, keeping: quietest * quietest / 400)
        let unexplained = vDSP.meanSquare(tones.left(of: start, fitting: [], beside: old))
        let left = vDSP.meanSquare(tones.left(of: start, fitting: note, beside: old))
        return left <= quietest * quietest / 2 || left <= 0.16 * unexplained
    }

    // On its own the note explains one that comes out of silence, and the same note struck again.
    if explains(beside: []) { return true }

    let energyBefore = vDSP.meanSquare(before)
    guard energyBefore > 0.05 * vDSP.meanSquare(start) else { return false }
    // A tone is no louder than it was over all of `before`, nor than over its last 20 ms. One that had
    // stopped by then must not be there to take up the sweep of a kick.
    let found = tones.strongest(in: before, atMost: 6, worth: 0.01 * energyBefore)
    let over = tones.fit(before, found).amplitudes
    let lately = tones.fit(Array(before.suffix(40)), found).amplitudes
    let old = found.indices
        .map { SoundingTone(frequency: found[$0], level: min(over[$0], lately[$0])) }
        .filter { $0.level > 0.003 }
    return !old.isEmpty && explains(beside: old)
}

/// Least-squares fitting of tones to a short stretch of sound. Each tone may swell or fade along it.
/// It keeps the waves it has made, as the same pitches are tried at every onset.
final class ToneFit {
    private struct Wave: Hashable { let frequency: Double, count: Int }
    private let rate: Double
    private var waves: [Wave: (cosine: [Float], sine: [Float])] = [:]

    init(rate: Double) { self.rate = rate }

    private func wave(_ frequency: Double, count: Int) -> (cosine: [Float], sine: [Float]) {
        let wanted = Wave(frequency: frequency, count: count)
        if let made = waves[wanted] { return made }
        let angles = (0..<count).map { Float(2 * .pi * frequency * Double($0) / rate) }
        let made = (vForce.cos(angles), vForce.sin(angles))
        waves[wanted] = made
        return made
    }

    /// The energy, per sample, of the one tone at `frequency` in `signal`.
    private func power(of frequency: Double, in signal: [Float]) -> Float {
        let (cosine, sine) = wave(frequency, count: signal.count)
        let c = vDSP.dot(cosine, signal), s = vDSP.dot(sine, signal)
        return (c * c + s * s) * 2 / Float(signal.count) / Float(signal.count)
    }

    /// A constant and four shapes for each tone, and the weights of them that fit `signal` best.
    private func solve(_ signal: [Float], _ frequencies: [Double]) -> (shapes: [[Float]], weights: [Double]) {
        let count = signal.count
        let ramp = (0..<count).map { Float($0) / Float(count - 1) * 2 - 1 }
        var shapes = [[Float](repeating: 1, count: count)]
        for frequency in frequencies {
            let (cosine, sine) = wave(frequency, count: count)
            shapes += [cosine, sine, vDSP.multiply(cosine, ramp), vDSP.multiply(sine, ramp)]
        }

        // The normal equations, solved by Cholesky's method.
        let size = shapes.count
        var matrix = [Double](repeating: 0, count: size * size)
        var weights = shapes.map { Double(vDSP.dot($0, signal)) }
        for row in 0..<size {
            for column in 0...row { matrix[row * size + column] = Double(vDSP.dot(shapes[row], shapes[column])) }
            // A slight ridge, so that tones very close together cannot cancel each other out.
            matrix[row * size + row] += 0.001 * Double(count)
        }
        for row in 0..<size {
            for column in 0...row {
                var value = matrix[row * size + column]
                for k in 0..<column { value -= matrix[row * size + k] * matrix[column * size + k] }
                matrix[row * size + column] = row == column ? value.squareRoot() : value / matrix[column * size + column]
            }
        }
        for row in 0..<size {
            for k in 0..<row { weights[row] -= matrix[row * size + k] * weights[k] }
            weights[row] /= matrix[row * size + row]
        }
        for row in stride(from: size - 1, through: 0, by: -1) {
            for k in row + 1..<size { weights[row] -= matrix[k * size + row] * weights[k] }
            weights[row] /= matrix[row * size + row]
        }

        return (shapes, weights)
    }

    private func subtract(_ shapes: [[Float]], _ weights: [Double], from signal: [Float]) -> [Float] {
        zip(shapes, weights).reduce(signal) { vDSP.subtract($0, vDSP.multiply(Float($1.1), $1.0)) }
    }

    /// The amplitude of the tone numbered `tone` at the start of the signal (`end` -1) or at its end (1).
    private func amplitude(_ weights: [Double], tone: Int, end: Double) -> Float {
        let first = 1 + tone * 4
        return Float(hypot(weights[first] + end * weights[first + 2], weights[first + 1] + end * weights[first + 3]))
    }

    /// What is left of `signal` after the best fit of a constant and these tones, and the amplitude of each
    /// tone at the end of it.
    func fit(_ signal: [Float], _ frequencies: [Double]) -> (left: [Float], amplitudes: [Float]) {
        let (shapes, weights) = solve(signal, frequencies)
        return (subtract(shapes, weights, from: signal),
                frequencies.indices.map { amplitude(weights, tone: $0, end: 1) })
    }

    /// What is left of `signal` after the best fit of a constant, tones at `frequencies`, and the tones
    /// already sounding, none of which may be louder than its level.
    func left(of signal: [Float], fitting frequencies: [Double], beside old: [SoundingTone]) -> [Float] {
        var signal = signal
        var old = old
        while true {
            let (shapes, weights) = solve(signal, old.map(\.frequency) + frequencies)
            // A tone that would have to be louder than it can be is held at its level, and the rest
            // fitted again.
            var held: [Int] = []
            for (tone, sounding) in old.enumerated() {
                let loudest = max(amplitude(weights, tone: tone, end: -1), amplitude(weights, tone: tone, end: 1))
                if loudest > sounding.level * 1.05 {
                    let its = (1 + tone * 4)..<(5 + tone * 4)
                    let scale = Double(sounding.level / loudest)
                    signal = subtract(Array(shapes[its]), weights[its].map { $0 * scale }, from: signal)
                    held.append(tone)
                }
            }
            if held.isEmpty { return subtract(shapes, weights, from: signal) }
            for tone in held.reversed() { old.remove(at: tone) }
        }
    }

    /// The frequencies of up to `atMost` steady tones in `signal`, each taking at least `worth` of energy,
    /// per sample, from what the others leave.
    func strongest(in signal: [Float], atMost: Int, worth: Float) -> [Double] {
        // 25-400 Hz in eighths of a semitone.
        let grid = (0..<384).map { 25 * pow(2, Double($0) / 96) }
        var found: [Double] = []
        var left = fit(signal, []).left
        while found.count < atMost {
            let apart = grid.filter { frequency in found.allSatisfy { abs($0 - frequency) >= 8 } }
            let powers = apart.map { power(of: $0, in: left) }
            guard let best = powers.indices.max(by: { powers[$0] < powers[$1] }), powers[best] > 0 else { break }
            let next = fit(signal, found + [apart[best]]).left
            if vDSP.meanSquare(left) - vDSP.meanSquare(next) < worth { break }
            found.append(apart[best])
            left = next
        }
        return found
    }

    /// The harmonics, up to 260 Hz, of the steady note at 28-150 Hz that best explains what `signal` holds
    /// besides the tones already sounding. Harmonics of less than `floor` energy are left out.
    func note(in signal: [Float], beside old: [SoundingTone], keeping floor: Float) -> [Double] {
        let left = self.left(of: signal, fitting: [], beside: old)
        func harmonics(_ f: Double) -> [Double] { (1...8).map { Double($0) * f }.filter { $0 <= 260 } }

        // First a quick look at what there is at each note's harmonics. 28-150 Hz in eighths of a semitone.
        let grid = (0..<232).map { 28 * pow(2, Double($0) / 96) }
        let sums = grid.map { f in harmonics(f).reduce(0) { $0 + power(of: $1, in: left) } }
        var picks: [Double] = []
        for i in sums.indices.sorted(by: { sums[$0] > sums[$1] }) where picks.count < 3 {
            if picks.allSatisfy({ abs(12 * log2(grid[i] / $0)) > 1 }) { picks.append(grid[i]) }
        }
        // Then a fit of each of the best few, and of its multiples and half.
        picks += picks.flatMap { [$0 * 2, $0 * 3, $0 / 2] }.filter { (28...150).contains($0) }
        func got(_ f: Double) -> Float {
            vDSP.sumOfSquares(left) - vDSP.sumOfSquares(self.left(of: signal, fitting: harmonics(f), beside: old))
        }
        let fits = picks.map { (f: $0, got: got($0)) }
        guard let most = fits.map(\.got).max(), most > 0 else { return [] }
        // The highest that does nearly as well as any, so that the note is not taken for one an octave down.
        let rough = fits.filter { $0.got >= 0.95 * most }.map(\.f).max()!
        // The window is too short to have told pitches a little apart, so try those around it too.
        let fine = (-6...6).map { rough * pow(2, Double($0) / 96) }.map { (f: $0, got: got($0)) }
        let note = harmonics(fine.max { $0.got < $1.got }!.f)
        let strengths = note.map { power(of: $0, in: left) }
        let strongest = strengths.max()!
        return zip(note, strengths).filter { $0.1 >= max(0.02 * strongest, floor) }.map(\.0)
    }
}
