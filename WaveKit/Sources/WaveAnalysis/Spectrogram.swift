import Accelerate
import Foundation

/// Samples between the centres of neighbouring frames: 0.01 s.
let hopSamples = Int(outputRate) / 100
/// The same in seconds.
let frameTime = Double(hopSamples) / outputRate

/// How loud each frequency is, moment by moment.
struct Spectrogram {
    /// Seconds between frames. Frame i is centred on song time i * `hop`, counting from the first sample.
    let hop: Double
    /// Samples each frame looks at.
    let window: Int
    /// Magnitudes for each frame, from 0 Hz up to half the sample rate. A sine of amplitude a at the
    /// frequency of a bin has magnitude a there.
    var frames: [[Float]]

    func frequency(ofBin bin: Int) -> Double { Double(bin) * outputRate / Double(window) }
}

/// The magnitudes of real transforms of one size.
final class Transform: Sendable {
    let size: Int
    private let log2n: vDSP_Length
    // Only read once made, so every thread can share it.
    private nonisolated(unsafe) let setup: FFTSetup

    /// `size` must be a power of two.
    init(size: Int) {
        precondition(size >= 4 && size.nonzeroBitCount == 1, "the window must be a power of two")
        self.size = size
        log2n = vDSP_Length(size.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("no memory for an FFT of \(size) samples")
        }
        self.setup = setup
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Twice each sum of the transform of `piece`, from 0 Hz up to just below half the sample rate.
    /// `piece` holds `size` samples.
    func values(of piece: [Float]) -> (real: [Float], imaginary: [Float]) {
        let half = size / 2
        var real = [Float](repeating: 0, count: half), imaginary = real
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                piece.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            }
        }
        // The real value of the highest is packed here.
        imaginary[0] = 0
        return (real, imaginary)
    }

    /// Twice the magnitude of each sum of the transform of `piece`, from 0 Hz up to half the sample rate.
    /// `piece` holds `size` samples.
    func magnitudes(of piece: [Float]) -> [Float] {
        // vDSP's real transform takes even and odd samples apart, and packs the real value of the
        // highest bin where the imaginary part of the lowest would be.
        let half = size / 2
        var real = [Float](repeating: 0, count: half), imaginary = real
        var magnitudes = [Float](repeating: 0, count: half + 1)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                piece.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                let highest = imaginary[0]
                imaginary[0] = 0
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(half))
                magnitudes[half] = abs(highest)
            }
        }
        return magnitudes
    }
}

/// The Hann-windowed spectrum of 48 kHz mono samples. `window` must be a power of two.
/// There is a frame centred on every step of 0.01 s from the first sample to the last, and the song counts
/// as silent beyond its ends.
func spectrogram(_ samples: [Float], window: Int) -> Spectrogram {
    let transform = Transform(size: window)
    let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                           count: window, isHalfWindow: false)
    let half = window / 2
    let count = (samples.count + hopSamples - 1) / hopSamples

    let frames = concurrentMap(count) { frame -> [Float] in
        // The samples under the window, with silence for any that fall outside the song.
        let first = frame * hopSamples - half
        let inside = max(first, 0)..<min(first + window, samples.count)
        var piece = [Float](repeating: 0, count: window)
        piece.replaceSubrange(inside.lowerBound - first..<inside.upperBound - first, with: samples[inside])
        vDSP.multiply(piece, hann, result: &piece)

        var magnitudes = transform.magnitudes(of: piece)
        // The transform returns twice the sum, and the window adds up to half its length.
        vDSP.multiply(2 / Float(window), magnitudes, result: &magnitudes)
        return magnitudes
    }
    return Spectrogram(hop: frameTime, window: window, frames: frames)
}

/// Separates held sounds from hits. A held sound stays at one frequency as time passes, so it survives a
/// median across time; a hit covers many frequencies at once, so it survives a median across frequency.
/// Each value is then shared between the two parts in proportion to the squares of its two medians.
func split(_ s: Spectrogram) -> (sustained: Spectrogram, percussive: Spectrogram) {
    let count = s.frames.count
    let bins = s.frames.first?.count ?? 0
    // A hit is smeared over a window's length, and the median across time has to be twice as long as that
    // to pass over it. 17 is enough for the short windows.
    let timeLength = max(17, 2 * s.window / hopSamples | 1)
    let frequencyLength = 17

    // The medians across time, for all frames of a few bins at a time, held as one run of bins per frame.
    var across = [Float](repeating: 0, count: count * bins)
    across.withUnsafeMutableBufferPointer { across in
        nonisolated(unsafe) let across = across
        let group = 32
        DispatchQueue.concurrentPerform(iterations: (bins + group - 1) / group) { number in
            let these = number * group..<min((number + 1) * group, bins)
            var lines = [[Float]](repeating: [Float](repeating: 0, count: count), count: these.count)
            for (frame, values) in s.frames.enumerated() {
                for (line, bin) in these.enumerated() { lines[line][frame] = values[bin] }
            }
            for (line, bin) in these.enumerated() {
                for (frame, median) in runningMedians(lines[line], length: timeLength).enumerated() {
                    across[frame * bins + bin] = median
                }
            }
        }
    }

    let parts = across.withUnsafeBufferPointer { across in
        nonisolated(unsafe) let across = across
        return concurrentMap(count) { frame -> (sustained: [Float], percussive: [Float]) in
            let values = s.frames[frame]
            let upright = runningMedians(values, length: frequencyLength)
            var sustained = values, percussive = values
            for bin in 0..<bins {
                let held = across[frame * bins + bin], hit = upright[bin]
                let total = held * held + hit * hit
                let share = total > 0 ? held * held / total : 0.5
                sustained[bin] = values[bin] * share
                percussive[bin] = values[bin] - sustained[bin]
            }
            return (sustained, percussive)
        }
    }

    var sustained = s, percussive = s
    sustained.frames = parts.map(\.sustained)
    percussive.frames = parts.map(\.percussive)
    return (sustained, percussive)
}

/// The median of the `length` values around each one, the line being mirrored beyond its ends.
/// `length` must be odd.
private func runningMedians(_ line: [Float], length: Int) -> [Float] {
    let count = line.count, radius = length / 2
    guard count > 0 else { return [] }
    let padded = (-radius..<count + radius).map { index -> Float in
        let turn = (index % (2 * count) + 2 * count) % (2 * count)
        return line[turn < count ? turn : 2 * count - 1 - turn]
    }

    // The window's values are kept in order. Moving on a step swaps one value for another, which only
    // moves those that lie between the two.
    var sorted = padded[..<length].sorted()
    var medians = line
    sorted.withUnsafeMutableBufferPointer { sorted in
        medians[0] = sorted[radius]
        for step in 1..<count {
            let old = padded[step - 1], new = padded[step + length - 1]
            var low = 0, high = length - 1
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < old { low = middle + 1 } else { high = middle }
            }
            while low + 1 < length && sorted[low + 1] < new {
                sorted[low] = sorted[low + 1]
                low += 1
            }
            while low > 0 && sorted[low - 1] > new {
                sorted[low] = sorted[low - 1]
                low -= 1
            }
            sorted[low] = new
            medians[step] = sorted[radius]
        }
    }
    return medians
}

/// `(0..<count).map(make)`, spread over the processor's cores.
func concurrentMap<Element>(_ count: Int, _ make: @Sendable (Int) -> Element) -> [Element] {
    [Element](unsafeUninitializedCapacity: count) { buffer, initialised in
        nonisolated(unsafe) let buffer = buffer
        DispatchQueue.concurrentPerform(iterations: count) { buffer.initializeElement(at: $0, to: make($0)) }
        initialised = count
    }
}
