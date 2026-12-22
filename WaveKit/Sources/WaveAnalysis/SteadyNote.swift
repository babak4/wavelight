import Accelerate
import Foundation

/// Whether a steady note explains what is new in a low sound. `before` is what sounded just before it
/// began, `start` its first 100 ms, and `later` some way in, when a kick has finished sweeping.
///
/// The note is found in `later` and then fitted to `start`, along with the tones already sounding in
/// `before`. A note that begins is explained by this. A kick is not, as its first cycles are higher than
/// where it ends up.
func steadyNoteExplains(_ start: [Float], before: [Float], later: [Float], using tones: ToneFit,
                        quietest: Float) -> Bool {
    let energy = vDSP.meanSquare(start)
    let energyBefore = vDSP.meanSquare(before)
    let old = energyBefore > 0.05 * energy
        ? tones.strongest(in: before, atMost: 6, worth: 0.01 * energyBefore) : []
    // What was there before may die away but not grow: the less there was of a tone, the dearer it is to
    // use it.
    let slight = 0.005 * (2 * energy).squareRoot()
    let cost = tones.fit(before, old).amplitudes.map { pow(slight / ($0 + 1e-6), 2) }
    let note = tones.note(in: later, beside: old, cost: cost, keeping: quietest * quietest / 400)

    let unexplained = vDSP.meanSquare(tones.fit(start, old, cost: cost).left)
    let left = vDSP.meanSquare(tones.fit(start, old + note, cost: cost).left)
    return left <= quietest * quietest / 2 || left <= 0.15 * unexplained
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

    /// What is left of `signal` after the best fit of a constant and these tones, and the amplitude of each
    /// tone at the end of it. `cost` holds back the first tones, one figure for each.
    func fit(_ signal: [Float], _ frequencies: [Double], cost: [Float] = []) -> (left: [Float], amplitudes: [Float]) {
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
            if row > 0, (row - 1) / 4 < cost.count {
                matrix[row * size + row] += Double(cost[(row - 1) / 4]) * Double(count)
            }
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

        var left = signal
        for (shape, weight) in zip(shapes, weights) {
            left = vDSP.subtract(left, vDSP.multiply(Float(weight), shape))
        }
        let amplitudes = frequencies.indices.map { tone -> Float in
            let w = weights[(1 + tone * 4)..<(5 + tone * 4)].map { $0 }
            return Float(hypot(w[0] + w[2], w[1] + w[3]))
        }
        return (left, amplitudes)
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
    /// besides the known tones. Harmonics of less than `floor` energy are left out.
    func note(in signal: [Float], beside known: [Double], cost: [Float], keeping floor: Float) -> [Double] {
        let left = fit(signal, known, cost: cost).left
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
            vDSP.sumOfSquares(left) - vDSP.sumOfSquares(fit(signal, known + harmonics(f)).left)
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
