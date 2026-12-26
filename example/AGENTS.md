# A Bloodline video

This folder is a video. `project.json` is its timeline, `clips/` has the blocks that are Blood scripts, and `media/` the footage and sound.

- Edit a script in `clips/` and save it. An open editor shows the new version at once.
- Change the timeline with the `bloodline` command, for example `bloodline move title --at 3`. `bloodline help` lists everything.
- `bloodline help script` says what a script can draw with. Read it before you write one: Blood is new, so don't guess.
- After every change to a script run `bloodline check`. It says what's wrong, and where.
- Look at what you made: `bloodline still look.png --at 2.5` writes a frame that you can open.
- Somebody may be watching and editing in the open editor. Run `bloodline state` before you move things, and don't undo what isn't yours.
