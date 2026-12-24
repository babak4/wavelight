import CoreText
import Foundation
import Metal

/// The fonts that come with the app, for all the lettering.
public enum SceneFonts {
    /// The one to start with first.
    private static let fonts = [
        (name: "Jost-Light", displayName: "Jost", file: "Jost"),
        (name: "Michroma-Regular", displayName: "Michroma", file: "Michroma-Regular"),
        (name: "CormorantGaramond-Regular", displayName: "Cormorant Garamond", file: "CormorantGaramond"),
        (name: "PoiretOne-Regular", displayName: "Poiret One", file: "PoiretOne-Regular"),
    ]

    /// Their names, as kept in `SceneSettings.fontName`, with the one to start with first.
    public static let bundled = fonts.map(\.name)

    /// What to call a font in a list: a bundled font by its family, any other as it is named.
    public static func displayName(of font: String) -> String {
        fonts.first { $0.name == font }?.displayName ?? font
    }

    /// Makes the bundled fonts known to this process, so that they can be used by name. Once is enough, and
    /// more does no harm.
    public static func register() {
        _ = registration
    }

    private static let registration: Void = {
        // A font that is already installed fails to register, and the installed one serves.
        for url in fonts.compactMap({ url(of: $0.file) }) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    private static func url(of file: String) -> URL? {
        Bundle.module.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts")
    }

    /// The font with a PostScript name, bundled or installed, or Jost Light if there is none.
    static func font(named name: String, size: CGFloat) -> CTFont {
        register()
        // Jost Light is one weight of a variable font, which has no font of that name.
        if name != fonts[0].name {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            // For a name it does not know, CoreText gives another font instead.
            if CTFontCopyPostScriptName(font) as String == name { return font }
        }
        guard let jostLight else { return CTFontCreateWithName("Jost-Regular" as CFString, size, nil) }
        return CTFontCreateWithFontDescriptor(jostLight, size, nil)
    }

    /// Read from the file itself, as an installed Jost may be another version or not variable. A descriptor
    /// never changes, and Core Text's may be used from any thread.
    private nonisolated(unsafe) static let jostLight: CTFontDescriptor? = {
        guard let file = url(of: fonts[0].file), let data = try? Data(contentsOf: file),
              let jost = CTFontManagerCreateFontDescriptorFromData(data as CFData)
        else { return nil }
        let weightAxis = 0x7767_6874 as CFNumber // "wght"
        return CTFontDescriptorCreateCopyWithVariation(jost, weightAxis, 300)
    }()
}

// MARK: - Drawing

/// The space after each letter, as a share of the font's size. There is none in scripts whose letters join, as
/// space would break them apart.
func letterSpacing(for text: String) -> CGFloat {
    let joined = "[\\p{Arabic}\\p{Syriac}\\p{Nko}\\p{Mongolian}\\p{Adlam}\\p{Hanifi_Rohingya}"
        + "\\p{Devanagari}\\p{Bengali}\\p{Gurmukhi}]"
    return text.range(of: joined, options: .regularExpression) == nil ? 0.12 : 0
}

/// A line of text in white on black, centred in a box 8 times as wide as it is high, with mip levels. It is
/// nil for blank text, and if the Mac cannot make the texture.
///
/// The proportions are the mockup's: the letters are 170/256 of the height of the box, or smaller so that a
/// long or tall line fits.
func textTexture(_ text: String, font: String, device: MTLDevice) -> MTLTexture? {
    try? makeTextTexture(text, font: font, device: device) { device.makeCommandQueue()?.makeCommandBuffer() }?.texture
}

/// As `textTexture`, but nil only for blank text: it throws if the Mac cannot make the texture. With the texture
/// comes how much smaller the letters had to be made for the line's length, at most 1, and the width of their ink
/// as a share of the texture's.
/// - Parameter makeBuffer: Gives the command buffer in which the GPU makes the mip levels.
func makeTextTexture(
    _ text: String, font: String, device: MTLDevice, makeBuffer: () -> MTLCommandBuffer?
) throws -> (texture: MTLTexture, shrink: Float, inkWidth: Float)? {
    // Sharp on a 4K picture.
    let width = 4096, height = 512
    let line = text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !line.isEmpty else { return nil }
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { throw SceneError.noTexture }
    // So that letters are the same shape wherever they fall.
    context.setShouldSmoothFonts(false)
    context.setShouldSubpixelPositionFonts(true)
    context.setShouldSubpixelQuantizeFonts(false)
    context.setFillColor(gray: 1, alpha: 1)
    let (shrink, inkWidth) = drawLine(line, font: font, in: context)

    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .r8Unorm, width: width, height: height, mipmapped: true
    )
    descriptor.storageMode = .shared
    guard let pixels = context.data, let texture = device.makeTexture(descriptor: descriptor) else {
        throw SceneError.noTexture
    }
    guard let buffer = makeBuffer() else { throw SceneError.noCommandBuffer }
    guard let blit = buffer.makeBlitCommandEncoder() else { throw SceneError.noEncoder }
    texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width)
    blit.generateMipmaps(for: texture)
    blit.endEncoding()
    buffer.commit()
    buffer.waitUntilCompleted()
    if let error = buffer.error { throw error }
    return (texture, Float(shrink), Float(inkWidth / CGFloat(width)))
}

/// Draws a line of text in the middle of the context, as large as the mockup has it or as fits. It returns how
/// much smaller the letters are than they would be were there no end to the context's width, at most 1, and how wide
/// their ink is.
private func drawLine(
    _ text: String, font: String, in context: CGContext
) -> (shrink: CGFloat, inkWidth: CGFloat) {
    let width = CGFloat(context.width), height = CGFloat(context.height)
    // Kept clear at the sides, as in the mockup, and above and below, where there is also the glow to leave
    // room for.
    let margin = CGSize(width: width * 54 / 2048, height: height * 0.07)
    let room = CGSize(width: width - 2 * margin.width, height: height - 2 * margin.height)
    let spacing = letterSpacing(for: text)

    let asked = height * 170 / 256
    var size = asked
    while true {
        let face = SceneFonts.font(named: font, size: size)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: face,
            kCTTrackingAttributeName: spacing * size,
            kCTForegroundColorFromContextAttributeName: true,
        ]
        let line = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
        )
        context.textPosition = .zero
        // Where there is ink, from the start of the baseline.
        let ink = CTLineGetImageBounds(line, context)
        // Without the space after the last letter, which would put the text off centre.
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil) - spacing * size

        let fit = min(room.width / max(advance, ink.width), room.height / ink.height)
        // A little smaller than asked, as sizes do not scale exactly. The floor, far too small to read, is
        // there so that this cannot go on for ever.
        if fit < 1, size > 1 {
            size = max(size * fit * 0.99, 1)
            continue
        }

        // Where the mockup has it: the middle of the font's height a little below the middle of the box.
        let ascent = CTFontGetAscent(face), descent = CTFontGetDescent(face)
        let baseline = height * (1 - 132.0 / 256) - (ascent - descent) / (ascent + descent) * size / 2
        // Moved if need be to keep accents, descenders and tall scripts inside.
        context.textPosition = CGPoint(
            x: min(max((width - advance) / 2, margin.width - ink.minX), width - margin.width - ink.maxX),
            y: min(max(baseline, margin.height - ink.minY), height - margin.height - ink.maxY)
        )
        CTLineDraw(line, context)
        // The largest that fits from top to bottom, which a tall script makes less than asked for.
        return (min(size / min(asked, size * room.height / ink.height), 1), ink.width)
    }
}

/// A line of text as a texture, drawn again only when the text or font changes, or after drawing it failed.
struct TextLine {
    /// What `texture` shows, or nil until something has been drawn without failing.
    private var drawn: (text: String, font: String)?
    private(set) var texture: MTLTexture?
    /// How much smaller the letters in `texture` are for the text's length, at most 1.
    private(set) var shrink: Float = 1
    /// The width of the ink in `texture`, as a share of its box; 0 for no text.
    private(set) var inkWidth: Float = 0

    mutating func set(
        _ text: String, font: String, device: MTLDevice, makeBuffer: () -> MTLCommandBuffer?
    ) throws {
        if let drawn, drawn == (text, font) { return }
        // So that after a failure no earlier text is left showing.
        (drawn, texture, shrink, inkWidth) = (nil, nil, 1, 0)
        if let made = try makeTextTexture(text, font: font, device: device, makeBuffer: makeBuffer) {
            (texture, shrink, inkWidth) = made
        }
        drawn = (text, font)
    }
}
