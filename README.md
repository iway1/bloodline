# Bloodline

A small video editor for the Mac where any block on the timeline can be a [Blood](https://github.com/anomalyco/blood) script.

- **Edit like in any video editor:** tracks, clips, trimming, snapping, playback with sound.
- **Or write the clip.** Save a `.blood` file, and its block flashes and plays the new version, about a tenth of a second later. If it doesn't compile, the old version keeps playing and the block shows the error.
- **Clean up sound in the editor:** compression, EQ, ducking and more on every clip and track.
- **Work with agents.** They can edit the scripts, run a command, or drag the blocks on your screen. You see each change as it happens, and can undo it.

It's built on [Bloodshot](https://github.com/anomalyco/bloodshot), a film studio written in Blood.

> **Status: planned, not built yet.** Only the live reload works so far, as a test without a window: `node proto/reload.mjs <path to blood 0.0.23>`. [PLAN.md](PLAN.md) says how the rest will work and what comes first.

MIT licensed.
