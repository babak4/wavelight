# Wavelight: product design

Date: 2026-12-22. Status: approved.
Sections 5, 7 and 10 are changed by `2026-12-23-live-waveform-and-note-columns-design.md`.
`2026-12-23-blown-waves-and-credits-design.md` changes the video's length, settings and lettering, and wins.

Points marked **[call]** were decided by the designer, not by the owner. Everything else came from the owner or was approved by them in a mockup.

## 1. Intent

The owner composes electronic music in the tradition of Tangerine Dream, Klaus Schulze and Sync24: rhythmic but not dance music, and full of fine sonic detail. They want to publish it on YouTube and refuse to do so over a still image. They have nothing today that produces visuals matching the sound.

Wavelight is a Mac app that loads a finished song, shows an abstract picture that moves with it, and exports that picture as an HD video ready to upload.

**Success:** the owner loads one of their own finished mixes, watches it, feels the picture belongs to the music, exports it, and is happy to publish the result.

## 2. Goals

- Load an MP3 or WAV and play it with live visuals.
- Export an HD video with the song as its soundtrack: smooth, in sync, vibrant.
- Visuals follow the frequency and loudness of the sound.
- The picture conveys the passage of time: each sound's shape lingers briefly, then gives way to newer ones.
- Show the song title and artist name as part of the scene.

## 3. Non-goals for this version

- Separate track files (stems) or MIDI. The owner wants the finished mix only for now.
- Live input from a microphone, instrument or other apps. "Live play" means playing the loaded file. **[call]**
- Uploading to YouTube, more scenes, colour-theme editing, saved project files, batch export. **[call]**
- Windows, Linux, Intel Macs or the App Store. **[call]**

## 4. Anti-goals

It has failed, even if it works technically, if:

- the picture feels generic, as if any song would produce it;
- drops or lightning are visibly early or late;
- the exported video stutters, or differs from what was watched;
- the bass drum or the text overpowers the ink;
- anything looks like a recognisable object, beyond water, waves, clouds and light.

## 5. The picture: "Night sea"

The visual reference is `reference/night-sea-mockup.html` (open it in a browser and press Play). The owner approved its composition, placement and appearance. The app must match its character; where this text and the mockup disagree about appearance, the mockup wins. The mockup plays a built-in note list, so it says nothing about how to analyse real audio.

~~~
 +--------------------------------------------------------+
 |   navy night sky, clouds                               |
 |          (bass drum: soft glow behind the clouds)      |
 |                                                        |
 |        S l o w   M e r i d i a n   <- title, moving    |
 | ~~~~~~~~/\~~~~~~~~pad waveform~~~~~~/\~~~~~~~~~~~~~~~~ |
 |======================= horizon ========================|
 |  ~ ~ ~ reflection ~   Artist Name   ~ reflection ~ ~   |
 |      (o)                                      (o)      |
 |            ((O))              (O)                      |
 |  low notes: amber, red   ...   high notes: blue, cyan  |
 +--------------------------------------------------------+
~~~

| In the music | In the picture |
|---|---|
| A note | An ink drop on the water that blooms, swirls and fades, with a faint ripple ring |
| Pitch | Left (low) to right (high), and colour: amber, red, magenta, violet, blue, cyan |
| Loudness of a note | Size and brightness of the drop **[call]** |
| Pads and sustained sound | Glowing waveforms along the horizon, reflected in the water. Height follows the pad's loudness; shape follows its strongest pitches |
| Bass drum | Lightning behind the clouds: visible, subtle, never a full-screen flash |
| Other drums and noise (snare, hats) | Small pale ripples with no ink **[call]** |
| Overall loudness | Gentle change in the brightness of sky and water, so quiet and full passages feel different across a long piece **[call]** |

**Waveform speed.** The pad line is a slowed-down waveform. At true speed it would only flicker.

**Linger.** A drop fades to about 10% in 1.0 s by default. The user can set 0.3 to 4 s.

**Distance.** How far away a drop lands is varied by a repeatable pseudo-random sequence, so the same song always gives the same picture.

**Crowding.** At most about 12 new drops per second; when there are more, the strongest win. **[call]**

**Flash safety.** Lightning must never exceed three noticeable flashes in any second. Faster bass drums merge into a sustained glow. **[call]**

### Song title
- Travels right to left along the pad waveform, each letter lifted by the wave beneath it, reflected in the water. One crossing takes about 14 s.
- Crosses near the start (from about 3 s) and again near the end (finishing about 5 s before the music ends). Songs under 60 s get only the first crossing. **[call]**
- If there are no pads at that moment, it travels along a calm line.

### Artist name
- A faint watermark on the water, centred, just below the horizon, moving slightly with the ripples.
- The wave's reflection dims behind it. It fades out while the title crosses and then returns.
- Adjustable strength; default as in the mockup (0.5).

### Lettering
- Title and artist share one font. Default: **Jost Light**. The user can change it.
- The picker offers the four fonts from the mockup (Jost, Michroma, Cormorant Garamond, Poiret One), bundled under their open licences, plus any font installed on the Mac. **[call]**
- Long names shrink to fit. An empty field shows nothing.

## 6. The app

One window, mostly picture. **[call]**

~~~
 +----------------------------------------------+-----------+
 |                                              | Song      |
 |                                              | Artist    |
 |              the picture (16:9)              | Font      |
 |                                              | Name      |
 |                                              |  strength |
 |                                              | Ink       |
 |                                              |  lingers  |
 |                                              | Note      |
 |                                              |  detail   |
 +----------------------------------------------+           |
 |  Play   ----o---------------  1:12 / 8:40  v | [Export]  |
 +----------------------------------------------+-----------+
~~~

1. **Open:** drop a file on the window or choose File > Open. MP3 and WAV are required; AIFF and M4A are accepted too. **[call]**
2. **Analyse:** the app reads the whole song before playing, showing progress. The title is filled in from the file's tags, or else the file name.
3. **Watch:** play, pause, scrub, volume, full screen (controls hide). Changes to settings show immediately.
4. **Export:** choose 1080p or 4K and where to save. Progress and time remaining are shown, and it can be cancelled.

**Note detail** sets how readily sounds become drops: low shows only clear notes, high shows more. It exists because no single setting suits every mix. **[call]**

The artist name, font and slider positions are remembered between launches. The song title belongs to the song. **[call]**

**Problems the app must handle plainly:** an unreadable or protected file; a silent file; not enough disk space; export cancelled or failed (the partial file is removed); the Mac going to sleep (prevented during export).

## 7. How it works

Three parts with clear boundaries:

1. **Analysis:** song file in, *score* out. The score is a list of timed events (note: time, pitch, strength; bass drum: time, strength; other hit: time, strength) plus continuous curves (pad loudness, the pad's strongest pitches, overall loudness). It has no knowledge of graphics.
2. **Scene:** score, settings and a time in; one frame out. It has no knowledge of audio files or windows.
3. **Players:** live playback and export. Both drive the same scene with the same score.

Because the whole file is analysed first, nothing has to react after the fact, so there is no reaction delay.

**Keeping live and export identical.** The ink is a fluid simulation, so each frame depends on the ones before. It advances in fixed steps of 1/60 s of *song time*, with all randomness derived from the score. Its grid is independent of output size, so 1080p, 4K and the window show the same shapes. If live playback falls behind, it skips drawing, never simulation steps. After a scrub, the simulation runs silently through the preceding few seconds so the picture is right when it appears.

**Sync.** Live playback follows the audio clock and compensates for output delay, including Bluetooth. In export, frame *n* shows song time *n*/60 s.

**Analysing a finished mix** is the main risk. Expected approach: split sustained from percussive sound; find onsets per pitch in the sustained part for notes; find low-frequency percussive onsets for the bass drum; treat long-held energy as pads. Short plucked sequencer notes can look percussive, so the split alone must not decide what is a drum.

The rules, in order: **[call]**

- Anything with a clear pitch is a drop, however short or low. A pulsing bass sequence makes amber and red drops, never lightning.
- Only a low hit without a steady pitch, such as a bass drum, makes lightning. Telling a kick from a bass note is therefore a required, tested part of the analysis.
- Delay echoes make smaller, fainter drops because they are quieter. They must never crowd out new notes when the 12-per-second limit applies.

Levels adapt to each song, while keeping its own quiet-to-loud range. Perfect transcription is not the goal: the prominent notes should be right, and wrong drops should be rare.

### Export format **[call]**
- 60 frames per second, MP4, standard HD colour (Rec. 709).
- 1080p (default): H.264, about 20 Mbit/s. 4K: HEVC, about 60 Mbit/s. Audio: AAC, 48 kHz stereo, 320 kbit/s or better.
- A 3-second tail after the music lets the last ink fade to dark.
- Fine grain is added to the navy gradients to prevent visible banding after YouTube recompresses them. Shapes stay bold rather than finely detailed for the same reason.

## 8. Constraints

- Native Mac app in Swift, with Metal for graphics and Apple's AVFoundation for audio and video. macOS 15 or later, Apple silicon. **[call on versions]**
- Everything runs on the Mac. No network access or accounts.
- Personal, local build; no store distribution.
- Targets on the owner's M3: 60 fps live at 1080p; 1080p export at least as fast as real time; a 5-minute song analysed in under 15 s; pieces of 60 minutes supported without memory growing with length during export. **[call]**

## 9. Approaches considered

| Approach | Trade-off |
|---|---|
| **Native Mac app (chosen by the owner)** | Most dependable export and best for long pieces; the mockup's graphics must be translated |
| Browser page | Reuses the mockup directly, but encoding and saving long videos varies between browsers |
| Browser version packaged as an app (Electron) | Reuses the mockup with reliable export, but is large and needs a bundled encoder |

## 10. Checking it

- **Analysis:** generated songs with known notes, drums and pads; compare what was found with what was played. At least 90% of clear notes and bass drums found, within 30 ms, on these songs. **[call]**
- **Sync:** export a song of clicks at known times; the matching light or drop must appear within one frame.
- **Same picture:** the same song and settings give the same frames in live and export at chosen moments.
- **Flash safety:** a fast bass-drum test never exceeds the limit.
- **Long pieces:** export 60 minutes without failure.
- **The real test:** the owner watches at least one of their own finished mixes, live and exported. This needs a real mix from them early on.
- **Kick against bass:** a generated song with a bass drum over a fast bass sequence and delay echoes; the sequence must not set off lightning.

## 11. Order of work

Prove the riskiest part first: analyse one of the owner's real mixes and show the result as plain drops and flashes in time with the song, before building the finished graphics. Stop there for the owner's verdict. If no real mix is available yet, this stage still accepts any file, and the stop waits until there is one. Then the scene, live playback, titles and settings, and export.

## 12. Left to the builder

Analysis algorithms and tuning, shader structure, simulation resolution, module layout, exact control styling, progress presentation, and exact encoder settings within section 7.
