import Foundation

/// What is shown as the picture ends: what the song is, and where to hear it. An empty one is not shown.
public struct Credits: Equatable, Sendable {
    public let title, artist, album, link: String

    public init(_ settings: SceneSettings) {
        title = Self.trimmed(settings.title)
        artist = Self.trimmed(settings.artist)
        album = Self.trimmed(settings.album)
        link = Self.shown(Self.trimmed(settings.link))
    }

    public var isEmpty: Bool { title.isEmpty && artist.isEmpty && album.isEmpty && link.isEmpty }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An address without its scheme, "www.", what follows a "?", or a closing slash: a video's cannot be clicked,
    /// only read.
    private static func shown(_ link: String) -> String {
        var address = link.prefix { $0 != "?" }
        for start in ["https://", "http://", "www."] where address.lowercased().hasPrefix(start) {
            address = address.dropFirst(start.count)
        }
        while address.hasSuffix("/") { address = address.dropLast() }
        return String(address)
    }
}
