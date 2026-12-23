import Metal
import WaveCore
import simd

/// Ink spreading, swirling and fading in water. It advances in steps of one frame of song time, on grids whose
/// sizes never change, so the same drops always give the same ink.
///
/// Places on the water are 0...1 from left to right, and 0 at the water nearest the viewer to 1 at the horizon.
/// The nearest water is in the first row of the textures, so a place is also a texture coordinate.
final class FluidSimulation {
    /// A drop that landed a short while ago.
    struct RecentDrop {
        /// Where it landed on the water.
        let place: SIMD2<Float>
        let colour: SIMD3<Float>
        /// How much ink it carried, or for one without ink, how strong it was.
        let amount: Float
        /// Whether it left ink, or only a ripple.
        let isInk: Bool
        /// Seconds of song time since it landed. A new drop is one step old after the step it lands on.
        fileprivate(set) var age: Float = 0
    }

    private static let flowSize = (width: 256, height: 144)
    /// The scene's shader has these numbers too, in `inkLight`.
    private static let inkSize = (width: 1536, height: 864)
    private static let pressurePasses = 22
    private static let rememberedDrops = 32
    private static let interval = 1 / Float(framesPerSecond)

    /// The latest drops, oldest first, for drawing their ripples.
    private(set) var recentDrops: [RecentDrop] = []
    /// Colour, multiplied by the amount of ink, and the amount in alpha, as the latest step's command buffer
    /// leaves it. Before the first step after `init` or `reset` it is a single empty texel. The texture changes
    /// from step to step, so ask again after each one.
    var ink: MTLTexture { needsClearing ? noInk : inkField.current }

    private var inkField, velocity, pressure: Field
    private let divergence, noInk: MTLTexture
    private let clear, addDrop, stir, findDivergence, relaxPressure, applyPressure, carry: MTLComputePipelineState
    /// Whether the textures still hold what was there before `init` or `reset`. The next step empties them, as
    /// only then is there a command buffer that runs after those already using them.
    private var needsClearing = true

    init(device: MTLDevice) throws {
        let library = try makeShaderLibrary(["Noise", "Fluid"], device: device)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw SceneError.missingShader(name) }
            return try device.makeComputePipelineState(function: function)
        }
        clear = try pipeline("clear")
        addDrop = try pipeline("addDrop")
        stir = try pipeline("stir")
        findDivergence = try pipeline("findDivergence")
        relaxPressure = try pipeline("relaxPressure")
        applyPressure = try pipeline("applyPressure")
        carry = try pipeline("carry")

        func texture(_ format: MTLPixelFormat, _ size: (width: Int, height: Int)) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: size.width, height: size.height, mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw SceneError.noTexture }
            return texture
        }
        inkField = Field(current: try texture(.rgba16Float, Self.inkSize), next: try texture(.rgba16Float, Self.inkSize))
        velocity = Field(current: try texture(.rg16Float, Self.flowSize), next: try texture(.rg16Float, Self.flowSize))
        pressure = Field(current: try texture(.r16Float, Self.flowSize), next: try texture(.r16Float, Self.flowSize))
        divergence = try texture(.r16Float, Self.flowSize)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false
        )
        descriptor.storageMode = .shared
        guard let noInk = device.makeTexture(descriptor: descriptor) else { throw SceneError.noTexture }
        noInk.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [Float16](repeating: 0, count: 4),
                      bytesPerRow: 8)
        self.noInk = noInk
    }

    /// Forgets every drop, leaving clear, still water.
    func reset() {
        recentDrops = []
        needsClearing = true
    }

    /// Advances by one frame. Call it for each frame in turn, and commit the command buffers in that order.
    /// - Parameter linger: Seconds for ink to fade to a tenth.
    /// - Returns: False if Metal would not take the work, in which case nothing has moved.
    @discardableResult
    func step(_ state: FrameState, frame: Int, linger: Double, into commandBuffer: MTLCommandBuffer) -> Bool {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        defer { encoder.endEncoding() }

        if needsClearing {
            for texture in [inkField.current, velocity.current, pressure.current] {
                encoder.run(clear, textures: [texture], over: texture)
            }
            needsClearing = false
        }
        land(state.drops, frame: frame, encoder: encoder)
        moveWater(time: Float(Double(frame) / Double(framesPerSecond)), encoder: encoder)

        // Ink fades to a tenth, exp(-2.3), in the time it lingers.
        carry(inkField, decay: 2.3 / Float(linger), encoder: encoder)
        inkField.swap()
        return true
    }

    private func land(_ drops: [Drop], frame: Int, encoder: MTLComputeCommandEncoder) {
        for (index, drop) in drops.enumerated() {
            let place = Self.place(of: drop)
            if drop.isInk {
                // Drawn from the frame, not from the drops so far, so that scrubbing gives the same shapes.
                var random = SeededRandom(seed: UInt64(bitPattern: Int64(frame)) &* 64 &+ UInt64(index))
                add(drop, at: place, seed: Float((random.next() * 97).rounded(.down)), encoder: encoder)
            }
            recentDrops.append(RecentDrop(place: place, colour: drop.colour, amount: drop.amount, isInk: drop.isInk))
        }
        recentDrops.removeFirst(max(recentDrops.count - Self.rememberedDrops, 0))
        for index in recentDrops.indices { recentDrops[index].age += Self.interval }
    }

    /// Where on the water a drop lands: the mockup's `plane`, which undoes the picture's perspective.
    /// The scene's shader has the same numbers, in `waterPicture`.
    private static func place(of drop: Drop) -> SIMD2<Float> {
        let z = 1 / ((1 - drop.distance) + 0.45)
        return SIMD2(Float(0.5 + (drop.x - 0.5) * z / 2.222), Float((z - 0.6897) / 1.5326))
    }

    private func add(_ drop: Drop, at place: SIMD2<Float>, seed: Float, encoder: MTLComputeCommandEncoder) {
        let size = SIMD2(Float(Self.inkSize.width), Float(Self.inkSize.height))
        // Beyond three radii there is less than a thousandth of a percent of the ink.
        let reach = 3 * drop.radius * size.y
        let first = simd_clamp((place * size - reach).rounded(.down), SIMD2(), size)
        let last = simd_clamp((place * size + reach).rounded(.up), SIMD2(), size)
        guard first.x < last.x, first.y < last.y else { return }

        encoder.setValue(
            InkDrop(place: place, radius: drop.radius, amount: drop.amount, colour: drop.colour, seed: seed,
                    origin: SIMD2(UInt32(first.x), UInt32(first.y))),
            at: 0
        )
        encoder.run(addDrop, textures: [inkField.current], width: Int(last.x - first.x), height: Int(last.y - first.y))
    }

    private func moveWater(time: Float, encoder: MTLComputeCommandEncoder) {
        encoder.setValue(time, at: 0)
        encoder.setValue(Self.interval, at: 1)
        encoder.run(stir, textures: [velocity.current, inkField.current, velocity.next], over: velocity.next)
        velocity.swap()

        // New drops push the water outwards, less and less as they age.
        var spreads = recentDrops.filter(\.isInk).map { Spread(place: $0.place, strength: 10 * exp(-7 * $0.age)) }
        encoder.setValue(UInt32(spreads.count), at: 1)
        // Metal does not accept an empty list.
        if spreads.isEmpty { spreads.append(Spread(place: SIMD2(), strength: 0)) }
        encoder.setBytes(spreads, length: spreads.count * MemoryLayout<Spread>.stride, index: 0)
        encoder.run(findDivergence, textures: [velocity.current, divergence], over: divergence)

        for _ in 0..<Self.pressurePasses {
            encoder.run(relaxPressure, textures: [pressure.current, divergence, pressure.next], over: pressure.next)
            pressure.swap()
        }
        encoder.run(applyPressure, textures: [velocity.current, pressure.current, velocity.next], over: velocity.next)
        velocity.swap()

        carry(velocity, decay: 1.6, encoder: encoder)
        velocity.swap()
    }

    private func carry(_ field: Field, decay: Float, encoder: MTLComputeCommandEncoder) {
        encoder.setValue(Self.interval, at: 0)
        encoder.setValue(decay, at: 1)
        encoder.run(carry, textures: [field.current, velocity.current, field.next], over: field.next)
    }
}

/// Two textures that take turns, as a pass cannot read the texture it is writing.
private struct Field {
    var current, next: MTLTexture

    mutating func swap() {
        (current, next) = (next, current)
    }
}

// These match the structures of the same names in Fluid.metal.

private struct InkDrop {
    var place: SIMD2<Float>
    var radius, amount: Float
    var colour: SIMD3<Float>
    var seed: Float
    var origin: SIMD2<UInt32>
}

private struct Spread {
    var place: SIMD2<Float>
    var strength: Float
}

private extension MTLComputeCommandEncoder {
    func setValue<Value>(_ value: Value, at index: Int) {
        // In an array the value takes up its whole stride, padding and all, which is what Metal expects to read.
        [value].withUnsafeBytes { setBytes($0.baseAddress!, length: $0.count, index: index) }
    }

    func run(_ pipeline: MTLComputePipelineState, textures: [MTLTexture], over target: MTLTexture) {
        run(pipeline, textures: textures, width: target.width, height: target.height)
    }

    func run(_ pipeline: MTLComputePipelineState, textures: [MTLTexture], width: Int, height: Int) {
        setComputePipelineState(pipeline)
        setTextures(textures, range: 0..<textures.count)
        let groupWidth = pipeline.threadExecutionWidth
        dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(
                width: groupWidth, height: pipeline.maxTotalThreadsPerThreadgroup / groupWidth, depth: 1
            )
        )
    }
}
