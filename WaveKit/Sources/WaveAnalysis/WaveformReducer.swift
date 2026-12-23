import Accelerate
import WaveCore

/// Samples of the song to each one kept in its `Waveform`.
let waveformStep = Int(outputRate) / Waveform.rate

/// Cuts what is above 2.4 kHz, which would otherwise fold down into what is kept: a sinc under a Hamming window,
/// symmetrical, so that nothing is moved in time. Its length lets 1 kHz through whole and leaves next to nothing
/// from 3 kHz up.
private let lowPass: [Float] = {
    let half = 80
    let cut = 2400 / outputRate
    let taps = (-half...half).map { place in
        let sinc = place == 0 ? 2 * cut : sin(2 * .pi * cut * Double(place)) / (.pi * Double(place))
        return Float(sinc * (0.54 + 0.46 * cos(.pi * Double(place) / Double(half))))
    }
    // A steady level comes through as it was.
    return vDSP.divide(taps, vDSP.sum(taps))
}()

/// 48 kHz mono samples reduced to those of a `Waveform`: every 8th from the first, filtered about where it is.
/// There is silence beyond the ends.
func reducedWaveform(_ samples: [Float]) -> [Int16] {
    guard !samples.isEmpty else { return [] }
    let silence = [Float](repeating: 0, count: lowPass.count / 2)
    let reduced = vDSP.downsample(silence + samples + silence, decimationFactor: waveformStep, filter: lowPass)
    let scaled = vDSP.clip(vDSP.multiply(Float(Int16.max), reduced), to: Float(Int16.min)...Float(Int16.max))
    return vDSP.floatingPointToInteger(scaled, integerType: Int16.self, rounding: .towardNearestInteger)
}
