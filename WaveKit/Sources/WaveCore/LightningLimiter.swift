import Foundation

/// Lightning for the bass drum that never flashes more than three times in any second. Each drum flashes,
/// except that sustained fast drumming is one flash and a steady glow, and a drum whose flash would be a
/// fourth within a second only prolongs the one before.
enum LightningLimiter {
    private static let flashesPerSecond = 3
    /// Drums fewer frames apart than this are coming faster than that.
    private static let denseGap = framesPerSecond / flashesPerSecond
    /// This many drums in dense succession are sustained drumming.
    private static let sustainedRun = 4
    /// How fast the light dies away, per second.
    private static let decay = 5.5
    /// The brightness of the glow, as a share of its strongest drum's.
    private static let glowShare: Float = 0.45

    /// One rise and fall of light, for one drum or for several merged.
    struct Flash: Sendable {
        /// The frames of the first and last drum in it.
        let start: Int
        fileprivate(set) var last: Int
        /// That of its strongest drum, 0...1.
        fileprivate(set) var strength: Float

        /// The first frame at which it is too faint to matter.
        var end: Int { last + 2 * framesPerSecond }

        /// How bright it is, 0...1, at a frame from `start` on: a quick rise and a flickering fall. With
        /// more than one drum it does not fall below its glow until the last. The flicker is too slight
        /// to count as a flash.
        func brightness(at frame: Int) -> Float {
            let age = Double(frame - start) / Double(framesPerSecond)
            let flicker = 0.8 + 0.2 * cos(age * 42)
            let burst = strength * Float(exp(-age * decay) * flicker * min(1, age * 40 + 0.3))
            guard last > start else { return burst }
            let sinceLast = Double(max(frame - last, 0)) / Double(framesPerSecond)
            return max(burst, LightningLimiter.glowShare * strength * Float(exp(-sinceLast * decay)))
        }
    }

    /// A bass drum: its frame and strength.
    typealias Drum = (frame: Int, strength: Float)

    /// The flashes for drums given in time order.
    static func flashes(for drums: [Drum]) -> [Flash] {
        var flashes: [Flash] = []
        var first = 0
        while first < drums.count {
            // As far as the drums keep coming densely.
            var next = first + 1
            while next < drums.count, drums[next].frame - drums[next - 1].frame < denseGap { next += 1 }
            let run = drums[first..<next]
            if run.count >= sustainedRun {
                add(run, to: &flashes)
            } else {
                for index in run.indices { add(run[index...index], to: &flashes) }
            }
            first = next
        }
        return flashes
    }

    /// Adds one flash for some drums, or merges them into the latest flash if theirs would be a fourth
    /// within a second. Each flash peaks a frame after it starts, so no second then holds four peaks.
    private static func add(_ drums: ArraySlice<Drum>, to flashes: inout [Flash]) {
        guard let first = drums.first, let last = drums.last else { return }
        let strength = drums.reduce(0) { max($0, min($1.strength, 1)) }
        let thirdBefore = flashes.count - flashesPerSecond
        if thirdBefore >= 0, first.frame - flashes[thirdBefore].start < framesPerSecond {
            let latest = flashes.count - 1
            flashes[latest].last = last.frame
            flashes[latest].strength = max(flashes[latest].strength, strength)
        } else {
            flashes.append(Flash(start: first.frame, last: last.frame, strength: strength))
        }
    }
}
