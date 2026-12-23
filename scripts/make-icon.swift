// Draws the app icon: the night sea at its simplest, with a horizon, one line of sound and one drop.
// swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

func colour(_ red: Int, _ green: Int, _ blue: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
}

/// Draws on a square of 1024, with y going up.
func draw(in context: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func gradient(_ colours: [CGColor], _ places: [CGFloat]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colours as CFArray, locations: places)!
    }
    // The shape of a Mac icon.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.clip()

    let horizon: CGFloat = 560
    // Sky above the horizon, water below.
    context.drawLinearGradient(
        gradient([colour(32, 48, 112), colour(10, 17, 48)], [0, 1]),
        start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: tile.maxY), options: [])
    context.saveGState()
    context.clip(to: CGRect(x: 0, y: 0, width: 1024, height: horizon))
    context.drawLinearGradient(
        gradient([colour(18, 30, 78), colour(4, 7, 22)], [0, 1]),
        start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: tile.minY), options: [.drawsBeforeStartLocation])

    // The drop: ink blooming on the water, flattened by the distance, with one ripple.
    context.saveGState()
    context.translateBy(x: 512, y: 320)
    context.scaleBy(x: 1, y: 0.55)
    context.drawRadialGradient(
        gradient([colour(255, 196, 120), colour(255, 40, 110, 0.9), colour(150, 40, 255, 0.5), colour(90, 40, 255, 0)],
                 [0, 0.3, 0.65, 1]),
        startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 190, options: [])
    context.setStrokeColor(colour(190, 205, 255, 0.55))
    context.setLineWidth(9)
    context.strokeEllipse(in: CGRect(x: -250, y: -250, width: 500, height: 500))
    context.restoreGState()
    context.restoreGState()

    // The horizon.
    context.setFillColor(colour(120, 145, 235, 0.55))
    context.fill(CGRect(x: tile.minX, y: horizon - 3, width: tile.width, height: 6))

    // The line of sound, quietest at the edges.
    let line = CGMutablePath()
    for step in 0...400 {
        let x = CGFloat(step) / 400
        let swell = pow(sin(.pi * x), 1.4)
        let wave = sin(x * 2 * .pi * 3) + 0.6 * sin(x * 2 * .pi * 4.5 + 1)
        let point = CGPoint(x: tile.minX + tile.width * x, y: horizon + 70 + 62 * swell * wave)
        if step == 0 { line.move(to: point) } else { line.addLine(to: point) }
    }
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(11)
    context.setStrokeColor(colour(110, 235, 245))
    // The glow. A shadow's blur is in pixels, whatever the scale.
    context.setShadow(offset: .zero, blur: 40 * context.ctm.a, color: colour(110, 235, 245, 0.9))
    context.addPath(line)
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
        draw(in: context)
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
