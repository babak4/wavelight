import Foundation

/// Lightning for the bass drum that never flashes more than three times in any second: drums that follow
/// one another too fast for that are merged into one flash and a steady glow.
enum LightningLimiter {
    /// The fewest frames from one flash to the next, so that no second holds a fourth.
    private static let spacing = framesPerSecond / 3 + 1
    /// How fast the light dies away, per second.
    private static let decay = 5.5
    /// The brightness of the glow, as a share of its strongest drum's.
    private static let glowShare: Float = 0.45

    /// One rise and fall of light, for one drum or for a run of drums too close to flash separately.
    struct Flash: Sendable {
        /// The frames of the first and last drum in it.
        let start: Int
        fileprivate(set) var last: Int
        /// That of its strongest drum, 0...1.
        fileprivate(set) var strength: Float

        /// The first frame at which it is too faint to matter.
        var end: Int { last + 2 * framesPerSecond }

        /// How bright it is, 0...1, at a frame from `start` on: a quick rise and a flickering fall. A
        /// merged run does not fall below its glow until its last drum. The flicker is too slight to
        /// count as a flash.
        func brightness(at frame: Int) -> Float {
            let age = Double(frame - start) / Double(framesPerSecond)
            let flicker = 0.8 + 0.2 * cos(age * 42)
            let burst = strength * Float(exp(-age * decay) * flicker * min(1, age * 40 + 0.3))
            guard last > start else { return burst }
            let sinceLast = Double(max(frame - last, 0)) / Double(framesPerSecond)
            return max(burst, LightningLimiter.glowShare * strength * Float(exp(-sinceLast * decay)))
        }
    }

    /// The flashes for drums given in time order.
    static func flashes(for drums: [(frame: Int, strength: Float)]) -> [Flash] {
        var flashes: [Flash] = []
        for drum in drums {
            let strength = min(max(drum.strength, 0), 1)
            if let previous = flashes.indices.last, drum.frame - flashes[previous].last < spacing {
                flashes[previous].last = drum.frame
                flashes[previous].strength = max(flashes[previous].strength, strength)
            } else {
                flashes.append(Flash(start: drum.frame, last: drum.frame, strength: strength))
            }
        }
        return flashes
    }
}
