import Accelerate

/// Samples from each entry of the `Score`'s curves to the next: 0.1 s.
let curveStep = Int(outputRate) / 10

/// The mean square of 48 kHz mono samples around every 0.1 s from the first, weighted as ears weigh sound
/// (the K-weighting of ITU-R BS.1770), over 0.4 s. That is short enough to follow a song and long enough not
/// to flicker with each beat.
func meanSquares(_ samples: [Float]) -> [Float] {
    // Two filters in a row: the lift that a head gives high sounds, and a cut of the very lowest. Each is
    // three numbers for the input and two for the output.
    let coefficients = [
        1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
        1, -2, 1, -1.99004745483398, 0.99007225036621,
    ]
    var filter = vDSP.Biquad(coefficients: coefficients, channelCount: 1, sectionCount: 2, ofType: Float.self)!
    let weighted = filter.apply(input: samples)

    let reach = 2 * curveStep
    return (0..<(samples.count + curveStep - 1) / curveStep).map { entry in
        let centre = entry * curveStep
        return vDSP.meanSquare(weighted[max(centre - reach, 0)..<min(centre + reach, weighted.count)])
    }
}

/// How loud the loud parts of a song are: all but the top twentieth of its mean squares are quieter. Never
/// less than -60 dB, so that next to nothing is not made much of.
func loudMeanSquare(_ meanSquares: [Float]) -> Float {
    guard !meanSquares.isEmpty else { return 1e-6 }
    return max(meanSquares.sorted()[(meanSquares.count - 1) * 19 / 20], 1e-6)
}

/// 0...1 for each mean square of a whole song: 1 for its loud parts, and 0 for what is 40 dB quieter.
func rateLoudness(_ meanSquares: [Float]) -> [Float] {
    let loud = loudMeanSquare(meanSquares)
    return meanSquares.map { min(max(1 + 10 * log10(max($0, 1e-12) / loud) / 40, 0), 1) }
}
