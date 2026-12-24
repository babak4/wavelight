# Recurring names: design

Date: 2026-12-24. Status: approved. Builds on
`2026-12-23-blown-waves-and-credits-design.md`; where they disagree, this wins, over the mockup too.

Points marked **[call]** were proposed by the designer. Everything else came from the owner or was chosen by them.

## Intent

The owner publishes their songs as a hobby and does not want others to copy a video and pass it off as their own. The
artist name, the song name and the owner's SoundCloud address should therefore keep returning through the whole song, as
part of the scene: easy to read, and placed where cropping them out would spoil the picture.

This deters people from uploading the video again. It cannot stop anyone taking only the sound.

## Goals

- **Artist name:** a dark silhouette in the sky, lit from behind by shafts of light, with the SoundCloud address smaller
  beneath it. It returns every 19 s.
- **Song name:** lies flat beneath the water, in perspective. It returns every 29 s.
- Each is fully visible for 5 s at a time.
- Each appears near the centre, at a place that varies at random within a small range.
- The light is like thunder that lasts: it comes at its own times, not with the bass drum, and does not dominate.

## The look

The approved mockups are `reference/artist-name-mockup.html` and `reference/song-name-mockup.html`. Open them in a
browser; each loops every 11 s. Lettering, light, rippling and perspective follow them. Their waves and ink are
stand-ins: the app's own stay as they are.

~~~
 +--------------------------------------------------------+
 |                   \   \  |  /   /                       |
 |                 - A r t i s t  N a m e -               |
 |                 soundcloud.com/your-name               |
 | ~~~~~~/\~~~~~~~~~~~ waves ~~~~~~~~~/\~~~~~~~~~~~~~~~~~ |
 |======================= horizon ========================|
 |            (faint reflection of the name)              |
 |      (o)          S o n g  T i t l e        (o)        |
 |            ((O))   under the water   (O)               |
 +--------------------------------------------------------+
~~~

### Both names

Sizes and places are shares of the picture's width (x, from the left) and height (y, from the bottom). **[call]** for all
the numbers, which come from the mockups.

| | Artist name | Address | Song name |
|---|---|---|---|
| Font size, share of the width | 0.060 | 0.023 | 0.066, at the middle of the line |
| Centre, x | 0.40 to 0.60 | under the name | 0.40 to 0.60 |
| Centre, y | 0.84 to 0.87 (of name and address together) | | 0.24 to 0.34 |

- They use the chosen font, as all the lettering does.
- No line is wider than 0.7 of the picture; a longer one is made smaller to fit. The place is then moved towards the
  middle as far as needed to keep all of the lettering between 0.1 and 0.9 of the width. **[call]**
- A name stays where it is while it shows. Each appearance gets a new place. **[call]**
- They do not depend on the loudness of the song, so they show as well in quiet passages. **[call]**

### Artist name and its light

- The letters are nearly black against the light. A soft glow lights the clouds around them, and shafts stream outwards
  from behind the letters, shimmering slowly.
- The light swells over 1 s, overshoots a little, as thunder does, and settles while it flickers slightly and
  irregularly. The flicker stays within 7% of its brightness. **[call]**
- It never counts as a flash, and leaves the bass drum's lightning and its limit of three a second as they are. **[call]**
- The waves pass in front. Where one crosses the address it is dimmed to about a third, so that the address can be read.
  **[call]**
- The water reflects the name and its light, as it does the rest of the sky. While the song name shows, that reflection
  fades to a tenth, as the two would cross. **[call]**
- The address is written as in the credits: no `https://`, `www.`, closing slash or what follows a `?`.
- With no address, the name shows alone. With no artist name, the address shows alone. With neither, there is no light.
  **[call]**

### Song name under the water

- Pale letters on the plane of the water, larger towards the viewer, dappled and bent by the swell.
- Ink drifts over them and tints them, but never hides them. **[call]**
- The swell never bends a letter by more than a quarter of the letters' height, whatever their size, so that long titles
  in small letters can still be read. **[call]**
- With no song name, nothing shows.

## Timing

| | Turns at | Coming | Held | Going | In all |
|---|---|---|---|---|---|
| Artist name | 29, 48, 67 s ... | 1 s | 5 s | 1.5 s | 7.5 s |
| Song name | 39, 68, 97 s ... | 1 s | 5 s | 1.5 s | 7.5 s |

- The first turns, at 29 s and 39 s, are the owner's choice. Later ones are counted from start to start, in song time,
  every 19 s and every 29 s.
- The two may show together; the owner is content with that.
- **The title's two crossings stay as they are.** They run through the same part of the sky as the artist name, so either
  name misses a turn that would overlap a crossing. The first crossing ends at 17 s, before the first turn. **[call]**
- A name misses its turn if it could not finish before the music does. **[call]**
- So near the end the artist name may be gone for up to 38 s before the music stops, and the song name for up to 48 s.
  The title crosses in that time, and the credits follow.
- Missing a turn never moves the later ones.
- The closing credits do not change.

## Removed

- The faint artist name on the water, with everything only it used: the "Name strength" slider and its setting, the
  dimming of the waves' reflection behind it, and its making way for the title. A saved strength is ignored.

## The app

- The export sheet says which of artist, song name and SoundCloud address are empty, and that the video will not carry
  them. It does not stop the export. **[call]** The rule goes in `AppModel`, the words in `Wording.swift`.
- There are no new settings.

## Non-goals

- Settings for how often, how long, how strongly or where the names show.
- Hidden watermarks, marks in the sound, or finding copies.
- The album name during the song.

## Anti-goals

- Names that look stuck on top of the picture.
- Light that reads as a flash, or that lights the whole sky.
- Letters too bent, faint or covered to read.
- Live and exported pictures that differ.

## Constraints

- Deterministic from the frame number, and right after a scrub. Places and flicker come from `SeededRandom` or from the
  frame's time. The places have a random sequence of their own, so that a song's drops and lightning stay as they were.
- Changes to the names, address and font show at once, without working the picture out again.
- Drawing stays within its limits with 10 waves and both names showing in full: 6 ms at 1080p and 20 ms at 4K. It takes
  4.0 ms and 15.7 ms now.
- Tests stay silent and give no warnings. British English.

## Approaches

| Approach | Trade-off |
|---|---|
| **Drawn in the scene, with the shafts prepared in advance (chosen by the owner)** | Little work for each frame; the shafts keep the same basic shape each time |
| Drawn in the scene, with the shafts worked out on every frame, as in the mockup | They can change freely, but cost the most, twice over with the reflection, and 4K is near its limit |
| Laid over the finished picture | Simplest, but ink could not drift over the song name, nor the water reflect the artist name |

The shafts' pattern is made once, when the artist name, address or font changes, as a texture placed relative to the
letters. Each frame moves it, brightens it and shimmers it.

## Where it goes

- `WaveCore`: when and where each name shows, and how strongly, worked out in `SceneDirector` and carried in
  `FrameState`. `TitleSchedule` keeps the crossings.
- `WaveScene`: the lettering and shafts as textures, and drawing them in the sky and under the ink in `Scene.metal`.
- `WavePlayers` and `App`: the export sheet's note, and the slider removed.
- `README.md`, `CLAUDE.md` and `docs/measurements.md` are brought up to date.

## Checking it

- First turns at 29 s and 39 s, and later ones 19 s and 29 s apart; full strength for 5 s; nothing outside a turn.
- Turns missed for a crossing and for the end of the song, without moving the others; songs of 10 s, 40 s, 60 s and 10
  minutes.
- Places stay in their ranges, differ between turns, and are the same each time for the same song. Lettering stays
  between 0.1 and 0.9 of the width, with short names and very long ones.
- Drops and lightning are the same as before this change.
- The flicker stays within its limit, and the light has one rise and one fall.
- The picture is the same in order or after a scrub, live and exported.
- Empty names and addresses in each combination; the export sheet's note.
- The drawing speed tests, with both names in full.
- New stills by eye, over bright ink and loud waves. The owner watches one of their own songs.

## Left to the builder

The exact curve of the light, the size and format of the shafts' texture, the wording of the export note, and how the
types are arranged.
