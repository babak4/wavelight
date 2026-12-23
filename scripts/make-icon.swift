// Draws the app icon: one glowing line of sound on the night blue, with two earlier ones behind it.
// swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

func colour(_ red: Int, _ green: Int, _ blue: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
}

/// The line of sound: each peak and trough in turn, the first above the middle, as a share of the tallest.
/// Small icons have fewer of them, or they would run together.
let fullWave: [CGFloat] = [0.1, -0.2, 0.52, -0.42, 1, -0.82, 0.46, -0.66, 0.28, -0.1]
let smallWave: [CGFloat] = [0.2, -0.5, 1, -0.8, 0.55, -0.2]
let tinyWave: [CGFloat] = [0.6, -0.85, 1, -0.55]

/// A smooth line through `heights`, flat at both ends. `rise` is the height on the square of a peak of 1.
func wave(_ heights: [CGFloat], from left: CGFloat, to right: CGFloat, middle: CGFloat, rise: CGFloat) -> CGPath {
    let step = (right - left) / CGFloat(heights.count + 1)
    let points = ([0] + heights + [0]).enumerated().map { number, height in
        CGPoint(x: left + step * CGFloat(number), y: middle + rise * height)
    }
    let path = CGMutablePath()
    // The quiet ends run on to the sides of the tile.
    path.move(to: CGPoint(x: 0, y: middle))
    path.addLine(to: points[0])
    for (from, to) in zip(points, points.dropFirst()) {
        // Level at each peak and trough.
        path.addCurve(
            to: to, control1: CGPoint(x: from.x + 0.45 * step, y: from.y),
            control2: CGPoint(x: to.x - 0.45 * step, y: to.y))
    }
    path.addLine(to: CGPoint(x: 1024, y: middle))
    return path
}

/// Draws on a square of 1024, with y going up, for an image `pixels` wide.
func draw(in context: CGContext, pixels: Int) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // The shape of a Mac icon.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.clip()

    // Dark blue, a little lighter towards the top.
    let night = CGGradient(
        colorsSpace: space, colors: [colour(34, 52, 118), colour(6, 11, 36)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(
        night, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    context.setLineCap(.round)
    context.setLineJoin(.round)
    let heights = switch pixels {
    case ...16: tinyWave
    case ...32: smallWave
    default: fullWave
    }

    // Two earlier waves, higher, smaller and fainter as they are carried away. They would only muddy a small icon.
    if pixels >= 128 {
        for (middle, rise, width, alpha) in [(790, 55, 10, 0.24), (715, 100, 14, 0.4)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            context.setStrokeColor(colour(143, 166, 255, alpha))
            context.setLineWidth(width)
            context.addPath(wave(heights, from: 210, to: 760, middle: middle, rise: rise))
            context.strokePath()
        }
    }

    // The line of sound, thicker the fewer pixels there are to draw it with.
    let width: CGFloat = switch pixels {
    case ...16: 66
    case ...32: 58
    case ...64: 42
    default: 30
    }
    context.setStrokeColor(colour(110, 235, 245))
    context.setLineWidth(width)
    // The glow. A shadow's blur is in pixels, whatever the scale.
    if pixels > 16 {
        context.setShadow(offset: .zero, blur: 44 * context.ctm.a, color: colour(110, 235, 245, 0.9))
    }
    context.addPath(wave(heights, from: 150, to: 874, middle: 460, rise: 260))
    context.strokePath()
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <AppIcon.appiconset>\n".utf8))
    exit(2)
}
let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(in: context, pixels: pixels)
        let name = "icon-\(points)@\(scale)x.png"
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
        images.append("""
            { "idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": "\(name)" }
        """)
    }
}
let contents = """
{
  "images": [
\(images.joined(separator: ",\n"))
  ],
  "info": { "author": "xcode", "version": 1 }
}

"""
try contents.write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
