import AVFoundation
import CoreVideo
import Metal
import OSLog
import WaveAnalysis
import WaveCore
import WaveScene

/// Why a video could not be made.
public enum ExportError: Error {
    /// The disk has less room than the video is expected to need, in bytes.
    case notEnoughSpace(needed: Int64)
    /// The reason, for the user to read.
    case failed(String)
}

/// Turns a song and its score into a video.
public struct Exporter: Sendable {
    /// Pictures being drawn at once, so that the graphics processor and the encoder both stay busy.
    private static let picturesInFlight = 3

    private let freeSpace: @Sendable (URL) throws -> Int64?
    private let makeRenderer: @Sendable (any MTLDevice) throws -> SceneRenderer
    private let makeFolder: @Sendable (URL) throws -> URL

    public init() {
        self.init(freeSpace: Self.freeSpace)
    }

    /// Tests say how much space is free, make renderers that fail, and choose where the unfinished file is kept.
    init(freeSpace: @escaping @Sendable (URL) throws -> Int64? = Self.freeSpace,
         makeRenderer: @escaping @Sendable (any MTLDevice) throws -> SceneRenderer = {
             try SceneRenderer(device: $0)
         },
         makeFolder: @escaping @Sendable (URL) throws -> URL = VideoWriter.temporaryFolder) {
        self.freeSpace = freeSpace
        self.makeRenderer = makeRenderer
        self.makeFolder = makeFolder
    }

    /// Writes the video, with silence after the song while the picture fades and shows any credits. Any older file
    /// is replaced, but only once the new one is complete.
    ///
    /// Reports how far it has got, from 0 to 1. Cancelling the task stops it, and it then throws
    /// `CancellationError`. All other errors are `ExportError`s.
    public func export(song: SongFile, score: Score, settings: SceneSettings, size: VideoSize, to destination: URL,
                       progress: @Sendable (Double) -> Void) async throws {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Exporting a video")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let director = SceneDirector(score: score, settings: settings)
        let needed = Self.spaceNeeded(frames: director.frameCount, size: size)
        do {
            if let free = try freeSpace(destination), free < needed {
                throw ExportError.notEnoughSpace(needed: needed)
            }
            try await write(director, song: song, settings: settings, size: size, to: destination, progress: progress)
        } catch {
            throw Self.explained(error, needed: needed)
        }
    }

    private func write(_ director: SceneDirector, song: SongFile, settings: SceneSettings, size: VideoSize,
                       to destination: URL, progress: @Sendable (Double) -> Void) async throws {
        let maker = try PictureMaker(size: size, makeRenderer: makeRenderer)
        let writer = try VideoWriter(to: destination, size: size, song: song.url, tail: director.tail,
                                     workingIn: makeFolder(destination))
        defer { writer.cancel() }
        var meter = ProgressMeter()
        meter.show(0, to: progress)
        maker.renderer.prepare(director, settings: settings, at: 0)

        // Oldest first.
        var pictures: [Picture] = []
        // The graphics processor must be done with them before they go.
        defer { for picture in pictures { picture.wait() } }
        func writeOldest() async throws {
            let picture = pictures.removeFirst()
            await picture.commands.completed()
            if let failure = maker.renderer.failure { throw PictureError.notDrawn(failure) }
            try await writer.append(picture.pixels, frame: picture.frame)
            // The last step is completing the file.
            meter.show(Double(picture.frame + 1) / Double(director.frameCount + 1), to: progress)
        }
        for frame in 0..<director.frameCount {
            if pictures.count == Self.picturesInFlight { try await writeOldest() }
            pictures.append(try maker.picture(of: frame))
        }
        while !pictures.isEmpty { try await writeOldest() }
        try await writer.finish()
        progress(1)
    }

    // MARK: - Space

    /// The bytes that must be free. The encoder only keeps near its bit rate, so there is a tenth more than that
    /// comes to, and a little for a short video, where it varies most.
    private static func spaceNeeded(frames: Int, size: VideoSize) -> Int64 {
        size.fileSize(seconds: Double(frames) / Double(framesPerSecond)) * 11 / 10 + 10_000_000
    }

    /// The bytes free for a new file, counting what the system would clear away to make room for it. Nil if the disk
    /// does not say.
    @Sendable static func freeSpace(for file: URL) throws -> Int64? {
        let values = try file.deletingLastPathComponent().resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Disks that are not the Mac's own may give 0 for the first.
        let free = max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
        let isKnown = values.volumeAvailableCapacityForImportantUsage != nil || values.volumeAvailableCapacity != nil
        return isKnown ? free : nil
    }

    // MARK: - Errors

    private static func explained(_ error: any Error, needed: Int64) -> any Error {
        if Task.isCancelled { return CancellationError() }
        switch error {
        case is CancellationError, is ExportError:
            return error
        case let error as AVError where error.code == .diskFull:
            return ExportError.notEnoughSpace(needed: needed)
        case let error as CocoaError where error.code == .fileWriteOutOfSpace:
            return ExportError.notEnoughSpace(needed: needed)
        case let error as POSIXError where error.code == .ENOSPC:
            return ExportError.notEnoughSpace(needed: needed)
        case is SongError:
            return ExportError.failed("The song can no longer be read.")
        case PictureError.notDrawn(let cause):
            // Metal's own descriptions are full of codes, so they are only logged.
            log.error("Drawing failed: \(cause, privacy: .public)")
            return ExportError.failed("The graphics processor could not draw the picture. Closing other apps may help.")
        default:
            // It may name the user's files.
            log.error("Writing failed: \(error, privacy: .private)")
            return ExportError.failed(readable(error) ?? "The video could not be written.")
        }
    }

    /// The system's description of an error, if it is a sentence for the user. For errors that it knows nothing of,
    /// it makes one up from the name of their kind, which it shortens to "Cocoa" for its own, and a number.
    private static func readable(_ error: any Error) -> String? {
        let domain = (error as NSError).domain, description = error.localizedDescription
        let areDescribed = [NSCocoaErrorDomain, NSURLErrorDomain, AVFoundationErrorDomain]
        let isMadeUp = description.contains(domain) || description.contains("Cocoa")
        return areDescribed.contains(domain) && !isMadeUp ? description : nil
    }
}

private let log = Logger(subsystem: "Wavelight", category: "Export")

private enum PictureError: Error {
    case notDrawn(any Error)
}

/// Passes on how far something has got, at most 20 times a second.
private struct ProgressMeter {
    private var last: ContinuousClock.Instant?

    mutating func show(_ value: Double, to progress: (Double) -> Void) {
        let now = ContinuousClock.now
        if let last, now - last < .milliseconds(50) { return }
        last = now
        progress(value)
    }
}

// MARK: - Pictures

/// A picture on its way from the graphics processor to the encoder.
struct Picture {
    let frame: Int
    let pixels: CVPixelBuffer
    /// Kept until the commands are done, as Core Video may otherwise reuse the memory.
    let texture: CVMetalTexture
    let commands: any MTLCommandBuffer

    func wait() { commands.waitUntilCompleted() }
}

/// Draws straight into memory that the encoder reads, which is used again once it has done so.
struct PictureMaker {
    let renderer: SceneRenderer
    private let size: VideoSize
    private let pool: CVPixelBufferPool
    private let textures: CVMetalTextureCache

    init(size: VideoSize, makeRenderer: (any MTLDevice) throws -> SceneRenderer) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw ExportError.failed("This Mac's graphics processor cannot be used.")
        }
        do { renderer = try makeRenderer(device) } catch { throw PictureError.notDrawn(error) }
        self.size = size

        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: size.width, kCVPixelBufferHeightKey: size.height,
            kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &pool)
        var textures: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, [
            kCVMetalTextureUsage: MTLTextureUsage.renderTarget.rawValue,
        ] as CFDictionary, &textures)
        guard let pool, let textures else { throw outOfMemory }
        self.pool = pool
        self.textures = textures
    }

    /// Starts drawing a frame. Frames must come in order.
    func picture(of frame: Int) throws -> Picture {
        try autoreleasepool {
            renderer.advance(to: frame)

            var pixels: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels)
            guard let pixels else { throw outOfMemory }
            // What the renderer writes. The video is Rec. 709, whose curve differs, most of all in the darks, so the
            // writer converts the values. Without these it would take them to be Rec. 709 already.
            CVBufferSetAttachments(pixels, [
                kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_sRGB,
            ] as CFDictionary, .shouldPropagate)

            var made: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, textures, pixels, nil, SceneRenderer.pixelFormat,
                                                      size.width, size.height, 0, &made)
            guard let made, let texture = CVMetalTextureGetTexture(made),
                  let commands = renderer.commandQueue.makeCommandBuffer()
            else { throw outOfMemory }
            renderer.draw(into: texture, commandBuffer: commands)
            commands.commit()
            return Picture(frame: frame, pixels: pixels, texture: made, commands: commands)
        }
    }
}

private let outOfMemory = ExportError.failed("There is not enough memory to draw the picture.")
