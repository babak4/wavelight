@preconcurrency import AVFoundation
import WaveAnalysis
import WaveCore

/// The sizes of video that can be written.
public enum VideoSize: Sendable {
    /// 1280 x 720 H.264.
    case preview
    /// 1920 x 1080 H.264.
    case hd
    /// 3840 x 2160 HEVC.
    case uhd

    public var width: Int {
        switch self {
        case .preview: 1280
        case .hd: 1920
        case .uhd: 3840
        }
    }

    public var height: Int { width * 9 / 16 }

    private var bitRate: Int {
        switch self {
        case .preview: 6_000_000
        case .hd: 20_000_000
        case .uhd: 60_000_000
        }
    }

    /// About how many bytes a video of so many seconds takes up, with its sound.
    func fileSize(seconds: Double) -> Int64 {
        Int64((Double(bitRate + soundBitRate) / 8 * seconds).rounded(.up))
    }

    fileprivate var settings: [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate, AVVideoExpectedSourceFrameRateKey: framesPerSecond,
        ]
        if self != .uhd { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        return [
            AVVideoCodecKey: self == .uhd ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }
}

private let sampleRate = 48_000
private let soundBitRate = 320_000

/// Writes pictures and a song's sound to an MP4 file, at 60 frames a second. Frame *n* is shown at song
/// time *n*/60. The file appears at its destination only when `finish` succeeds. Used by one task at a time.
public final class VideoWriter: @unchecked Sendable {
    private let destination, temporary: URL
    private let writer: AVAssetWriter
    private let video, audio: AVAssetWriterInput
    private let pictures: AVAssetWriterInputPixelBufferAdaptor
    private let sound: CMAudioFormatDescription
    private let song: SongReader
    /// Samples of silence still to follow the song.
    private var tailLeft: Int
    /// Samples written, and whether there are no more to write.
    private var samplesWritten = 0
    private var soundEnded = false
    /// The number after the last frame written.
    private var frames = 0

    /// `tail` is the seconds of silence after the song. The destination may not be the song itself.
    public convenience init(to destination: URL, size: VideoSize, song: URL, tail: Double) throws {
        try self.init(to: destination, size: size, song: song, tail: tail,
                      workingIn: Self.temporaryFolder(for: destination))
    }

    /// A new folder on the destination's disk, so that the finished file can be moved there in one step.
    @Sendable static func temporaryFolder(for destination: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
    }

    /// Writes in `folder`, which it removes in the end, whatever happens.
    init(to destination: URL, size: VideoSize, song: URL, tail: Double, workingIn folder: URL) throws {
        self.destination = destination
        temporary = folder.appending(path: destination.lastPathComponent)
        do {
            guard !isSameFile(destination, song) else {
                throw ExportError.failed("The video cannot take the place of the song it is made from.")
            }
            self.song = try SongReader(url: song, channels: 2)
            writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
        } catch {
            // `deinit` does not run for a writer that was never complete.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        tailLeft = Int((tail * Double(sampleRate)).rounded())
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                         channels: 2, interleaved: true)
        else { preconditionFailure("48 kHz stereo is always a format") }
        sound = format.formatDescription
        video = AVAssetWriterInput(mediaType: .video, outputSettings: size.settings)
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: soundBitRate,
        ])
        video.expectsMediaDataInRealTime = false
        audio.expectsMediaDataInRealTime = false
        pictures = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        writer.add(audio)
        // From here on `deinit` removes the folder.
        guard writer.startWriting() else { throw failure }
        writer.startSession(atSourceTime: .zero)
    }

    deinit { cancel() }

    /// Adds the picture for one frame. Frames must come in order, and the buffer must not be changed
    /// afterwards, as it is encoded later. Its colours are converted to the video's from those that its
    /// attachments name. With none, its values are taken to be Rec. 709 already.
    public func append(_ buffer: CVPixelBuffer, frame: Int) async throws {
        // The file interleaves the two, so the sound is kept a second ahead of the pictures.
        let ahead = (frame / framesPerSecond + 1) * sampleRate
        while true {
            try check()
            if samplesWritten < ahead, try writeSound() { continue }
            if video.isReadyForMoreMediaData { break }
            // The writer may be waiting for more sound before it takes another picture.
            if try !writeSound() { try await Task.sleep(for: .milliseconds(1)) }
        }
        let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(framesPerSecond))
        guard pictures.append(buffer, withPresentationTime: time) else { throw failure }
        frames = frame + 1
    }

    /// Completes the file and moves it to its destination, replacing any file there.
    public func finish() async throws {
        defer { cancel() }
        try check()
        video.markAsFinished()
        while !soundEnded, samplesWritten < frames * (sampleRate / framesPerSecond) {
            try check()
            if try !writeSound() { try await Task.sleep(for: .milliseconds(1)) }
        }
        if !soundEnded { audio.markAsFinished() }
        // Trims any sound that outlasts the pictures.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(framesPerSecond)))
        await writer.finishWriting()
        // The last moment to give up: after this the file is in its place.
        try Task.checkCancellation()
        guard writer.status == .completed else { throw failure }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    /// Gives up, removing what has been written. Does nothing after `finish`.
    public func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent())
    }

    private var failure: Error { writer.error ?? CocoaError(.fileWriteUnknown) }

    private func check() throws {
        try Task.checkCancellation()
        guard writer.status == .writing else { throw failure }
    }

    /// Writes the next piece of sound, if the writer is ready for one and there is one.
    private func writeSound() throws -> Bool {
        guard !soundEnded, audio.isReadyForMoreMediaData else { return false }
        var samples = try song.next()
        if samples == nil, tailLeft > 0 {
            let count = min(tailLeft, sampleRate / 2)
            tailLeft -= count
            samples = [Float](repeating: 0, count: count * 2)
        }
        guard let samples else {
            // Told at once, or the writer would wait for more sound before taking more pictures.
            audio.markAsFinished()
            soundEnded = true
            return false
        }
        guard audio.append(try sampleBuffer(samples)) else { throw failure }
        samplesWritten += samples.count / 2
        return true
    }

    private func sampleBuffer(_ samples: [Float]) throws -> CMSampleBuffer {
        let block = try CMBlockBuffer(length: samples.count * MemoryLayout<Float>.size)
        try block.assureBlockMemory()
        try samples.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: sound, sampleCount: samples.count / 2,
            presentationTimeStamp: CMTime(value: CMTimeValue(samplesWritten), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        return buffer
    }
}

/// Whether two locations lead to one file on disk, whatever they are called and through whatever links.
private func isSameFile(_ first: URL, _ second: URL) -> Bool {
    func identity(_ url: URL) -> (any NSObjectProtocol)? {
        // Made afresh, as a URL remembers what it was last told about its file.
        let url = URL(filePath: url.resolvingSymlinksInPath().path)
        return try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }
    guard let first = identity(first), let second = identity(second) else { return false }
    return first.isEqual(second)
}
