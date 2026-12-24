import Foundation
import WaveAnalysis
import WaveCore

/// What the app says, and the name it suggests for a video.
extension AppModel {
    static let openWhileExporting =
        "Wavelight is exporting a video. Open the song again when it has finished, or cancel the export."
    static let noSongToExport = "There is no song to export yet. Open one first."
    static let stillListening = "Wavelight is still listening to the song. Export it when it is ready."
    static let alreadyExporting = "Wavelight is already exporting a video. Wait for it to finish, or cancel it."
    static let songChanged =
        "Another song was opened while you were choosing where to save, so nothing was exported. "
            + "Choose Export again to make a video of this one."
    static let pictureTrouble = "The picture could not be drawn properly. Closing other apps may help."

    /// The song's file has changed, and is being read again.
    static func listeningAgain(beforeExport: Bool) -> String {
        "The song file has changed since it was opened, so Wavelight is listening to it again."
            + (beforeExport ? " Nothing was exported: choose Export when it has finished." : "")
    }

    static func listenedAgain(beforeExport: Bool) -> String {
        "The song file had changed, so Wavelight has listened to it again. Your settings and title are kept."
            + (beforeExport ? " Nothing was exported: choose Export again." : "")
    }

    static func songGone(_ url: URL) -> String {
        "“\(url.lastPathComponent)” is no longer where it was opened from. Put it back, or open the song again."
    }

    static func cannotOpen(_ url: URL) -> String {
        "Wavelight cannot open “\(url.lastPathComponent)”. It opens MP3, WAV, AIFF and M4A files."
    }

    /// What happened and what to do about it, for the user to read.
    public static func message(for error: any Error) -> String {
        switch error {
        case SongError.unreadable:
            "This file could not be read. It may be damaged or missing, so try another copy of the song. "
                + "Wavelight opens MP3, WAV, AIFF and M4A files."
        case SongError.protected:
            "This song is copy-protected, so Wavelight cannot read it. Open a copy without protection."
        case SongError.silent:
            "This song is silent, so there is nothing to show. Check that you chose the right file."
        case SongError.tooShort:
            "This song is shorter than one second. Open a longer one."
        case ExportError.notEnoughSpace(let needed):
            "There is not enough room on the disk for the video, which needs about "
                + "\(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)). "
                + "Free some space, or save it to another disk."
        case ExportError.failed(let reason):
            "\(reason) Try exporting again, or save the video somewhere else."
        default:
            "Something went wrong with this song. Try opening it again."
        }
    }

    /// What to say before an export about the names the video is to carry but cannot, being empty; nil if none is.
    public static func missingNames(in settings: SceneSettings) -> String? {
        // As the picture takes them: only spaces is empty, and so is an address with nothing left to show.
        let shown = Credits(settings)
        let names = [("song title", shown.title), ("artist name", shown.artist), ("SoundCloud address", shown.link)]
        let empty = names.filter(\.1.isEmpty).map(\.0)
        guard let last = empty.last else { return nil }
        let isOne = empty.count == 1
        let list = isOne ? last : empty.dropLast().joined(separator: ", ") + " and " + last
        return "The \(list) \(isOne ? "is" : "are") empty, so the video will not show \(isOne ? "it" : "them")."
    }

    /// A share of the whole, from 0 to 1, as VoiceOver is to say it.
    public static func perCent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded())) per cent"
    }

    /// A number of waves, as VoiceOver is to say it.
    public static func waves(_ count: Int) -> String {
        "\(count) wave\(count == 1 ? "" : "s")"
    }

    /// The name to suggest for the video of a song.
    public static func videoName(for title: String) -> String {
        let kept = title.unicodeScalars.map { scalar in
            scalar == "/" || scalar == ":" || scalar.properties.generalCategory == .control ? " " : String(scalar)
        }.joined()
        // A leading dot would hide the file.
        var name = String(kept.trimmingCharacters(in: .whitespaces).drop { $0 == "." || $0 == " " })
        // Names may have 255 bytes, and the system wants some of those while saving.
        while name.utf8.count > 200 { name.removeLast() }
        return (name.isEmpty ? "Untitled" : name) + ".mp4"
    }

    /// Nil until there is enough to go on.
    static func timeLeft(after elapsed: Double, at done: Double) -> String? {
        guard elapsed >= 2, done > 0 else { return nil }
        let seconds = elapsed * (1 - done) / done
        if seconds < 10 { return "A few seconds left" }
        if seconds < 55 { return "About \(Int((seconds / 5).rounded()) * 5) seconds left" }
        let minutes = Int((seconds / 60).rounded())
        func count(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s")" }
        if minutes < 60 { return "About \(count(minutes, "minute")) left" }
        return "About \(count(minutes / 60, "hour")) \(count(minutes % 60, "minute")) left"
    }
}
