import Foundation
import Metal
import Testing
import WaveCore
@testable import WaveScene

@Suite struct FluidSimulationTests {
    @Test(arguments: [(linger: 1.0, steps: 60), (linger: 4.0, steps: 240)])
    func inkFadesOnTime(linger: Double, steps: Int) throws {
        let fading = try Water(linger: linger), lasting = try Water(linger: 1e9)
        for water in [fading, lasting] { water.run(steps + 1, drops: [0: [drop()]]) }

        // Compared with the same drop left unfaded, because spreading and swirling thin the ink as well: over
        // 240 steps they take the average thickness to 0.067 of its start, where fading alone leaves 0.086.
        let share = fading.picture().averageThickness / lasting.picture().averageThickness
        #expect((0.07...0.13).contains(share), "Fading leaves the ink \(share) as thick")
    }

    @Test func inkSpreads() throws {
        let water = try Water()
        water.run(1, drops: [0: [drop()]])
        let first = water.picture().area

        water.run(20)
        let later = water.picture().area

        #expect(first > 0)
        #expect(Double(later) >= 1.5 * Double(first), "\(first) texels grew to \(later)")
    }

    @Test func repeatable() throws {
        let drops = Dictionary(uniqueKeysWithValues: stride(from: 0, to: 300, by: 7).map { ($0, [scattered($0)]) })
        let first = try Water(), second = try Water()

        first.run(300, drops: drops)
        // However the steps are divided among command buffers.
        for _ in 0..<30 { second.run(10, drops: drops) }

        #expect(first.picture().total > 0)
        #expect(first.picture() == second.picture())
    }

    @Test func resetStartsAgain() throws {
        let water = try Water()
        water.run(20, drops: [0: [drop(x: 0.3)], 5: [drop(x: 0.7)]])
        let before = water.picture()

        water.run(35, drops: [22: [drop(x: 0.5)]])
        water.reset()
        #expect(water.simulation.recentDrops.isEmpty)
        water.run(20, drops: [0: [drop(x: 0.3)], 5: [drop(x: 0.7)]])

        #expect(water.picture() == before)
    }

    @Test func isClearBeforeTheFirstStep() throws {
        let water = try Water()
        #expect(water.picture().texels.allSatisfy { $0 == 0 })

        water.run(5, drops: [0: [drop()]])
        #expect(water.picture().total > 0)
        water.reset()
        #expect(water.picture().texels.allSatisfy { $0 == 0 })
    }

    @Test func staysFinite() throws {
        let water = try Water()
        water.run(3600, drops: Dictionary(uniqueKeysWithValues: stride(from: 0, to: 3600, by: 5).map {
            ($0, [scattered($0)])
        }))
        let picture = water.picture()

        #expect(picture.texels.allSatisfy { $0.isFinite })
        #expect(picture.total > 0)
        #expect(picture.texels.max()! < 100)
    }

    /// The first row is the water nearest the viewer, and the first column is the left.
    @Test func dropsLandWhereAsked() throws {
        for (x, distance) in [(0.2, 0.2), (0.8, 0.2), (0.3, 0.8), (0.5, 0.5)] {
            let water = try Water()
            water.run(1, drops: [0: [drop(x: x, distance: distance)]])
            let centre = water.picture().centre

            // Back from the ink to the picture, as the mockup's scene shader does.
            let z = centre.y * 1.5326 + 0.6897
            #expect(abs(0.5 + (centre.x - 0.5) * 2.222 / z - x) < 0.01)
            #expect(abs(1 - (1 / z - 0.45) - distance) < 0.02)
        }
    }

    @Test func inkKeepsItsColour() throws {
        let water = try Water()
        water.run(10, drops: [0: [drop(colour: SIMD3(1, 0.36, 0.04))]])
        let sums = water.picture().sums

        #expect(abs(sums.x / sums.w - 1) < 0.01)
        #expect(abs(sums.y / sums.w - 0.36) < 0.01)
        #expect(abs(sums.z / sums.w - 0.04) < 0.01)
    }

    @Test func otherHitsOnlyRipple() throws {
        let hit = drop(x: 0.4, isInk: false)
        let water = try Water()
        water.run(5, drops: [2: [hit]])

        #expect(water.picture().total == 0)
        #expect(water.simulation.recentDrops.map(\.isInk) == [false])

        // Nor do they stir ink that is already there.
        let still = try Water(), rippled = try Water()
        still.run(20, drops: [0: [drop(x: 0.4)]])
        rippled.run(20, drops: [0: [drop(x: 0.4)], 5: [hit]])
        #expect(still.picture() == rippled.picture())
    }

    @Test func remembersRecentDrops() throws {
        let water = try Water()
        water.run(40, drops: Dictionary(uniqueKeysWithValues: (0..<40).map { ($0, [scattered($0)]) }))
        let recent = water.simulation.recentDrops

        #expect(recent.count == 32)
        // Oldest first. A drop is one step old at the end of the step it lands on.
        #expect(abs(recent.first!.age - 32.0 / 60) < 1e-4)
        #expect(abs(recent.last!.age - 1.0 / 60) < 1e-4)
        #expect(recent.last!.colour == scattered(39).colour)
    }

    /// WAVELIGHT_SPEED_TESTS=1 swift test -c release -Xswiftc -enable-testing --filter stepIsFastEnough
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WAVELIGHT_SPEED_TESTS"] == "1"))
    func stepIsFastEnough() throws {
        let water = try Water()
        let drops = Dictionary(uniqueKeysWithValues: stride(from: 0, to: 1200, by: 5).map { ($0, [scattered($0)]) })
        water.run(600, drops: drops)
        let time = water.run(600, drops: drops)
        print("One step takes \(time / 600 * 1000) ms of GPU time")
        #expect(time / 600 < 0.002)
    }
}

// MARK: - Helpers

private func drop(
    x: Double = 0.5, distance: Double = 0.5, colour: SIMD3<Float> = SIMD3(1, 0.36, 0.04), isInk: Bool = true
) -> Drop {
    Drop(x: x, distance: distance, radius: 0.03, amount: 3, colour: colour, isInk: isInk)
}

/// A drop that depends only on its number.
private func scattered(_ number: Int) -> Drop {
    var random = SeededRandom(seed: UInt64(number))
    return Drop(
        x: random.next(), distance: random.next(), radius: 0.02 + 0.035 * Float(random.next()),
        amount: 1 + 2 * Float(random.next()),
        colour: SIMD3(Float(random.next()), Float(random.next()), Float(random.next())), isInk: true
    )
}

/// A simulation, and what is needed to run it and look at its ink.
private final class Water {
    let simulation: FluidSimulation
    private let queue: MTLCommandQueue
    private let linger: Double
    private var frame = 0

    init(linger: Double = 1) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        simulation = try FluidSimulation(device: device)
        queue = try #require(device.makeCommandQueue())
        self.linger = linger
    }

    func reset() {
        simulation.reset()
        frame = 0
    }

    /// Runs some steps, with drops on the frames given, and returns the seconds the GPU spent on them.
    @discardableResult
    func run(_ steps: Int, drops: [Int: [Drop]] = [:]) -> Double {
        var time = 0.0
        for start in stride(from: 0, to: steps, by: 60) {
            let buffer = queue.makeCommandBuffer()!
            for _ in start..<min(start + 60, steps) {
                simulation.step(FrameState(drops: drops[frame] ?? []), frame: frame, linger: linger, into: buffer)
                frame += 1
            }
            buffer.commit()
            buffer.waitUntilCompleted()
            #expect(buffer.error == nil)
            time += buffer.gpuEndTime - buffer.gpuStartTime
        }
        return time
    }

    func picture() -> InkPicture {
        let ink = simulation.ink
        let rowBytes = ink.width * 8, size = rowBytes * ink.height
        let copy = queue.device.makeBuffer(length: size, options: .storageModeShared)!
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeBlitCommandEncoder()!
        encoder.copy(
            from: ink, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: ink.width, height: ink.height, depth: 1),
            to: copy, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: size
        )
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        let texels = copy.contents().bindMemory(to: Float16.self, capacity: size / 2)
        return InkPicture(width: ink.width, texels: Array(UnsafeBufferPointer(start: texels, count: size / 2)))
    }
}

/// The ink's texels: red, green, blue and the amount of ink, row by row.
private struct InkPicture: Equatable {
    let width: Int
    let texels: [Float16]

    /// How much ink there is.
    var total: Double { sums.w }

    /// Each channel added up.
    var sums: SIMD4<Double> {
        var sums = SIMD4<Double>()
        for index in stride(from: 0, to: texels.count, by: 4) {
            for channel in 0..<4 { sums[channel] += Double(texels[index + channel]) }
        }
        return sums
    }

    /// How much ink there is where it is thickest.
    var thickest: Double {
        stride(from: 3, to: texels.count, by: 4).reduce(0) { max($0, Double(texels[$1])) }
    }

    /// How thick the ink is, on average, where it covers the water.
    var averageThickness: Double { total / Double(area) }

    /// How many texels the ink covers. The outline is at a tenth of the thickest ink, so that it does not
    /// shrink merely because the ink is fading.
    var area: Int {
        let outline = Float16(thickest / 10)
        return stride(from: 3, to: texels.count, by: 4).count { texels[$0] > outline }
    }

    /// The middle of the ink, from 0 to 1 along the rows and down the columns.
    var centre: SIMD2<Double> {
        var sum = SIMD2<Double>()
        for index in stride(from: 3, to: texels.count, by: 4) {
            let (row, column) = (index / 4).quotientAndRemainder(dividingBy: width)
            sum += Double(texels[index]) * SIMD2(Double(column) + 0.5, Double(row) + 0.5)
        }
        return sum / total / SIMD2(Double(width), Double(texels.count / 4 / width))
    }
}
