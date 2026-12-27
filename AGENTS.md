# Bloodline

A video editor for the Mac, in [Blood](https://blood-lang.org) 0.0.23, on top of Bloodshot.

**To make or edit a video,** follow [the skill](skills/bloodline/SKILL.md). You don't need the code for that.

**Pull requests are the default for all current and future Bloodline threads.** For repository changes, work on a dedicated branch, keep unrelated edits out of the commit, and open or reuse a pull request against `main`. Follow [yeet-it](skills/yeet-it/SKILL.md) through required checks and reviews, merge as soon as the repository allows, verify the merge, and update the app in Applications from the main checkout. Never push directly to `main`.

**“Yeet it”** requests that full workflow for the work at hand. Honor any narrower user instructions, including requests to keep changes local or stop after opening the PR.

**To change the editor itself:**

- `./setup` once, then `./build --dev` after a change. It needs a Mac.
- `tests/editor.py` tests the real editor, hidden and silent, in about 25 seconds. `tests/editor.py drag undo` runs only those. `tests/editor.py slow_film` is for 3D films. Every bug gets a test there.
- Blood is new, so don't guess at its syntax: copy the style of what's here. `vendor/bloodshot/.toolchain/*/bin/blood guide` explains it.
- [How it works](docs/how-it-works.md) says why it's built this way. Change it along with the code.
- **Whenever the API surface or UI changes, update the [Bloodline skill](skills/bloodline/SKILL.md) in the same change.** Skydive reads it to learn what Bloodline can do. Keep commands, flags, JSON fields, script APIs, controls, shortcuts and behavior accurate. Check the examples against the editor. Agents don't run `bloodline help` while they make videos, so the skill has to be enough. Its [scripts.md](skills/bloodline/scripts.md) repeats `help script` and `help film` word for word, and a test compares them.
- [docs/skydive.txt](docs/skydive.txt) is what people paste into Skydive's custom instructions. Keep it short and let it point to the skill and `bloodline help`, so that it rarely changes. Nobody can update it for them, so every change costs each of them a trip to the settings.
- When a command, a control or a rule changes, also update `HELP` in `app/cli.blood`.

| | |
|---|---|
| `app/run.blood` | the window's loop: agents, tabs, presses, export |
| `app/tabs.blood` | one project in the window: the disk, scripts, playback, the picture, and when it rests |
| `app/cli.blood` | commands and help |
| `app/state.blood`, `window.blood` | what the window knows, and what it looks like |
| `app/panel.blood` | one asset in the library: its question, model, retry, stop and changes |
| `app/jobs.blood` | background tasks of the whole video: `bloodline job`, their panel, and what the bar says |
| `app/inspector.blood` | the values, controls and effects of a block, a track or the video |
| `app/preview.blood` | watching an asset of the library in place of the video |
| `app/project.blood`, `edit.blood` | `project.json`, and every change to it, with undo |
| `app/import.blood`, `native/import.m` | a project from an edit of Bloodshot |
| `app/scripts.blood`, `films.blood` | compiling scripts, and rendering 3D films |
| `app/picture.blood`, `desk.blood` | drawing a frame |
| `app/sound.blood`, `effects.blood` | mixing, and the list of effects |
| `app/native/bridge.m` | what macOS has to do |
| `bl/` | what scripts draw with. Changing a field of `Shape` changes `native/shapes.h` too. |
| `native/clip_host.c` | the process that scripts run in |
