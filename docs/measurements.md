# Measurements

Taken on 23 December 2026 unless another source is given.

**Since the live waveform and note columns, and the removal of pad detection,** the speed tests were run again on
23 December 2026, with other programs, not Wavelight's, busy on the processor all the while (load averages of 15 to 46
from `uptime`). The figures for analysis are from these runs. What is marked *before this change* was not measured
again: live playback and the 60-minute export. The score now keeps a copy of the song's sound, about 43 MB an hour,
which their memory figures do not include.

**Since the blown waves and credits,** the drawing and export tests were run again on 23 December 2026, one at a time,
with their limits unchanged, at load averages of 5 to 7 over the last minute. The export figures are from
these. Live playback and the 60-minute export have not been measured with either.

**Since the returning artist and song names,** only the drawing test was run again, on 24 December 2026, three times
over, on its own, at load averages of 2.2 to 2.5 over the last minute. The figures for drawing a picture are from
these runs. Live playback and the 60-minute export have not been measured with the names, nor were the step of the
simulation, the shorter exports or the analysis run again.

- **Machine:** MacBook Air (Mac15,12), Apple M3, 16 GB, built-in 2560 x 1664 screen at 60 Hz.
- **System:** macOS 26.7.3 (25G342), Xcode 27.2, Swift 6.4.2. All timings are from release builds.
- **Songs:** all generated (`WaveTestSupport/TestSong.swift`). No real finished mix has been measured.

## Targets and results

| Target | Result | Met |
|---|---|---|
| 60 fps live at 1080p, under 1% of frames late over 5 minutes | 59.96 pictures a second, 0.072% late (*before this change*) | yes |
| A 60-minute song exports at 1080p | finished in 17 min 12 s (*before this change*) | yes |
| Export memory stays within 200 MB of its level at minute 5 | 288 MB at minute 5, 420 MB at most: 132 MB more (*before this change*) | yes |
| Sync at minute 59 within one frame | 0.00 frames (*before this change*) | yes |
| 1080p export at least as fast as real time | 3.1 times as fast (60 s song) | yes |
| A 5-minute song analysed in under 15 s | 2.6 to 4.8 s, run on its own | yes, but see below |
| At least 90% of clear notes and bass drums found, within 30 ms, on generated songs | notes 95%, bass drums 100% | yes |

Run on their own, the speed tests met every target. 4K export is slower than real time; no target covers it.

**Run all at once, with the rest of the tests, two targets were missed once each** on the busy machine, before the
blown waves and credits. In the first run, drawing a picture at 4K took 20.9 ms of GPU time against a limit of 20 ms
(load 19 to 46). In the second, the analysis took 33.5 s against a limit of 15 s (load 22 to 40); drawing at 4K took
11.4 ms then, and the analysis had taken 11.2 s in the first. The limits are unchanged.

## Live playback in the app

    scripts/measure-live.sh <temporary folder>

The release app itself, with its code unchanged: the script puts in a small library that opens a generated song
(the full test mix, 6.5 minutes), gives the picture 1920 x 1080 pixels in a window, presses space, holds the volume at
0, and records each Metal drawable's presented time. The Mac and its screen were kept awake by an activity assertion
that this library made, not the app, which then made none while playing. The app has since been given its own, held
while a song plays; the run was not repeated with it. The screen was unlocked, and the window was never hidden.

| | |
|---|---|
| Time counted, after 5 s of settling | 300.3 s |
| Pictures shown | 18,005 (59.957 a second); none dropped unshown |
| Late pictures | 9, together missing 13 of 18,018 screen refreshes: 0.072% |
| Longest time between pictures | 66.7 ms (once, 1.2 s after counting began) |
| When the late ones were | 1, 2, 25, 26, 36, 37, 230, 235 and 247 s |

A picture counts as late when one or more 60 Hz refreshes passed with the one before still on screen. The causes of the
nine were not looked into. This is one run, on the built-in screen and the built-in sound output.

## Export of 60 minutes

Measured *before this change*.

    WAVELIGHT_SPEED_TESTS=1 WAVELIGHT_LONG_EXPORT_MINUTES=60 swift test --package-path WaveKit -c release \
        -Xswiftc -enable-testing --filter exportsALongSong

The song is the full test mix over and over (16-bit stereo WAV, 48 kHz), with 12 quiet seconds holding three clicks
around minutes 1, 30 and 59. It goes through `Exporter`, as in the app, but in the test process.

| | |
|---|---|
| Analysis | 27 s, up to 230 MB |
| Export at 1080p | 1,031.5 s (17 min 12 s) |
| Video | 3,603 s long, 9,142 MB |
| Memory before the export | 172 MB |
| Memory at minute 5 of the song | 288 MB |
| Highest memory, sampled every 0.1 s | 420 MB, as the export started |
| Memory at each fifth minute, MB | 288, 302, 300, 270, 301, 302, 299, 299, 299, 300, 302, 304 |

Memory is the process footprint, as Activity Monitor counts it. It does not grow with the length of the song.

**Sync.** Each click is found in the decoded sound and the start of its ripple in the decoded pictures.

| Clicks at | Light against sound |
|---|---|
| 58, 60, 62 s (minute 1) | 0.00 frames, all three |
| 1,798, 1,800, 1,802 s (minute 30) | 0.00 frames, all three |
| 3,538, 3,540, 3,542 s (minute 59) | 0.00 frames, all three |

This is the sync of sudden hits in the exported file. In tests on single sounds, how early or late the analysis puts a
start depends on its shape: from 11 ms early to 15 ms late for bass drums and notes (under one frame, 16.7 ms).

## Shorter exports

    WAVELIGHT_SPEED_TESTS=1 swift test --package-path WaveKit -c release -Xswiftc -enable-testing --filter keepsUp

| Song | Time | Highest memory seen |
|---|---|---|
| 60 s at 1080p (H.264) | 19.3 s | 336 MB |
| 60 s at 4K (HEVC) | 76.4 s | 691 MB |
| 10 minutes at 1080p (a single run while the exporter was written, *before this change*) | 174 s | 224 to 290 MB, not growing |

The first two were run on their own, at load 5 to 6. Each now makes 68 s of video, not 63 s: the test's song has a
title and an artist, so it ends with credits, 8 s after the song instead of 3. Before the blown waves and credits they
took 22.9 s and 74.7 s, at load 15 to 23. Memory here is sampled only when progress is reported, so a brief peak could
be missed.

## Drawing

The same command, with the filter `stepIsFastEnough` or `drawingIsFastEnough`. GPU time; a frame has 16.7 ms.

| | |
|---|---|
| One step of the ink simulation | 0.38 ms |
| Drawing a picture at 1080p, with 10 waves | 4.0 ms (4.1 ms with the credits full, 4.4 ms with both names full) |
| Drawing a picture at 4K, with 10 waves | 16.0 ms (16.4 ms with the credits full, 17.3 ms with both names full) |

The step was run twice on its own at load 5 to 7, and the drawing three times at load 2.2 to 2.5. The limits are 2 ms
for a step, 6 ms at 1080p and 20 ms at 4K. Before the blown waves, with four lines of sound, drawing took 2.2 ms and
9.0 ms. At 4K, drawing with both names showing now takes longer than a frame (16.7 ms) on its own.

## Analysis

The same command, with the filter `isFastEnough`: 300 s of song (48 kHz mono), including opening the file, analysed in
2.6 to 2.7 s at load 17 to 21 and in 4.6 to 4.8 s at load 23 to 46. Removing pad detection made no difference that
could be seen: taken turn about at load 17 to 22, the code before took 2.6 to 2.9 s and the code after 2.6 to 2.7 s.
About 400 MB was used while the analysis was written (*before this change*; the test does not report memory). A denser
stereo mix will take longer.

## Detection

**Detection has only been checked on generated sound, never on a real finished mix.** The thresholds were set while
looking at such sounds, so the figures below are likely to flatter it.

On the full test mix (arpeggio, bass, bass drum, hi-hats, pads and hiss), with the default note detail:

| | Found | Wrong |
|---|---|---|
| Notes, right pitch within 30 ms | 263 of 278 (95%) | 13 of 357 shown match nothing that sounds, echoes included |
| Bass drums, within 30 ms | 48 of 48 | 0 extra |
| Other hits, within 30 ms | 96 of 96 | 0 extra |

Harder sounds, measured while the note detection was written (task 6):

| Sound | Result |
|---|---|
| The full mix with heavy diffuse reverb | 91% of notes found, 18% of those shown wrong; with twice the reverb 77% and 34% (before the last change) |
| Three other made-up mixes | 86%, 85% and 76% of notes found |
| Five random mixes | 73 to 95% of notes found |
| Detune of 35 and 50 cents, vibrato of 100 cents | many false notes (65 to 154 in the test sound) |

Known weak spots: bass drum phantoms at 140 beats a minute and more when driven hard; heavy reverb; short bass drums
under a loud held bass are often missed.

## The window

Measured while the player and window were written (tasks 14 and 15), not repeated.

| | |
|---|---|
| The player's clock against real time, 500 readings | within 0.03 ms |
| Sound starts moving after a seek | 32 to 33 ms; after the first play, 97 ms |
| Picture ready after a seek, with ink lingering 1 s / 4 s | 46 to 63 ms / 189 to 195 ms |
| Each step of dragging the position slider, 1 s / 4 s | about 32 ms / 65 ms, at worst 58 / 200 ms |
| App idle, a song loaded | 0.7% CPU |

## Not measured

- Live playback at 4K, on an external or 120 Hz screen, or with Bluetooth sound.
- The app's memory during live playback.
- The video's colours in QuickTime Player or on YouTube.
