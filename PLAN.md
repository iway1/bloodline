# Plan

## What Bloodshot already gives us

Checked in Bloodshot `0.1.0` (commit `a365c3b`, Blood `0.0.23`).

| Need | What's there | What's missing |
|---|---|---|
| Timeline | A JSON project with tracks, clips, markers, transitions and effects. 25 edit operations such as `split`, `trim`, `slip` and `insert`. Each edit returns its own undo. | A timeline to look at. Editing is by command only. |
| Blood clips | A project can play a running Blood program as a clip (`live_take`). | The list of allowed programs ships empty and is compiled in. Nothing reloads one when its code changes. |
| Controls | A script declares named, typed, limited controls (`FilmParams`) and prints them as JSON. Changing one needs no rebuild. | Sliders for them. |
| Mac window | A native viewer with play, pause and messages, which agents control through files. `pkg/ui` has Mac accessibility labels. | An editor. |
| Sound effects | Compressor, limiter, voice ducking, high and low pass, saturation, reverb, delay, chorus, pitch shift, mouth de-click. | They aren't connected to project clips, which only have gain and fades. No EQ bands, de-esser, noise gate or noise removal. |
| Playback with sound | Sound in exported files. | Nothing in Bloodshot or Blood's packages plays sound live. We need a small Mac audio layer. |
| Export | H.264, HEVC and ProRes. | Nothing. |

## Decisions

**A native Mac app in Blood, not a web page.** Bloodshot draws with Metal, so pictures can go straight to the window, and picture and sound can share one clock.

**Use Bloodshot's project file.** Undo, checks and export already work on it, and its existing projects open without converting.

```
my-video/
  project.json        tracks, clips, effects, markers
  clips/title.blood   one script for each Blood clip
  media/              footage and sound
  .cache/             drawn frames and processed sound, safe to delete
```

**A code edit shows up in about a tenth of a second.** So a clip never compiles together with Bloodshot, which is what took 2 to 4 seconds. It compiles alone, against a small interface of our own (`bl`), and only says what to draw: boxes, text, paths, pictures, footage, effects. The editor keeps Bloodshot loaded and does the drawing.

**Heavy clips compile in the background.** A clip that needs all of Bloodshot, such as path-traced 3D, can be a full Bloodshot film. The last finished version keeps playing meanwhile. Files for the two kinds look different, so that nobody ends up in the slow one by accident.

**Clip code runs in a small process beside the editor.** It loads each new version while it runs, and passes back a list of shapes, not pictures. A script that crashes or hangs costs its own block and never the editor.

**Playback never waits for a script.** A clip is a pure function of time, so a frame can be drawn ahead and kept until the code, controls or size change. A thin bar on the block shows which part is ready, as in other editors.

**What you hear is what you export.** The same code processes sound for playback and export.

## Reloading a clip

1. The editor sees that `clips/title.blood` was saved and compiles it at once. The old version keeps playing.
2. If it compiles, the clip's process loads the new version, and the next frame comes from it. The block flashes with what changed and who changed it.
3. If it doesn't, the block turns red and shows the compiler's message. The old version stays.

`proto/reload.mjs` does this for real: it saves a clip, waits for the running program to answer with the new version's shapes, and checks that they changed. Middle of 15 edits each, on a 16-core Linux PC that was busy with other work (load 28):

| Edit | From saving to the new version |
|---|---|
| A number | 73 ms |
| A new line of code | 73 ms |
| A number in a clip of 500 lines | 98 ms |
| A new function | 242 ms |
| A mistake, until the message | 34 ms |

Showing it on screen adds up to one frame. For comparison, the same kind of edit compiled together with Bloodshot took 2.0 to 3.7 s.

What makes it fast:

- **The clip compiles alone.** This is nearly all of it.
- **The compiler stays in memory** (`BLOOD_DAEMON=1`). It matters most for new functions, which took about 350 ms without it.
- **Only `build` touches the clip's cache.** After a separate `blood check` in the same cache, builds took about 500 ms.

Dragging a slider has to be smoother than that, so a script's declared controls are passed in with each frame and never compile anything.

## Sound effects

Every clip, every track and the whole mix has a list of effects, applied from top to bottom.

- **First:** gain, fades, high and low pass, compressor, ducking under a voice, limiter, loudness target.
- **Then:** reverb, delay, saturation, pitch, de-click.
- **To write ourselves:** EQ bands, noise gate, de-esser, noise removal.
- **Your own:** an effect can be a Blood script too, and reloads like a clip.

## Three ways in for agents

| Way | For | How |
|---|---|---|
| Files | Codex, Claude Code and other coding agents | Edit `clips/*.blood`. The editor notices. |
| Command | Agents that can run one | `bloodline move title --to 3.2s`, `split`, `fx`, `state`, `errors`, `still`. It goes through the open editor, so the block moves on screen and lands in undo. |
| Screen | Agents that see and use the Mac, such as ChatGPT's Skydive | Large blocks with their names on them, snapping, a visible timecode, fields to type exact times into, a shortcut for everything, and accessibility labels. |

Every change carries the revision it was based on. If you moved something in the meantime, the agent is told and has to look again.

A skill, `skills/bloodline/SKILL.md`, will teach agents all of this. It gets written against the working editor, so that every command in it has been tried.

## Order

1. **Prove the core on the Mac.** One window with one video and one Blood clip: play, scrub, save the script, see it flash and change. Start with `proto/reload.mjs`, and measure playback speed.
2. **A real timeline.** Drag, trim, split, snap, undo, several tracks, live sound.
3. **Sound effects** with a panel for the selected clip. The same panel shows a script's controls.
4. **Agents.** The command, the skill, and a test in which an agent makes a short video with each of the three ways.
5. **Share it.** Export button, an example project, a demo video, an install command.

## Risks

- **Reload speed on a Mac isn't measured yet.** macOS checks every new library when it's first loaded, which could add time. Run `node proto/reload.mjs <blood>` there before anything else. If that check is slow, Blood can also put arm64 code straight into memory for tests, and we'd look at using that.
- **Fast clips can only draw what `bl` offers.** It has to grow with what people want to make, or everybody ends up writing slow ones.
- **Drawing speed on a Mac is unknown.** We expect simple 2D clips to play live. Path-traced 3D won't, so it depends on frames drawn ahead. Step 1 answers this.
- **Bloodshot will change a lot before 1.0.** We pin one commit and update on purpose.
- **Letting a project name its own scripts needs a change in Bloodshot.** It's small, and we should offer it to them. Until they take it, we carry it as a patch.
- **A project from a stranger runs code.** The editor has to ask before it runs scripts from a project it hasn't seen.
