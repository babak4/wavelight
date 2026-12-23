# Wavelight

Wavelight is a Mac app that makes a picture for a finished song. It listens to the whole song, then shows it as a
night sea: notes fall into the water as drops of coloured ink, the bass drum is lightning, other drums are pale
ripples, the waves of light on the horizon are the song's own waveform, and the song's title sails above them. You can
watch it while the song plays, and save it as a video for YouTube.

Everything happens on your Mac. Nothing is sent anywhere.

## What you need

- A Mac with Apple silicon (M1 or later), running macOS 15 or later.
- To build it: Xcode from the App Store, and XcodeGen (`brew install xcodegen`).

## Building and opening it

In Terminal, in this folder:

    make run

This builds the app and opens it. After that you can open `build/Build/Products/Release/Wavelight.app` from the
Finder, or drag it into your Applications folder. It is signed only for the Mac that built it, so to use it on
another Mac, build it there.

## Opening a song

Drag a song onto the window, or choose **File > Open…** (⌘O). You can also use **Open With** in the Finder. Wavelight
opens MP3, WAV, AIFF and M4A files.

It first listens to the whole song, which takes a few seconds (about half a minute for an hour of music). Then press
play.

| To | Do this |
|---|---|
| Play or pause | Space |
| Go back or forward 5 seconds | ← or → |
| Move anywhere in the song | Drag the position slider |
| Change the volume | The volume slider, or ⌘↑ and ⌘↓ |
| Fill the screen | ⌃⌘F. The controls hide until you move the mouse |

The volume only changes what you hear. A saved video always has the song at its own level.

The screen does not dim or sleep by itself while a song is playing.

If you bounce the mix again over the same file while it is open, Wavelight notices when you next press play or
Export. It listens to the song again first, keeping your settings and any title you typed; then press play or Export
once more.

## What you see

- **The horizon:** the brightest line is the sound you are hearing, the 40 milliseconds around that moment, and the
  three fainter lines echo the moments just before. Its height is measured against the loud parts of the whole song,
  so loud passages make tall waves, quiet ones small waves and silence a calm line. The waves are drawn at twice that
  measure, so that they stand clear, and the very tallest are flattened towards a limit. The water reflects them.
- **The notes:** each note has its own place across the water, low notes on the left and high on the right, each with
  its own colour. The places are equally wide and between them fill the water, so they are not spaced as the notes are
  on a keyboard. A note that the song hardly uses shares the place of the nearest one that it does.
- **The title:** it glides above the waves and rises slightly when the song is loud.

## The settings

They are beside the picture, and you see each change straight away.

- **Song:** the title that crosses the picture. Wavelight takes it from the file's tags, or else its name (WAV files
  usually give the name). The title crosses about 3 seconds in and, in songs of a minute or more, again near the end.
  Leave it empty for no title.
- **Artist:** your name, shown faintly on the water. Leave it empty for no name.
- **Font:** used for both. Four fonts come with the app, and any font on your Mac can be chosen.
- **Name strength:** how strongly your name shows.
- **Ink lingers:** how long a drop stays before it fades, from 0.3 to 4 seconds. Short suits busy songs; long suits
  slow ones.
- **Note detail:** low shows only the clearest notes; high shows quieter ones too. Try this first if the picture
  seems too busy or too empty. The water is shared out among the notes shown, so moving it may also move the notes to
  other places.

Everything except the title is remembered for next time.

## Saving a video

1. Press **Export** (⌘E).
2. Choose **1080p** or **4K**, then **Export…**, and choose where to save.
3. Wait. The Mac will not go to sleep by itself meanwhile, though the screen may. You can cancel with the **Cancel**
   button (Escape does nothing, so that one key cannot lose a long export), and nothing half-made is left behind.

The video is an MP4 at 60 frames a second, 3 seconds longer than the song so that the picture can fade out.

| Size | Time to make, roughly | Disk space for each minute of song |
|---|---|---|
| 1080p | under a third of the song's length | about 150 MB |
| 4K | a little longer than the song | up to about 450 MB |

The times are from a MacBook with an M3 chip. 1080p suits most uploads.

## Uploading to YouTube

1. On youtube.com, choose **Create**, then **Upload video**, and pick the MP4. Nothing needs converting.
2. Fill in the title and the other details as usual.
3. Before you make it public, watch it once YouTube has finished processing, at the highest quality. Look at the
   dark blues and the thin shapes, which video compression treats worst. Neither Wavelight's colours on YouTube nor
   its videos in QuickTime Player have been checked yet.

Lightning never flashes more than three times in a second, a common guideline for people who are sensitive to
flashing light. If your audience may be, say in the description that the video has flashes.

## Known limits

- **The listening has only been tried on made-up test sounds, never on a real finished mix.** Expect some wrong or
  missing drops. In particular:
  - a fast, hard, distorted bass drum (140 beats a minute or more) can add drops that are not there;
  - heavy reverb over a full mix adds wrong notes;
  - a short bass drum under a loud, held bass can be missed;
  - wide vibrato or detuning can be heard as many notes.
- Dragging the position slider stutters when **Ink lingers** is set long.
- Changing headphones or speakers while playing, Bluetooth delay, and waking from sleep have not been tried on real
  equipment.
- Closing the lid while a video is being made, or while a song plays, has not been tried.
- Do not bounce over a song while its video is being made: Wavelight does not check for that.
- VoiceOver and keyboard-only use have not been fully checked.
- Copy-protected songs cannot be opened. Nor can silent files, or songs shorter than a second.
- A file with more than two channels is exported with the first two only.

Measurements of speed, memory and accuracy are in [docs/measurements.md](docs/measurements.md).

## Fonts

The four fonts that come with Wavelight are used under the
[SIL Open Font License 1.1](https://openfontlicense.org). Each licence is in `WaveKit/Sources/WaveScene/Fonts/`.

- **Jost:** Copyright 2020 The Jost Project Authors
- **Michroma:** Copyright 2011 The Michroma Project Authors
- **Cormorant Garamond:** Copyright 2015 the Cormorant Project Authors
- **Poiret One:** Copyright 2011 The Poiret One Project Authors
