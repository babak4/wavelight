# Live waveform and note columns: design

Date: 2026-12-23. Status: approved. Changes sections 5, 7 and 10 of `2026-12-22-wavelight-design.md`; where they
disagree, this wins, over the mockup too.

Points marked **[call]** were proposed by the designer and approved as part of the whole.

## Intent

The owner finds the pad wave on the horizon dull to watch, and parts of the water never get a drop. The horizon should
show the sound being heard, and the song's own notes should fill the full width.

## Goals

- **Horizon:** the brightest line is the finished mix's real waveform around the current frame.
  - It covers about 40 ms, centred on the frame's song time. **[call]**
  - Each frame's window is lined up on a rising wave, so that it dances rather than flickers. **[call]**
  - The three fainter lines are echoes of the frames just before. **[call]**
  - Loud passages make tall waves and quiet ones small waves, measured against the whole song. Silence is a calm line.
  - The water still reflects it, less behind the artist name.
- **Title:** glides above the wave and rises gently with loudness. It does not ride the waveform, which would make it
  unreadable. **[call]**
- **Notes:** the sweep made when a song is loaded finds every note, and so which notes the song uses.
  - Each different note shown at the current Note detail gets its own column. Columns are equally wide, run from low to
    high, and together fill the width. **[call]**
  - The full range of colours is spread across the columns.
  - A drop always lands inside its note's column. Small random shifts stay within it.
  - Rare stray notes share the nearest kept note's column. **[call]**
- **Pad detection** is removed, with everything that only it used. **[call]**

## Non-goals

- Columns that change during a song. They are set for the whole song, so a passage that uses few notes lights few columns.
- Changes to how notes, drums or hits are found, or to lightning, ripples or export settings.

## Anti-goals

- A horizon that reads as flicker or noise.
- Drops of one note appearing in another's column.
- Live and export showing different pictures.

## Constraints

- Everything stays deterministic from the frame number, including the echoes after a scrub.
- The score keeps a reduced mono copy of the song for the waveform, about 45 MB an hour. This is a narrow exception to
  "never load a whole song's audio"; analysis and playback still read in blocks. `CLAUDE.md` must say so.
- The speed and memory targets of the original design still hold.
- Moving the Note detail slider may shift the columns. Nothing else the user can set may.

## Approaches

| Approach | Trade-off |
|---|---|
| **Equal column for each note used (chosen)** | No gaps; distances no longer match musical intervals |
| Stretch the scale from lowest to highest note | Keeps intervals, but leaves gaps at unused notes |
| **Reduced copy of the sound in the score (chosen)** | Simple and exact after a scrub; uses some memory |
| Read the waveform from the file while playing | No extra memory, but risks stutter and makes scrubbing harder |

## Checking it

- A generated tone gives a waveform with the right number of cycles, steady from frame to frame; silence gives a flat line.
- Joining analysis blocks leaves no gap or jump in the waveform.
- With any set of notes, every column gets drops, order follows pitch, and first and last columns reach the edges.
- The same score gives the same frames, in order or after a scrub, live and exported.
- The owner watches a real mix.

## Left to the builder

The reduced sound's format, how windows are lined up, the height of the waves, the spacing and fading of the echoes, and
what counts as a rare note.
