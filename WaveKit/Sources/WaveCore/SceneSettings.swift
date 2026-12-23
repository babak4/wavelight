import Foundation

/// The choices a user makes about how a song is shown.
public struct SceneSettings: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    /// The album and the SoundCloud address, for the credits.
    public var album: String
    public var link: String
    /// PostScript name of the font for the title and artist name.
    public var fontName: String
    public var artistStrength: Double
    /// How long ink lingers, 0.3...4.
    public var linger: Double
    /// How many quieter notes are shown, 0...1.
    public var noteDetail: Double
    /// The most lines of sound on the horizon at once: the current one and earlier ones, one of `waveCounts`.
    public var waveCount: Int

    public static let waveCounts = 1...10

    public init(
        title: String = "",
        artist: String = "",
        album: String = "",
        link: String = "",
        fontName: String = "Jost-Light",
        artistStrength: Double = 0.5,
        linger: Double = 1.0,
        noteDetail: Double = 0.5,
        waveCount: Int = 10
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.link = link
        self.fontName = fontName
        self.artistStrength = artistStrength
        self.linger = linger
        self.noteDetail = noteDetail
        self.waveCount = waveCount
    }
}
