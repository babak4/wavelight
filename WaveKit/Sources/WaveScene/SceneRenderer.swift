import Foundation
import Metal
import WaveCore
import simd

/// Draws the "Night sea" picture for a song. The same song, settings and frame always give the same picture,
/// apart from slight differences in the ink after starting part of the way through.
///
/// Its ink depends on every frame before, so `advance(to:)` runs a simulation step for each one, drawn or not.
/// Use it from one thread at a time.
public final class SceneRenderer {
    /// The format of the textures that `draw` writes to, for the screen and for video.
    ///
    /// What it writes are finished sRGB values: Rec. 709 primaries, the sRGB curve already applied, full range
    /// and opaque. Label the texture, layer or pixel buffer as sRGB, so that the system converts it for the
    /// screen or video. An `_srgb` format would apply the curve a second time.
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm

    /// Where the command buffers given to `draw` must come from, so that the GPU draws the ink only once the
    /// steps before are done.
    public let commandQueue: MTLCommandQueue

    /// About 5 ms of work on an M3.
    private static let stepsPerBuffer = 12
    private static let mostBuffersInFlight = 3

    private let simulation: FluidSimulation
    private let pipeline: MTLRenderPipelineState
    private var states: (Int) -> FrameState = { _ in FrameState() }
    private var linger = 1.0
    /// The frame that the ink has reached.
    private var frame = 0
    /// Those that hold simulation steps, oldest first.
    private var buffersInFlight: [MTLCommandBuffer] = []

    public init(device: MTLDevice) throws {
        guard let commandQueue = device.makeCommandQueue() else { throw SceneError.noCommandQueue }
        self.commandQueue = commandQueue
        simulation = try FluidSimulation(device: device)

        let library = try makeShaderLibrary(["Noise", "Scene"], device: device)
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw SceneError.missingShader(name) }
            return function
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function("coverPicture")
        descriptor.fragmentFunction = try function("drawPicture")
        descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Gets ready to draw a frame of a song, whatever came before. The ink starts from clear water a little
    /// earlier in the song, long enough ago for any older ink to have faded.
    public func prepare(_ director: SceneDirector, settings: SceneSettings, at frame: Int) {
        prepare(linger: settings.linger, at: frame, states: director.state)
    }

    func prepare(linger: Double, at frame: Int, states: @escaping (Int) -> FrameState) {
        self.states = states
        self.linger = linger
        simulation.reset()

        let frame = max(frame, 0)
        let lead = Int((max(2 * linger, 2) * Double(framesPerSecond)).rounded(.up))
        // The frame before the first to be run.
        self.frame = max(frame - lead, 0) - 1
        advance(to: frame)
    }

    /// Moves on to a later frame, running every simulation step in between. It returns before the GPU has
    /// finished, but waits when there is a lot still to do. Frames already passed are ignored: use `prepare`
    /// to go back.
    public func advance(to frame: Int) {
        while self.frame < frame {
            autoreleasepool { runSteps(to: min(self.frame + Self.stepsPerBuffer, frame)) }
        }
    }

    private func runSteps(to last: Int) {
        if buffersInFlight.count == Self.mostBuffersInFlight { buffersInFlight.removeFirst().waitUntilCompleted() }
        let buffer = commandQueue.makeCommandBuffer()
        if let buffer {
            for next in (frame + 1)...last {
                simulation.step(states(next), frame: next, linger: linger, into: buffer)
            }
            buffer.commit()
            buffersInFlight.append(buffer)
        }
        frame = last
    }

    /// Draws the frame reached, filling the texture. The shapes are the same at any size.
    /// - Parameters:
    ///   - texture: One in `pixelFormat` that can be a render target.
    ///   - commandBuffer: One from `commandQueue`. Commit it before calling `advance` or `prepare` again, or it
    ///     shows later ink.
    public func draw(into texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        precondition(commandBuffer.commandQueue === commandQueue, "The command buffer is from another queue")

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        let state = states(frame)
        var ripples = simulation.recentDrops.compactMap(Ripple.init)
        var scene = Scene(
            padRatios: state.padRatios, lightningPlace: state.lightningPlace,
            time: Float(Double(frame) / Double(framesPerSecond)), lightning: state.lightning,
            padLevel: state.padLevel, brightness: Self.brightness(loudness: state.loudness), fade: state.fade,
            frame: UInt32(frame), rippleCount: UInt32(ripples.count)
        )
        // Metal does not accept an empty list.
        if ripples.isEmpty { ripples.append(Ripple(colour: SIMD3(), place: SIMD2(), radius: 0)) }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&scene, length: MemoryLayout<Scene>.stride, index: 0)
        encoder.setFragmentBytes(ripples, length: ripples.count * MemoryLayout<Ripple>.stride, index: 1)
        encoder.setFragmentTexture(simulation.ink, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// How bright the sky and water are. At 0.8, where most of a song's fuller passages lie, they are as in the
    /// mockup, and the loudest are less than a quarter brighter than silence.
    private static func brightness(loudness: Float) -> Float {
        0.84 + 0.2 * loudness
    }
}

// These match the structures of the same names in Scene.metal.

private struct Scene {
    var padRatios: SIMD3<Float>
    var lightningPlace: SIMD2<Float>
    var time, lightning, padLevel, brightness, fade: Float
    var frame, rippleCount: UInt32
}

private struct Ripple {
    var colour: SIMD3<Float>
    var place: SIMD2<Float>
    var radius: Float
}

private extension Ripple {
    /// The ring around a drop, or nil once it is too faint to see.
    init?(_ drop: FluidSimulation.RecentDrop) {
        // Other hits are pale, so they need less to be seen, and louder ones show more.
        let strength = 0.32 * exp(-2.4 * drop.age) * (drop.isInk ? 1 : 0.8 * drop.amount)
        guard strength > 0.002 else { return nil }
        self.init(colour: drop.colour * strength, place: drop.place, radius: 0.085 * drop.age)
    }
}
