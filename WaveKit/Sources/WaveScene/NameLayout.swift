import simd

/// Where lettering goes. Widths are of the text's 8:1 box, as shares of the picture's.
enum NameLayout {
    static let mostWidth: Float = 0.7
    /// The font size as a share of the width of the box, unless the letters are shrunk.
    static let letters: Float = 340 / 4096
    /// How much of the width is kept clear at each side.
    private static let margin: Float = 0.1

    /// How wide to draw a line of text for its letters to be of a size, or less if its ink would be too wide.
    /// - Parameter size: The font size as a share of the picture's width.
    static func boxWidth(size: Float, of line: TextLine) -> Float {
        min(size / letters / line.shrink, mostWidth / line.inkWidth)
    }

    /// `centre`, moved so that ink `width` wide stays within 0.1...0.9.
    static func kept(_ centre: Float, width: Float) -> Float {
        min(max(centre, margin + width / 2), 1 - margin - width / 2)
    }
}

/// How the artist name and the address beneath it are laid out in the sky, about the place where they show. This
/// matches the structure of the same name in Scene.metal.
struct ArtistLayout {
    /// How far the shafts of light go from their source, each way.
    let shaftReach: SIMD2<Float>
    /// Of each one's box: the height of its middle above the place, and its width.
    let name, address: SIMD2<Float>
    /// The width of the ink of each. It is 0 for one with nothing to show.
    let nameInk, addressInk: Float
    /// The font size of the address, as a share of the picture's height.
    let addressHeight: Float

    /// How far above the place the light comes from: `shaftSource` in Scene.metal.
    private static let sourceHeight: Float = 0.01

    init(name: TextLine, address: TextLine) {
        let nameWidth = NameLayout.boxWidth(size: 0.060, of: name)
        let addressWidth = NameLayout.boxWidth(size: 0.023, of: address)
        nameInk = nameWidth * name.inkWidth
        addressInk = addressWidth * address.inkWidth
        // The picture is 16:9.
        addressHeight = addressWidth * NameLayout.letters * address.shrink * 16 / 9
        // One on its own has the place to itself.
        let areBoth = nameInk > 0 && addressInk > 0
        self.name = SIMD2(areBoth ? 0.028 : 0, nameWidth)
        self.address = SIMD2(areBoth ? -0.060 : 0, addressWidth)

        let heights = [(self.name, nameInk), (self.address, addressInk)].map { box, ink in
            // A box is an eighth as high as it is wide, and the picture 9/16.
            ink > 0 ? abs(box.x - Self.sourceHeight) + box.y * 2 / 9 / 2 : 0
        }
        shaftReach = SIMD2(max(nameInk, addressInk) / 2, heights.max()!) * 2.25
    }

    /// The width of the wider of the two.
    var ink: Float { max(nameInk, addressInk) }
}
