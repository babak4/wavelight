import Foundation
import Metal
import Testing
import WaveCore
@testable import WaveScene

@Suite struct SceneRendererTests {
    @Test func skyIsNavy() throws {
        let stage = try Stage()
        stage.renderer.prepare(SceneDirector(score: Score(duration: 10), settings: SceneSettings()),
                               settings: SceneSettings(), at: 60)
        let sky = stage.picture().average(rows: 0..<0.4)

        #expect(sky.z >= 2 * sky.x, "The sky is \(sky)")
        #expect(sky.z > 0.05, "The sky is \(sky)")
    }

    /// The brightest line is the frame's own sound, and without any it lies level.
    @Test func wavesShowOnTheHorizon() throws {
        let stage = try Stage()
        // The sine peaks and dips nearest the middle at these places across the picture.
        let peak = 0.45, dip = 0.55
        let calm = stage.show(FrameState(loudness: 1))
        for x in [peak, dip] {
            let height = calm.brightestHeight(at: x, between: 0.6..<0.8)
            #expect(abs(height - 0.7) < 0.01, "\(height) at \(x)")
        }
        // The lines from before are upside down, each less high than the last, so that none lies on another.
        let echoes = [-1, -2.0 / 3, -1.0 / 3].flatMap { height in sineWindow.map { $0 * Float(height) } }
        let waving = stage.show(FrameState(waves: sineWindow + echoes, loudness: 1))
        #expect(waving.brightestHeight(at: peak, between: 0.6..<0.8) > 0.75)
        #expect(waving.brightestHeight(at: dip, between: 0.6..<0.8) < 0.66)
    }

    @Test(arguments: [SIMD2<Float>(0.5, 0.74), SIMD2(0.15, 0.88), SIMD2(0.85, 0.81)])
    func lightningStaysInTheSky(place: SIMD2<Float>) throws {
        let stage = try Stage()
        let dark = stage.show(FrameState(lightningPlace: place, loudness: 1))
        let lit = stage.show(FrameState(lightning: 1, lightningPlace: place, loudness: 1))

        let rise = lit.brightness - dark.brightness
        #expect(rise < 0.2, "The whole picture is brighter by \(rise)")
        // It does light the clouds, and those more than the water.
        let sky = lit.average(rows: 0..<0.4) - dark.average(rows: 0..<0.4)
        let water = lit.average(rows: 0.4..<1) - dark.average(rows: 0.4..<1)
        #expect(sky.z > 0.05)
        #expect(sky.z > water.z)
    }

    @Test func sizeDoesNotChangeShapes() throws {
        let stage = try Stage()
        stage.play(busySong, to: 400)
        let hd = stage.picture()
        let ultraHD = stage.picture(width: 3840, height: 2160)

        let difference = ultraHD.halved().difference(from: hd)
        #expect(difference < 0.02, "They differ by \(difference)")
        // So dark a picture differs little even when it is wrong.
        #expect(difference < 0.005, "They differ by \(difference)")
    }

    @Test func scrubbingMatchesPlaying() throws {
        let played = try Stage(), scrubbed = try Stage()
        played.play(busySong, to: 600)
        scrubbed.renderer.prepare(SceneDirector(score: busySong, settings: SceneSettings()),
                                  settings: SceneSettings(), at: 600)

        let difference = scrubbed.picture().difference(from: played.picture())
        #expect(difference < 0.02, "They differ by \(difference)")
        // So dark a picture differs little even when it is wrong.
        #expect(difference < 0.005, "They differ by \(difference)")
    }

    /// However many frames are drawn, every step is run.
    @Test func skippingFramesChangesNothing() throws {
        let smooth = try Stage(), hurried = try Stage()
        smooth.play(busySong, to: 0)
        for frame in 1...150 { smooth.renderer.advance(to: frame) }
        hurried.play(busySong, to: 150)
        // Going back is for `prepare`.
        hurried.renderer.advance(to: 20)

        #expect(hurried.picture() == smooth.picture())
    }

    /// As a display does, which may be fast or slow, or stop for a while, and as a user does.
    @Test func movesByTheShortestWay() throws {
        let stage = try Stage()
        var asked: [Int] = []
        stage.renderer.prepare(linger: 1.5, at: 0) { frame in
            asked.append(frame)
            return FrameState()
        }
        func steps(to frame: Int) -> [Int] {
            asked = []
            stage.renderer.move(to: frame)
            return asked
        }
        #expect(steps(to: 1) == [1])
        // A 120 Hz display asks for each frame twice.
        #expect(steps(to: 1) == [])
        #expect(steps(to: 31) == Array(2...31))
        // Up to the lead-in of twice the linger, every step.
        #expect(steps(to: 211) == Array(32...211))
        // Beyond that, and back, only the lead-in.
        #expect(steps(to: 10_000) == Array(9_820...10_000))
        #expect(steps(to: 9_999) == Array(9_819...9_999))
        #expect(steps(to: 0) == [0])
    }

    /// Moving far keeps the song, and its text.
    @Test func movingBackMatchesScrubbing() throws {
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        let director = SceneDirector(score: busySong, settings: settings)
        let moved = try Stage(), scrubbed = try Stage()
        moved.renderer.prepare(director, settings: settings, at: 500)
        moved.renderer.move(to: 300)
        scrubbed.renderer.prepare(director, settings: settings, at: 300)
        #expect(moved.picture() == scrubbed.picture())

        // The text can still change.
        moved.renderer.updateText(settings: SceneSettings())
        #expect(moved.picture() != scrubbed.picture())
    }

    @Test func reportsStepsThatFail() throws {
        let stage = try Stage()
        stage.play(busySong, to: 60)
        _ = stage.picture()
        #expect(stage.renderer.failure == nil)

        stage.renderer.makeStepBuffer = { _ in nil }
        stage.renderer.advance(to: 61)
        #expect(stage.renderer.failure != nil)

        // It is not forgotten when later steps succeed, only by starting again.
        stage.renderer.makeStepBuffer = { $0.makeCommandBuffer() }
        stage.renderer.advance(to: 62)
        _ = stage.picture()
        #expect(stage.renderer.failure != nil)
        stage.play(busySong, to: 60)
        #expect(stage.renderer.failure == nil)
    }

    @Test func keepsTheFirstFailure() {
        let failures = FailureLog()
        failures.note(nil)
        #expect(failures.first == nil)
        failures.note(SceneError.noTexture)
        failures.note(SceneError.noCommandBuffer)
        failures.note(nil)
        guard case SceneError.noTexture? = failures.first else {
            Issue.record("Kept \(String(describing: failures.first))")
            return
        }
    }

    @Test func dropsShowWhereTheyLand() throws {
        for (x, distance) in [(0.25, 0.3), (0.75, 0.7)] {
            let stage = try Stage()
            let drop = Drop(x: x, distance: distance, radius: 0.03, amount: 3, colour: SIMD3(1, 0.36, 0.04), isInk: true)
            stage.renderer.prepare(linger: 1, at: 3) { FrameState(drops: $0 == 0 ? [drop] : []) }
            let centre = stage.picture().centreOfRed

            // The horizon is 0.4 of the way down.
            #expect(abs(centre.x - x) < 0.02, "\(centre)")
            #expect(abs(centre.y - (1 - 0.6 * distance)) < 0.04, "\(centre)")
        }
    }

    @Test func otherHitsShowAsFaintRipples() throws {
        let stage = try Stage()
        let hit = Drop(x: 0.5, distance: 0.4, radius: 0.012, amount: 0.7, colour: SIMD3(0.72, 0.82, 1), isInk: false)
        func show(_ drops: [Drop]) -> Picture {
            stage.renderer.prepare(linger: 1, at: 12) { FrameState(drops: $0 == 0 ? drops : [], loudness: 0.8) }
            return stage.picture()
        }
        let rise = show([hit]).greatestRise(from: show([]))

        #expect(rise > 0.06 && rise < 0.3, "The ripple is brighter by \(rise)")
    }

    @Test func loudnessBrightensGently() throws {
        let stage = try Stage()
        let quiet = stage.show(FrameState(loudness: 0)), loud = stage.show(FrameState(loudness: 1))

        // The sky and water well away from the lines of sound, which brighten far more.
        for rows in [0..<0.2, 0.6..<1] {
            let ratio = loud.average(rows: rows).sum() / quiet.average(rows: rows).sum()
            #expect(ratio > 1.05 && ratio <= 1.25, "Brighter by \(ratio) times")
        }
    }

    @Test func fadesToBlack() throws {
        let stage = try Stage()
        let full = FrameState(lightning: 1, waves: sineWaves, loudness: 1)
        var half = full, none = full
        half.fade = 0.5
        none.fade = 0

        #expect(abs(stage.show(half).brightness / stage.show(full).brightness - 0.5) < 0.03)
        #expect(stage.show(none).brightness == 0)
    }

    @Test func grainChangesEveryFrameButRepeats() throws {
        let stage = try Stage()
        let first = stage.show(FrameState(), frame: 100), next = stage.show(FrameState(), frame: 101)

        #expect(first != next)
        // A second later it is not the same grain again.
        #expect(first != stage.show(FrameState(), frame: 160))
        #expect(first == stage.show(FrameState(), frame: 100))
    }

    /// Time grows too large for a float to hold precisely, which must not make the picture jump or coarsen.
    @Test func movesAsSmoothlyAfterAnHour() throws {
        let stage = try Stage()
        func movement(from start: Int) -> [Double] {
            stage.renderer.prepare(linger: 1, at: start) { _ in FrameState(waves: sineWaves, loudness: 1) }
            let pictures = (start...start + 6).map { frame in
                stage.renderer.advance(to: frame)
                return stage.picture(width: 960, height: 540)
            }
            return zip(pictures, pictures.dropFirst()).map { $1.difference(from: $0) }
        }
        let early = movement(from: 600), late = movement(from: 216_000)

        let typical = early.reduce(0, +) / Double(early.count)
        for step in late { #expect(step > 0.7 * typical && step < 1.4 * typical, "\(late), at first \(early)") }
    }

    /// WAVELIGHT_SPEED_TESTS=1 swift test -c release -Xswiftc -enable-testing --filter drawingIsFastEnough
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WAVELIGHT_SPEED_TESTS"] == "1"))
    func drawingIsFastEnough() throws {
        let stage = try Stage()
        stage.play(busySong, to: 600)
        for (width, height, limit) in [(1920, 1080, 0.006), (3840, 2160, 0.020)] {
            let time = stage.drawingTime(width: width, height: height)
            print("Drawing at \(width)x\(height) takes \(time * 1000) ms of GPU time")
            #expect(time < limit)
        }
    }
}

// MARK: - Helpers

/// A window of a sine of full height, five cycles across the picture.
let sineWindow: [Float] = (0..<240).map { sin(2 * .pi * 5 * Float($0) / 239) }
/// The same on all four lines.
let sineWaves: [Float] = (0..<4).flatMap { _ in sineWindow }

/// Notes, bass drums, other hits and a steady tone, for 12 seconds.
let busySong = Score(
    duration: 12,
    notes: stride(from: 0, to: 11.5, by: 0.17).enumerated().map { index, time in
        NoteEvent(time: time, duration: 0.2, pitch: Double(38 + (index * 7) % 50), strength: 0.8, clarity: 1)
    },
    kicks: stride(from: 0, to: 12, by: 0.5).map { HitEvent(time: $0, strength: 0.9) },
    hits: stride(from: 0.25, to: 12, by: 0.5).map { HitEvent(time: $0, strength: 0.6) },
    loudness: Array(repeating: 0.9, count: 120),
    waveform: Waveform(samples: (0..<12 * Waveform.rate).map {
        Int16(12_000 * sin(2 * .pi * 220 * Double($0) / Double(Waveform.rate)))
    })
)

/// A renderer, and what is needed to look at its pictures.
final class Stage {
    let renderer: SceneRenderer
    private let device: MTLDevice

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        renderer = try SceneRenderer(device: device)
    }

    /// Plays a song from its start.
    func play(_ score: Score, to frame: Int) {
        let settings = SceneSettings()
        renderer.prepare(SceneDirector(score: score, settings: settings), settings: settings, at: 0)
        renderer.advance(to: frame)
    }

    /// The picture of one state, with no ink.
    func show(_ state: FrameState, frame: Int = 600) -> Picture {
        renderer.prepare(linger: 1, at: frame) { _ in state }
        return picture()
    }

    func picture(width: Int = 1920, height: Int = 1080) -> Picture {
        let (texture, _) = draw(width: width, height: height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return Picture(width: width, height: height, bytes: bytes)
    }

    /// The average number of seconds the GPU spends on a picture.
    func drawingTime(width: Int, height: Int) -> Double {
        let times = (0..<60).map { _ in draw(width: width, height: height).time }
        return times.dropFirst(10).reduce(0, +) / 50
    }

    private func draw(width: Int, height: Int) -> (texture: MTLTexture, time: Double) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: SceneRenderer.pixelFormat, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let texture = device.makeTexture(descriptor: descriptor)!
        let buffer = renderer.commandQueue.makeCommandBuffer()!
        renderer.draw(into: texture, commandBuffer: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        #expect(buffer.error == nil)
        return (texture, buffer.gpuEndTime - buffer.gpuStartTime)
    }
}

/// A finished picture's bytes: blue, green, red and alpha, row by row from the top. Everything measured from
/// them is 0...1.
struct Picture: Equatable {
    let width, height: Int
    let bytes: [UInt8]

    /// The average of red, green and blue over the whole picture.
    var brightness: Float { average(rows: 0..<1).sum() / 3 }

    /// The average red, green and blue of some rows, given as shares of the height from the top.
    func average(rows: Range<Double>) -> SIMD3<Float> {
        var sums = SIMD3<Int>()
        let range = pixels(in: rows)
        for pixel in range {
            sums &+= SIMD3(Int(bytes[pixel * 4 + 2]), Int(bytes[pixel * 4 + 1]), Int(bytes[pixel * 4]))
        }
        return SIMD3<Float>(sums) / Float(range.count * 255)
    }

    /// How much brighter than another picture of its size it is, where that is most.
    func greatestRise(from other: Picture) -> Float {
        let rises = (0..<width * height).lazy.map { pixel in
            (0..<3).reduce(0) { $0 + Int(self.bytes[pixel * 4 + $1]) - Int(other.bytes[pixel * 4 + $1]) }
        }
        return Float(rises.max()!) / (3 * 255)
    }

    /// The middle of what is strongly red, from 0 to 1 across and down.
    var centreOfRed: SIMD2<Double> {
        var sum = SIMD2<Double>(), count = 0.0
        for pixel in 0..<width * height where bytes[pixel * 4 + 2] > 128 {
            sum += SIMD2(Double(pixel % width) + 0.5, Double(pixel / width) + 0.5)
            count += 1
        }
        return sum / count / SIMD2(Double(width), Double(height))
    }

    /// How far up the picture, 0...1, the brightest pixel is at a place across it, looking between two heights.
    func brightestHeight(at x: Double, between heights: Range<Double>) -> Double {
        let column = Int(x * Double(width))
        let rows = Int((1 - heights.upperBound) * Double(height))..<Int((1 - heights.lowerBound) * Double(height))
        func light(_ row: Int) -> Int {
            (0..<3).reduce(0) { $0 + Int(bytes[(row * width + column) * 4 + $1]) }
        }
        return 1 - (Double(rows.max { light($0) < light($1) }!) + 0.5) / Double(height)
    }

    /// The average difference between the bytes of two pictures of one size.
    func difference(from other: Picture) -> Double {
        var sum = 0
        for index in bytes.indices where index % 4 != 3 { sum += abs(Int(bytes[index]) - Int(other.bytes[index])) }
        return Double(sum) / Double(width * height * 3 * 255)
    }

    /// The picture at half its size, each pixel the average of four.
    func halved() -> Picture {
        var result = [UInt8](repeating: 255, count: bytes.count / 4)
        let rowBytes = width * 4
        for row in 0..<height / 2 {
            for column in 0..<width / 2 {
                for channel in 0..<4 {
                    let first = row * 2 * rowBytes + column * 8 + channel
                    let sum = Int(bytes[first]) + Int(bytes[first + 4])
                        + Int(bytes[first + rowBytes]) + Int(bytes[first + rowBytes + 4])
                    result[(row * width / 2 + column) * 4 + channel] = UInt8((sum + 2) / 4)
                }
            }
        }
        return Picture(width: width / 2, height: height / 2, bytes: result)
    }

    private func pixels(in rows: Range<Double>) -> Range<Int> {
        Int(rows.lowerBound * Double(height)) * width..<Int(rows.upperBound * Double(height)) * width
    }
}
