import Foundation
import Metal
import Synchronization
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

    /// The first thing to go wrong on the GPU, or in giving it work, since the ink last started afresh, by
    /// `prepare` or `move`. The pictures from then on cannot be trusted. That includes drawing the lettering: a
    /// line of it that fails is left out, and tried again at the next `updateLook` or fresh start.
    ///
    /// The GPU reports a failure only when it reaches the work. Once a command buffer given to `draw` has
    /// completed, this covers that picture and every step before it.
    public var failure: (any Error)? {
        for buffer in buffersInFlight { failures.note(buffer.error) }
        return failures.first
    }

    private static let shaftFormat = MTLPixelFormat.r16Float
    /// About 5 ms of work on an M3.
    private static let stepsPerBuffer = 12
    private static let mostBuffersInFlight = 3

    private let simulation: FluidSimulation
    private let pipeline, shaftPipeline: MTLRenderPipelineState
    private var states: (Int) -> FrameState = { _ in FrameState() }
    private var waves: (Int) -> [Wave] = { _ in [] }
    /// Where `states` and `waves` come from, kept so that the look can change.
    private var director: SceneDirector?
    private var title = TextLine(), artist = TextLine(), album = TextLine(), link = TextLine()
    /// Behind the artist name and address, when they return in the sky.
    private var shafts = LightShafts()
    /// Those last taken up, which the lines of text were set from.
    private var lookSettings: SceneSettings?
    /// Stands in for a line with nothing to show.
    private let noText: MTLTexture
    private var linger = 1.0
    /// The frame that the ink has reached.
    private var frame = 0
    /// Those that hold simulation steps, oldest first.
    private var buffersInFlight: [MTLCommandBuffer] = []
    private var failures = FailureLog()
    /// Replaced in tests, to fail.
    var makeStepBuffer: (MTLCommandQueue) -> MTLCommandBuffer? = { $0.makeCommandBuffer() }
    var makeTextBuffer: (MTLCommandQueue) -> MTLCommandBuffer? = { $0.makeCommandBuffer() }

    public init(device: MTLDevice) throws {
        guard let commandQueue = device.makeCommandQueue() else { throw SceneError.noCommandQueue }
        self.commandQueue = commandQueue
        simulation = try FluidSimulation(device: device)

        let blank = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        blank.storageMode = .shared
        guard let noText = device.makeTexture(descriptor: blank) else { throw SceneError.noTexture }
        noText.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8(0)], bytesPerRow: 1)
        self.noText = noText

        let library = try makeShaderLibrary(["Noise", "Scene"], device: device)
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw SceneError.missingShader(name) }
            return function
        }
        func makePipeline(_ fragment: String, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try function("coverPicture")
            descriptor.fragmentFunction = try function(fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        pipeline = try makePipeline("drawPicture", format: Self.pixelFormat)
        shaftPipeline = try makePipeline("drawShafts", format: Self.shaftFormat)
    }

    /// Gets ready to draw a frame of a song, whatever came before. The ink starts from clear water a little
    /// earlier in the song, long enough ago for any older ink to have faded.
    public func prepare(_ director: SceneDirector, settings: SceneSettings, at frame: Int) {
        prepare(linger: settings.linger, at: frame, states: director.state, waves: director.waves)
        self.director = director
        updateLook(settings: settings)
    }

    /// Goes to any frame of the song last prepared, for showing it live. Call it for every picture shown, with the
    /// frame being heard: nothing happens if that is still the same one.
    ///
    /// Going forward runs every step in between. Going back, or so far on that the ink there now will have faded,
    /// is the same as `prepare`, which then has less to do.
    public func move(to frame: Int) {
        if frame < self.frame || frame - self.frame > leadIn {
            restart(at: frame)
            // A name that could not be drawn is tried again, and reported again if it still cannot be.
            if let lookSettings { updateLook(settings: lookSettings) }
        } else {
            advance(to: frame)
        }
    }

    /// Takes up the title, artist name, album, address, font and number of waves from the next picture drawn,
    /// leaving the ink as it is. Other settings need `prepare`.
    public func updateLook(settings: SceneSettings) {
        lookSettings = settings
        let device = commandQueue.device
        let buffer = { self.makeTextBuffer(self.commandQueue) }
        let credits = Credits(settings)
        let texts = [(\SceneRenderer.title, settings.title), (\.artist, settings.artist),
                     (\.album, credits.album), (\.link, credits.link)]
        // Each on its own, so that one that fails does not stop the others.
        for (line, text) in texts {
            do {
                try self[keyPath: line].set(text, font: settings.fontName, device: device, makeBuffer: buffer)
            } catch {
                failures.note(error)
            }
        }
        do {
            try shafts.set(name: artist, address: link, key: [settings.artist, credits.link, settings.fontName],
                           using: drawShafts)
        } catch {
            failures.note(error)
        }
        director?.updateLook(settings: settings)
        if let director { (states, waves) = (director.state, director.waves) }
    }

    /// Draws the light that streams out from behind the artist name and address.
    private func drawShafts(of layout: ArtistLayout) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.shaftFormat, width: 1024, height: 512, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = commandQueue.device.makeTexture(descriptor: descriptor) else { throw SceneError.noTexture }
        guard let buffer = makeTextBuffer(commandQueue) else { throw SceneError.noCommandBuffer }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw SceneError.noEncoder }
        var layout = layout
        encoder.setRenderPipelineState(shaftPipeline)
        encoder.setFragmentBytes(&layout, length: MemoryLayout<ArtistLayout>.stride, index: 0)
        encoder.setFragmentTexture(artist.texture ?? noText, index: 0)
        encoder.setFragmentTexture(link.texture ?? noText, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        return texture
    }

    func prepare(linger: Double, at frame: Int, states: @escaping (Int) -> FrameState,
                 waves: @escaping (Int) -> [Wave] = { _ in [] }) {
        director = nil
        lookSettings = nil
        self.states = states
        self.waves = waves
        self.linger = linger
        restart(at: frame)
    }

    /// The steps after which older ink has faded.
    private var leadIn: Int { Int((max(2 * linger, 2) * Double(framesPerSecond)).rounded(.up)) }

    private func restart(at frame: Int) {
        simulation.reset()
        // What fails among the work for the last picture has nothing to do with the next.
        for buffer in buffersInFlight { buffer.waitUntilCompleted() }
        buffersInFlight = []
        failures = FailureLog()

        let frame = max(frame, 0)
        // The frame before the first to be run.
        self.frame = max(frame - leadIn, 0) - 1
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
        defer { frame = last }
        if buffersInFlight.count == Self.mostBuffersInFlight {
            let oldest = buffersInFlight.removeFirst()
            oldest.waitUntilCompleted()
            failures.note(oldest.error)
        }
        guard let buffer = makeStepBuffer(commandQueue) else { return failures.note(SceneError.noCommandBuffer) }
        for next in (frame + 1)...last {
            if !simulation.step(states(next), frame: next, linger: linger, into: buffer) {
                failures.note(SceneError.noEncoder)
            }
        }
        buffer.commit()
        buffersInFlight.append(buffer)
    }

    /// Draws the frame reached, filling the texture. The shapes are the same at any size.
    /// - Parameters:
    ///   - texture: One in `pixelFormat` that can be a render target.
    ///   - commandBuffer: One from `commandQueue`. Commit it before calling `advance` or `prepare` again, or it
    ///     shows later ink.
    public func draw(into texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        precondition(commandBuffer.commandQueue === commandQueue, "The command buffer is from another queue")

        var lines = waves(frame)
        // With no sound there is still one line, lying calm.
        if lines.isEmpty { lines = [Wave(points: [Float](repeating: 0, count: Waveform.windowCount))] }
        // The shader reads this many of each, whatever it is given.
        precondition(lines.allSatisfy { $0.points.count == Waveform.windowCount },
                     "A line of sound does not have \(Waveform.windowCount) points")
        let points = lines.flatMap(\.points)
        // Too long to be handed over as bytes. The command buffer keeps it until the GPU is done.
        guard let pointBuffer = commandQueue.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<Float>.stride
        ) else { return failures.note(SceneError.noBuffer) }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return failures.note(SceneError.noEncoder)
        }
        commandBuffer.addCompletedHandler { [failures] in failures.note($0.error) }
        defer { encoder.endEncoding() }

        let state = states(frame)
        var ripples = simulation.recentDrops.compactMap(Ripple.init)
        let looks = lines.map { WaveLine(age: $0.age, strength: $0.strength) }
        var scene = Scene(
            lightningPlace: state.lightningPlace,
            time: Float(Double(frame) / Double(framesPerSecond)), lightning: state.lightning,
            loudness: state.loudness, brightness: Self.brightness(loudness: state.loudness), fade: state.fade,
            frame: UInt32(frame), rippleCount: UInt32(ripples.count), waveCount: UInt32(lines.count),
            // With no title to show, none crosses.
            titleProgress: title.texture == nil ? -1 : state.titleProgress,
            pictureWidth: Float(texture.width)
        )
        let credits = creditLines(level: state.creditsLevel)
        var artistName = artistShowing(in: state), songName = songShowing(in: state)
        // Metal does not accept an empty list.
        if ripples.isEmpty { ripples.append(Ripple(colour: SIMD3(), place: SIMD2(), radius: 0)) }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&scene, length: MemoryLayout<Scene>.stride, index: 0)
        encoder.setFragmentBytes(ripples, length: ripples.count * MemoryLayout<Ripple>.stride, index: 1)
        encoder.setFragmentBytes(looks, length: looks.count * MemoryLayout<WaveLine>.stride, index: 2)
        encoder.setFragmentBuffer(pointBuffer, offset: 0, index: 3)
        encoder.setFragmentBytes(credits, length: credits.count * MemoryLayout<CreditLine>.stride, index: 4)
        encoder.setFragmentBytes(&artistName, length: MemoryLayout<ArtistShowing>.stride, index: 5)
        encoder.setFragmentBytes(&songName, length: MemoryLayout<SongShowing>.stride, index: 6)
        encoder.setFragmentTexture(simulation.ink, index: 0)
        encoder.setFragmentTexture(title.texture ?? noText, index: 1)
        encoder.setFragmentTexture(artist.texture ?? noText, index: 2)
        encoder.setFragmentTexture(album.texture ?? noText, index: 3)
        encoder.setFragmentTexture(link.texture ?? noText, index: 4)
        encoder.setFragmentTexture(shafts.texture ?? noText, index: 5)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// The lines of the credits, in the order they are read: title, artist name, album and address. Each takes its
    /// room from top to bottom, and those there are stand together in the middle of the picture: one with nothing
    /// to show takes none, and the rest close up.
    private func creditLines(level: Float) -> [CreditLine] {
        // A title too long for its box has a wider one, so that its letters stay the size of a short title's. The
        // box grows in height with them, but the letters do not, and what is added is empty.
        let titleWidth = min(0.5 / title.shrink, 0.9)
        // The width of each one's box, and its room, as shares of the picture's width and height.
        let lines: [(text: TextLine, width: Float, room: Float)] = [
            (title, titleWidth, 0.11), (artist, 0.36, 0.08), (album, 0.36, 0.08), (link, 0.42, 0.08),
        ]
        let height = lines.reduce(0) { $0 + ($1.text.texture == nil ? 0 : $1.room) }
        // Heights are from the bottom of the picture up.
        var top = 0.5 + height / 2
        return lines.map { line in
            guard line.text.texture != nil else { return CreditLine(centre: 0, width: line.width, level: 0) }
            top -= line.room
            return CreditLine(centre: top + line.room / 2, width: line.width, level: level)
        }
    }

    /// The artist name and address as they return in the sky.
    private func artistShowing(in state: FrameState) -> ArtistShowing {
        let layout = ArtistLayout(name: artist, address: link)
        let showing = state.artistName
        // With nothing to light there is no light, and lettering whose light could not be drawn is left out with it.
        let isThere = shafts.texture != nil
        return ArtistShowing(
            layout: layout,
            place: SIMD2(NameLayout.kept(showing.place.x, width: layout.ink), showing.place.y),
            level: isThere ? showing.level : 0, light: isThere ? showing.light : 0,
            // It would cross the song name, if there is one.
            reflection: title.texture == nil ? 1 : 1 - 0.9 * state.songName.level
        )
    }

    /// The song name as it returns under the water.
    private func songShowing(in state: FrameState) -> SongShowing {
        let size: Float = 0.066, showing = state.songName
        let width = NameLayout.boxWidth(size: size, of: title)
        return SongShowing(
            // Its near side is wider than its middle, and spreads from the middle of the picture.
            place: SIMD2(NameLayout.kept(showing.place.x, width: 1.14 * width * title.inkWidth), showing.place.y),
            width: width,
            bend: min(width * NameLayout.letters * title.shrink / size, 1),
            level: title.texture == nil ? 0 : showing.level
        )
    }

    /// How bright the sky and water are. At 0.8, where most of a song's fuller passages lie, they are as in the
    /// mockup, and the loudest are less than a quarter brighter than silence.
    private static func brightness(loudness: Float) -> Float {
        0.84 + 0.2 * loudness
    }
}

/// Remembers the first failure. Metal reports some of them on threads of its own.
final class FailureLog: Sendable {
    private let error = Mutex<(any Error)?>(nil)

    var first: (any Error)? { error.withLock { $0 } }

    /// Takes note of an error, if there is one.
    func note(_ new: (any Error)?) {
        error.withLock { $0 = $0 ?? new }
    }
}

// These match the structures of the same names in Scene.metal.

private struct Scene {
    var lightningPlace: SIMD2<Float>
    var time, lightning, loudness, brightness, fade: Float
    var frame, rippleCount, waveCount: UInt32
    var titleProgress, pictureWidth: Float
}

private struct WaveLine {
    var age, strength: Float
}

private struct CreditLine {
    var centre, width, level: Float
}

/// As the structure in Scene.metal, whose `ArtistLayout` is in NameLayout.swift.
private struct ArtistShowing {
    var layout: ArtistLayout
    var place: SIMD2<Float>
    var level, light, reflection: Float
}

private struct SongShowing {
    var place: SIMD2<Float>
    var width, bend, level: Float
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
