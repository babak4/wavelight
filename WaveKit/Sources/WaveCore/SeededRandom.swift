import Foundation

/// Repeatable random numbers (SplitMix64), so a song draws the same picture every time.
public struct SeededRandom: Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    /// The next number, 0..<1.
    public mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        // The top 53 bits fill a Double's mantissa exactly, so the result never rounds up to 1.
        return Double(z >> 11) * 0x1p-53
    }
}
