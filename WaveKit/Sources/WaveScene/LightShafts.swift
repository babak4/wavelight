import Metal

/// The light that streams out from behind the artist name and address, as a texture laid out about them.
struct LightShafts {
    /// What `texture` was last set from, or nil after a failure.
    private var drawn: [String]?
    private(set) var texture: MTLTexture?

    /// Draws them again only when something has changed. Nothing to light gives no texture.
    /// - Parameters:
    ///   - key: What the lettering was made from.
    ///   - draw: Draws the shafts of lettering laid out in this way.
    mutating func set(
        name: TextLine, address: TextLine, key: [String], using draw: (ArtistLayout) throws -> MTLTexture
    ) throws {
        // Lettering that failed to draw may be there the next time, for the same text.
        let key = key + [name, address].map { $0.texture == nil ? "missing" : "there" }
        if drawn == key { return }
        // So that after a failure no earlier light is left showing.
        (drawn, texture) = (nil, nil)
        let layout = ArtistLayout(name: name, address: address)
        if layout.ink > 0 { texture = try draw(layout) }
        drawn = key
    }
}
