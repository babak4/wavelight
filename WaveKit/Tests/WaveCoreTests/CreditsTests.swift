import Testing
@testable import WaveCore

@Test(arguments: [
    ("https://soundcloud.com/night-ferry", "soundcloud.com/night-ferry"),
    ("http://www.soundcloud.com/night-ferry/", "soundcloud.com/night-ferry"),
    (" soundcloud.com/night-ferry?si=abc&utm_source=x ", "soundcloud.com/night-ferry"),
    ("HTTPS://SoundCloud.com/night-ferry", "SoundCloud.com/night-ferry"),
    ("", ""),
    ("  ", ""),
    ("https://", ""),
])
func linksAreShownShort(typed: String, shown: String) {
    #expect(Credits(SceneSettings(link: typed)).link == shown)
}

@Test func creditsAreTrimmed() {
    let credits = Credits(SceneSettings(title: " Slow Meridian ", artist: "\tNight Ferry\n", album: "  Crossings "))

    #expect(credits.title == "Slow Meridian" && credits.artist == "Night Ferry" && credits.album == "Crossings")
}

/// Any one of the four is enough to be worth showing.
@Test func creditsMayBeEmpty() {
    #expect(Credits(SceneSettings()).isEmpty)
    #expect(Credits(SceneSettings(title: " ", artist: "\n", album: "  ", link: "https://")).isEmpty)
    for one in [SceneSettings(title: "A"), SceneSettings(artist: "A"), SceneSettings(album: "A"),
                SceneSettings(link: "a.com")] {
        #expect(!Credits(one).isEmpty)
    }
}
