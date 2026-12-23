@preconcurrency import AVFoundation
import WaveAnalysis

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

private let framesPerSecond = 60
private let sampleRate = 48_000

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

    /// `tail` is the seconds of silence after the song.
    public init(to destination: URL, size: VideoSize, song: URL, tail: Double) throws {
        self.destination = destination
        self.song = try SongReader(url: song, channels: 2)
        tailLeft = Int((tail * Double(sampleRate)).rounded())
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                         channels: 2, interleaved: true)
        else { throw CocoaError(.fileWriteUnknown) }
        sound = format.formatDescription

        // A folder on the destination's disk, so that the finished file can be moved there in one step.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: destination, create: true)
        temporary = folder.appending(path: destination.lastPathComponent)
        writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: size.settings)
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 320_000,
        ])
        video.expectsMediaDataInRealTime = false
        audio.expectsMediaDataInRealTime = false
        pictures = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else {
            try? FileManager.default.removeItem(at: folder)
            throw failure
        }
        writer.startSession(atSourceTime: .zero)
    }

    deinit { cancel() }

    /// Adds the picture for one frame. Frames must come in order, and the buffer must not be changed
    /// afterwards, as it is encoded later.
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
