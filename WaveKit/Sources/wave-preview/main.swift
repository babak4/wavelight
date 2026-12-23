// wave-preview <song> <out.mp4>: a plain video of what the analysis hears, with the song.

import CoreGraphics
import CoreVideo
import Foundation
import WaveAnalysis
import WaveCore
import WavePlayers

private let size = VideoSize.preview
private let tail = 3.0
/// Seconds each mark takes to fade away.
private let noteFade = 1.0, kickFade = 0.25, hitFade = 0.3
/// Notes less clear than this are what the picture leaves out by default.
private let leastClarity: Float = 0.5
/// The notes at the far left and the far right.
private let lowestPitch = 28.0, highestPitch = 96.0

private func colour(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

/// The events still showing at `time`, each with its number and how much of it is left, from 1 down to 0.
private func showing<Event>(_ events: [Event], at time: Double, for seconds: Double,
                            when: (Event) -> Double) -> [(event: Event, number: Int, left: Double)] {
    events.enumerated().compactMap { number, event in
        let age = time - when(event)
        return age >= 0 && age < seconds ? (event, number, 1 - age / seconds) : nil
    }
}

/// One frame: a grey flash for kicks, small dots along the top for other hits, a line for the pads that
/// rises as they grow, and a circle for each note, low ones red on the left, high ones blue on the right.
private func draw(_ score: Score, at time: Double, in context: CGContext) {
    let width = Double(context.width), height = Double(context.height)

    let flash = showing(score.kicks, at: time, for: kickFade, when: \.time)
        .map { Double($0.event.strength) * $0.left }.max() ?? 0
    let grey = 0.04 + 0.45 * flash
    context.setFillColor(colour(grey, grey, grey))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // The score holds its last pad beyond the end of the song, where there is nothing to hear.
    let level = time < score.duration ? Double(score.pad(at: time).level) : 0
    if level > 0 {
        context.setFillColor(colour(0.6, 0.45, 0.85))
        context.fill(CGRect(x: 0, y: height * (0.04 + 0.2 * level), width: width, height: 6))
    }

    for (hit, number, left) in showing(score.hits, at: time, for: hitFade, when: \.time) {
        let radius = 4 + 8 * Double(hit.strength)
        // Neighbouring hits are spread apart, so that each can be seen.
        let x = width * (0.05 + 0.9 * (Double(number) * 0.618).truncatingRemainder(dividingBy: 1))
        context.setFillColor(colour(0.9, 0.9, 0.9, left))
        context.fillEllipse(in: CGRect(x: x - radius, y: height * 0.92 - radius,
                                       width: 2 * radius, height: 2 * radius))
    }

    let notes = score.notes.filter { $0.clarity >= leastClarity }
    for (note, number, left) in showing(notes, at: time, for: noteFade, when: \.time) {
        let place = min(max((note.pitch - lowestPitch) / (highestPitch - lowestPitch), 0), 1)
        let fill = place < 0.5
            ? colour(1, 0.15 + 1.2 * place, 0.05, left)
            : colour(0.6 - 0.6 * place, 1.6 * place - 0.6, 1, left)
        let radius = 10 + 60 * Double(note.strength)
        // Successive notes take turns at five heights, so that a repeated one does not hide the last.
        let x = width * (0.08 + 0.84 * place), y = height * (0.4 + 0.09 * Double(number % 5))
        context.setFillColor(fill)
        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }
}

private func frame(_ score: Score, at time: Double, from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
    guard let buffer = made else { throw CocoaError(.fileWriteUnknown) }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: size.width, height: size.height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    draw(score, at: time, in: context)
    return buffer
}

private func preview(of songURL: URL, to out: URL) async throws {
    let song = try await SongFile(url: songURL)
    print("Analysing \(song.title) (\(String(format: "%.1f", song.duration)) s)...")
    let score = try await SongAnalyser().analyse(song) { _ in }

    let clear = score.notes.count { $0.clarity >= leastClarity }
    let padSeconds = Double(score.pads.count { $0.level > 0 }) / 10
    print("Notes: \(clear) shown, \(score.notes.count - clear) too unclear to show")
    print("Kicks: \(score.kicks.count)")
    print("Other hits: \(score.hits.count)")
    print("Pads: sounding for \(String(format: "%.1f", padSeconds)) s")

    var made: CVPixelBufferPool?
    CVPixelBufferPoolCreate(nil, nil, [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey: size.width, kCVPixelBufferHeightKey: size.height,
    ] as CFDictionary, &made)
    guard let pool = made else { throw CocoaError(.fileWriteUnknown) }

    let writer = try VideoWriter(to: out, size: size, song: songURL, tail: tail)
    defer { writer.cancel() }
    for number in 0..<Int(((song.duration + tail) * 60).rounded(.up)) {
        try await writer.append(frame(score, at: Double(number) / 60, from: pool), frame: number)
    }
    try await writer.finish()
    print("Wrote \(out.path)")
}

private func complain(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

let arguments = CommandLine.arguments
if arguments.count != 3 {
    complain("usage: wave-preview <song> <out.mp4>")
    exit(2)
}
do {
    try await preview(of: URL(filePath: arguments[1]), to: URL(filePath: arguments[2]))
} catch {
    complain("wave-preview: \(error)")
    exit(1)
}
