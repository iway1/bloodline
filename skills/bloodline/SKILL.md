---
name: bloodline
description: Make and edit videos in Bloodline, a Mac video editor whose timeline blocks can be Blood scripts that reload the moment they are saved. Use when asked to make, cut, animate, title, score or export a video in a folder with a project.json from Bloodline, to generate, fetch, import or revise assets in a Bloodline project library, to check a project and measure audio in the Inspector or launch a New Task for verification or fast batch timeline edits with Haiku 5.5, to hand a larger video job to a background task that carries it through while others go on, to answer the questions of tasks or choose their model, to file assets in folders, to put placeholders for assets on the timeline and edit around them, to place pending or ready assets, to play or view a library asset without placing it, to edit shared Blood assets, live links or local block overrides, to change a video's dimensions or make it portrait, to import a Bloodshot edit, to work on several videos at once in tabs or duplicate a project, to write or change a .blood clip, to shift clip pitch without changing timing, to fix or mix its sound, or to work in the open Bloodline window.
---

# Bloodline

Each video has its own project folder. `project.json` holds the timeline, `library/` holds assets and their versions, and `media/` holds footage and sound. Scripts live in `clips/` and 3D films in `films/`. People may be watching and editing while you work. Undo applies to timeline edits. **Never wait for an asset before you edit.** Start its task with a place on the timeline, and a placeholder stands there until the file arrives.

If `bloodline` isn't a command here, try `~/.local/bin/bloodline`, or `target/bloodline` in the folder that Bloodline was built in.

**Never open or edit `project.json` directly**, not with an editor, not with a script or `jq`, and not for a change that seems to have no command. Read it with `bloodline state --json` and change it with the commands here. They check every value, can be undone, and don't overwrite what somebody else is doing. If no command does what you need, say so instead of editing the file.

This skill and [scripts.md](scripts.md) are kept up to date with Bloodline. Work from them, and don't run `bloodline help` while you make a video.

## Do it yourself, or start a background task

| What's asked | What you do |
|---|---|
| A tweak that takes a couple of seconds: move, trim, volume, words, a color, one block | Do it now with the commands here. |
| Anything longer: finding or making clips, a first cut, filing a library, a new video, several assets, a full check | `bloodline job start "…" --project <folder>`, then **stop**. |

```sh
bloodline job start "Find five xQc clips, 5 to 15 seconds each, and file them in Clips/xQc" --project ~/Videos/reel --label "xQc clips"
```

It answers in a fraction of a second. An agent carries the job through to the end in a thread of its own, in the background, and starts whatever it needs, such as a task for each asset. The person sees its progress, its questions and its report under **Tasks** in that project. So say in a sentence that it's running, and go on with what comes next. **Don't wait for it, don't look at it again and again, and don't bring another tab to the front.** Look with `job show` when somebody asks how it's going. More in [Background tasks](#background-tasks).

If you are the agent of a background task (your first message says so), do the job yourself, and don't start another `job` for it.

## How to work

1. `bloodline state` shows tracks, clips, times and mistakes. Do this first, and again before you move things, because somebody may be editing too. `--json` gives the same for programs.
2. Change something: a script, or the timeline with a command.
3. `bloodline check` waits until every script is compiled, runs a few moments of each and says what's wrong and where. It ends with 1 if anything is. A script usually takes 0.2 seconds.
   A timeline can have any number of videos. Only at one and the same moment there can be at most 32 different ones, and `check` says when there are more.
4. **Look at it.** `bloodline still look.png --at 2.5` waits for your last save and writes that frame. `--at 0.2,1.5,2.9` puts several frames into one picture, which shows how something moves: take a clip's beginning, its middle, and just before it ends. Open the picture. A script that compiles can still look wrong. If the answer says MISTAKE, the picture shows the version before yours.

Times are seconds on the timeline, or `0:02.15` for minutes, seconds and frames. `+0.5` and `-0.5` are relative.

## Several videos at once

One window holds many projects, each in a tab: separate videos, with their own timeline, playhead, undo, library and terminal.

- `bloodline open <folder> --background` adds a tab and leaves the person where they are. Without `--background` it comes to the front, so only do that when they ask to see it. If no window is open, `--background` adds it to the tabs of the next one, and `bloodline open <folder>` opens the window and **runs until it closes**, so start that in the background.
- `bloodline tabs --json` lists each tab with `name`, `dir`, `front`, `loading`, `asking`, `failed`, `ready` and `exporting`. That's the quickest way to see where assets have arrived or a task has a question. `tasks`, `tasks_asking`, `tasks_failed` and `tasks_done` count its background tasks: at work, with a question, and those that failed or are done and that nobody has looked at yet.
- Commands go to the project of the folder you're in, or `--project <folder>`. They work the same in front, behind and closed. Only `play` and `shot` need the tab in front. `state --json` says `"front"`. Don't bring a tab to the front just to edit it.
- To make variants, copy a whole project: `bloodline create <new folder> --from <project>`, then open it. The copy has the same timeline and assets and goes its own way from there. Assets that were still loading arrive in both, and are generated once. `task iterate` in the copy starts a thread of its own and doesn't touch the original.
- To take over an edit from Bloodshot, see [Import an edit](#import-an-edit).
- Projects share nothing else. To use an asset elsewhere, put its file on the other timeline with `bloodline add <absolute path> --project <folder>`, which copies it, or import it with `bloodline library import <file> --project <folder>`. `bloodline library global <src>` shares it with all projects, and `bloodline library global --json` lists what others share, with the `src` that `add` takes.
- `bloodline copy walk run --to <folder> --at 0` copies cuts to another project, in this order and one after the other on a new track, with their files, effects and sound. It's one step of undo over there, and works open or closed.
- To spread clips out in a new video: `bloodline create <new folder>`, `bloodline open <new folder> --background` if somebody wants to see it, and then one [`do`](#several-edits-as-one-step) with `"remove title"` and an `add` for each clip. A new project begins with a block called `title`.
- `bloodline close` closes a tab. Never close one that you didn't open.

## Background tasks

A background task is an agent for a job in one video. It's no asset, isn't in the library, and has no file of its own. It works with the commands of this skill, so it can do whatever they can: start, import, revise and file assets, place them, edit the timeline, make and fill other projects. If the project is open, each change is on screen at once and is a step of undo, and nobody loses their tab, playhead or selection.

```sh
bloodline job start "Make a first cut from library/, 30 seconds, portrait" --label "First cut" --json
bloodline job list --json                    # all of this project, the latest first
bloodline job show "$id" --json
bloodline job answer "$id" "The blue one"    # it goes on with that
bloodline job continue "$id" "Now add music" # more for the same agent, once it's done
bloodline job stop "$id"                     # ends the agent and what it waits for. What it did stays.
bloodline job retry "$id"                    # goes on after a failure or a stop
bloodline job remove "$id"                   # takes one that has ended out of the list. What it made stays.
```

- **The task belongs to the project** in `--project`, or of the folder you're in. Always give `--project`, so that it doesn't depend on which tab is in front. A duplicate of the project doesn't have it.
- **Say in the request** what's wanted, how many, how long, which size, where it goes (a folder, the timeline, a new project) and what to leave alone. The agent doesn't know your conversation. It's told how to use Bloodline.
- `status` is `starting`, `running`, `waiting` (it has a `question`), `completed` (its `report` says what it did, where that is and what's missing) or `failed` (`error` says why). `elsewhere` was started on another computer. The JSON also has `id`, `label`, `round` (goes up with `continue`), `mine`, `age`, `started`, `ended`, `request`, `link`, and in `show` also `notice`, `model`, `answers` and what came `earlier`.
- A `waiting` one without a `question` wants a permission that only T3 Code can give. Give the person its `link`.
- `--provider` and `--model` go together, with `start`, `continue` and `retry`. Without them it's the model of [`task model`](#questions-models-and-recovery). `--effort xhigh` with those two says how hard it thinks, and `show` has it as `effort`. `continue` and `retry` with another model go on in a new thread.
- **`job`, `task` and `new-task` are three things.** `job` carries something larger through. `task` makes one asset, and one task is always one file: five clips are five tasks. `new-task` is a small batch of edits by Haiku.

**In the window,** **Tasks** in the bar or Command-K opens them on the right, for the project in front. The button says how many are **working**, have a **question**, **failed** or are **done** since somebody looked, and so does the project's tab, wherever somebody is. Write in **What should be done in this video?** and press Return or **Start background task**. A row says **Working** with the time, **Has a question**, **Needs you in T3 Code**, **Done** or **Failed**, with the question, the reason or the beginning of the report. Click it for all of it: **Your answer** and **Send answer**, **Stop this task**, **Try again**, **What should it do next?** and **Go on with this**, **Open in T3 Code** and **Remove from the list**. **‹ Tasks** goes back. The Inspector opens in the same place, so only one of them is there.

### If you are its agent

- Your folder is another one, so pass `--project <folder>` to every command. Never write into the video's folder by yourself, except scripts in `clips/` and `films/`.
- One `task start` for each clip, picture or sound, with `--output`, `--label` and, if they belong together, `--folder`. Start all of them, then wait with a single `task wait <id> <id>…`. Give `--at` if it belongs on the timeline: its placeholder holds the place.
- Somebody may be editing. Read `state --json` right before you change the timeline, and pass its `token` as `--if`. Put what belongs together into one `do`. Don't use `undo`, `redo`, `select`, `seek` or `play`, and open projects only with `--background`.
- If you need a decision, end your reply with a line that begins with `BLOODLINE QUESTION:`. If it can't be done, with `BLOODLINE FAILED:` and why. Otherwise your last reply is the report: a few sentences on what you did, where it is and what's missing.

## The size of the video

```sh
bloodline set video width=1080 height=1920                       # portrait, 9:16
bloodline set video width=1080 height=1920 --project <folder>    # from another folder
```

It answers `The video is 1080x1920 at 30 fps.` This is the way to change the dimensions of a project that exists, open or closed. Other common sizes are `width=1920 height=1080` (landscape) and `width=1080 height=1080` (square).

- Give both in one command. They change together or not at all, and one `bloodline undo` takes both back if the project is open. Both have to be even whole numbers from 16 to 7680.
- `bloodline set video fps=60` sets the frame rate: 24, 25, 30, 50 or 60. It can go into the same command.
- Timing and the values of blocks stay as they are. Footage and pictures are fitted into the new size, so landscape footage in a portrait video has empty space above and below. To fill 1080x1920 with 16:9 footage, use `bloodline set walk scale=3.17`, and `x` to choose which part shows.
- `x` and `y` are pixels from the middle, so blocks that were moved can end up outside the picture. Scripts get the new `p.w` and `p.h`, but numbers written into their code, such as `x: 1700.0`, stay. 3D films are rendered again.
- So afterwards run `bloodline check`, look at stills of every block, and move or scale what doesn't fit. To keep the old format too, copy the project first with `bloodline create <new folder> --from <project>` and change the copy.
- A new project is 1920x1080 at 30 fps. Set its size before you place anything.

## Import an edit

```sh
bloodline create ~/Documents/launch --from ~/Downloads/launch/bs/edit.json
```

This makes a new project from an edit file of `bloodshot project`: JSON with `version`, `rate`, `size`, `media` and `clips`. Don't open or convert that file yourself. Bloodline reads it.

- The folder has to be new. Media are copied into `media/`, so the original stays as it is and the project doesn't need it any more. Nothing of the original is run, and media that are programs are refused.
- Cuts, source times, speeds, sizes and places, volumes, fades and opacity are taken over to the frame. A zoom on a cut becomes the `punch` effect. Tracks keep their numbers: `T1` was track 1. Everything stays a block of its own.
- **Read the answer.** Under "Not as in the original" it lists what's different or missing, clip by clip: markers, text and shapes that Bloodshot draws, effects, mattes, ramps, moves by keys. Tell the person. If nothing is missing, it says so.
- An edit is often there more than once. The one with a clip for each sound is the one to edit. In a mastered one the sounds may be off, with one finished mix over them. Bloodline doesn't take over the mastering, so run `bloodline levels`. `set T10 volume=-1` and `fx video add limiter` do the same work.
- Then compare: `bloodline check`, and stills at the first and the last moment of the shots.

## Scripts

Read [scripts.md](scripts.md) before you write one. It's short and lists everything that a script can draw with. Blood is a new language that you probably don't know: copy the style of what's there and don't guess at syntax.

```blood
/// A name that slides in at the bottom left.
namespace lower_third

pub fn draw(mut p: bl.Pen) {
    let name = p.words("Name", "Ada Lovelace")
    let accent = p.color("Accent", 0xff4d2e)
    let come = bl.out(p.ramp(0.0, 0.5)) * bl.ease(p.leave(0.4))

    p.group(bl.Group { x: (come - 1.0) * 80.0, opacity: come }) { mut p =>
        p.box(x: 120.0, y: 860.0, w: 10.0, h: 96.0, round: 5.0, color: accent)
        p.text(name, x: 160.0, y: 908.0, size: 72.0, weight: .Bold)
    }
}
```

- `bloodline new lower_third --at 4 --length 3 --track front` makes `clips/lower_third.blood` and puts it on the timeline.
- Make the first words, colors, sizes and speeds **controls** (`p.words`, `p.color`, `p.number`, `p.toggle`). Then `bloodline set lower_third "Name=Grace Hopper"` works without touching the code. One script can stand on the timeline many times with other words: `bloodline add clips/lower_third.blood --at 9 --id guest`, then `set guest "Name=…"`.
- Let everything come and go with `p.ramp` and `p.leave`, so that the block still works when somebody makes it longer or shorter.
- Nothing remembers anything from frame to frame. Work out where things are from `p.t` alone.
- `p.wide(name, size: 72.0, weight: .Bold)` is how wide those words will be. Use it for a line under them or a box behind them, because the words may change.
- Nothing is behind a script unless it draws it, so tracks below show through.
- Save as often as you like. Until a new version compiles, and if it has a mistake or crashes, the last good one goes on.

## 3D

Scripts draw flat pictures, and those reload at once. For real 3D with light and reflections, a block can be a whole Bloodshot film instead. It takes seconds to compile and up to minutes to render, in the background, while everything else goes on. So only use one when it has to be 3D.

- `bloodline new cup --film` makes `films/cup.blood`, which works, and puts it on the timeline. Start from that, and read the part about films in [scripts.md](scripts.md) first.
- `bloodline check` waits for a small draft, usually 10 to 20 seconds. `bloodline state` says how far the full picture is.
- The block goes on with the old movie until there's a new one. Get the shapes, the camera and the timing right on drafts, and don't wait for the full picture in between.
- Films of a project from somewhere else don't run before somebody allows it, because a film can do anything on this computer. Ask the person, and read the film first. They can press **Let its 3D films run**, or you run `bloodline allow` after they said yes. Never press it yourself without asking.

## Verify the cut in Bloodline

Clear the selection with Escape and open the video **Inspector** with Command-I. Under **Verify video**, run **Check project** and **Measure loudness**. These are the last reports. Run them again after edits or file changes.

- **Check project** waits for scripts and media. Look for missing files, script errors and clips whose source ends early after accounting for the in-point and speed. An overrun of at least 1.5 frames fails the check. Shorten the clip or replace the source, then check again. The Inspector shows elapsed seconds. **Stop checking** cancels just the check. A check waiting in the editor for 60 seconds reports an incomplete result.
- If the editor responds but verification stalls, run `bloodline check --snapshot --project "<open video folder>"`. It checks the open timeline independently, without saving, collecting assets or switching tabs. A changed timeline invalidates the result. Retry when stable. Use the regular check for 3D films. A snapshot cannot confirm that a still or export will render.
- **Measure loudness** mixes the cut with gain, mutes and effects. Read integrated LUFS and sample peak in dBFS for each track and the whole video, or “silent”. Playback volume has no effect. A peak above 0 dBFS warns of clipping. The meter reads full audio sources, so a short cut from long footage or a mix with many effects can take longer. The Inspector shows whether measurement is queued or running and counts elapsed seconds. It shows the current stage and explains the wait after ten seconds. Two minutes without a stage or progress change stops the meter and reports where it stalled. **Stop measuring** cancels just that measurement. If measurement fails, check the named source, then press **Measure loudness** again. New Task allows three minutes for `levels`. Use the Inspector for longer jobs.

## New Task for verification and simple bulk edits

This is a quick helper on Haiku for a batch of edits, not a [background task](#background-tasks), and it isn't listed under **Tasks**. In **Library → This project → New Task**, try “Check this short and report measured track and whole-video loudness and peaks. Make no edits.” The project-scoped MCP tools `check` and `levels` take no arguments. Read the diagnostic text even when `check` returns an error. Use `levels` for measurements. The `volume` fields in `timeline` are gain settings. Neither report requires `apply`, a terminal or a project file read.

Skydive can send one short request for many edits. In Library → This project, click **New Task**, describe the change, then press Return or **Start task**. From the terminal:

```sh
bloodline new-task "Replace every video on T1 with library/wide.mp4. Keep sound blocks and titles." --json
bloodline new-task "Mute the video clips on T2 and set their opacity to 0.8." --project <open-folder>
```

The default is **the front tab**, even from another folder. Check `bloodline tabs --json` when in doubt. The task stays with that project as you switch tabs. Keep it open. Each request starts a fresh T3 Code thread with Claude Haiku 5.5 (`claudeAgent`, `claude-haiku-5-5`). It ignores asset model settings and fails if unavailable. It needs T3 Code and the Claude CLI. `--json` returns `threadId`, `projectId` and `runId` on launch. Follow progress in T3 Code and verify changes with `bloodline state --json --project <folder>`.

The thread's Bloodline MCP tools read the timeline and Library and apply a batch as one undo step. Replace sound with sound or visuals with visuals using ready local `media/` or `library/` files or a loading asset in this project’s Library. The cut stays intact and the in-point follows Library Replace. Other clip fields are `volume`, `pitch` (absolute semitones, −24 to 24), `muted`, `opacity`, `scale`, `x`, `y`, `turn`, `fade_in` and `fade_out`. A bad change cancels the whole batch. If the timeline changes, the thread must reread before applying. Use New asset or `task start` for generation. New Task can reserve an existing block for a pending asset. It does not generate the asset.

### Replace an existing shot while its asset loads

1. If a suitable local task is already running, use it. Otherwise use **New asset** with **Only in the library for now**, or `bloodline task start "A new wide shot, at least 5 seconds" --output wide.mp4 --json` without `--at`. For a revision of the selected shot, Inspector → **Ask an agent** already requests and reserves a replacement together.
2. Select the existing block and click **Replace** on the loading row in **Library → This project**. Or ask **New Task** to replace the block by ID with that asset. Do not add a second block, remove the original or move another track.
3. In the project MCP, call `timeline`. Use its current `token`, the exact clip ID and the matching Library row’s `src` even when its status is `loading`. For example, if the block ID is `stomp`, send `apply` with `{"token":"<token>","edits":[{"ids":["stomp"],"field":"src","value":"<exact Library src>"}]}`. Substitute both strings from the response. On a stale token, read again and reconsider the edit. From the CLI, the same reservation for a known compatible pending path is `bloodline set stomp "next=$src"`.
4. Verify with `timeline` or `bloodline state --json`. While **Updating**, the block’s `next` holds the reservation and `src` still plays the original, including during export. On delivery, Bloodline checks the current length, speed and in-point, switches `src` and clears `next`. If already ready at apply time the switch is immediate. Check the new source and review both cuts. Command-Z after delivery restores the previous source without rearming the swap.
5. **Cancel replacement** above the Library rows, `bloodline set stomp next=`, or an MCP edit with `"field":"cancel_replace","value":"yes"` detaches the block and lets generation continue. Undo can also remove a reservation. A failed or stopped task leaves the original playing with **Update failed**. Retry that version to fill the reservation or cancel it. An unreadable or too-short delivery leaves the original in place and clears the reservation.

## Generate and revise project assets

Work in the video folder or pass `--project <folder>`. Run `bloodline library --json` first to find existing assets and work in progress. To bring in an existing file, use `bloodline library import "path/to/file.mov" --json` or put it directly in `library/`. Import gives colliding names separate paths.

Folders keep a library in order. They work the same with the project open or closed, and never change a `src`:

```sh
bloodline library folder "Clips/xQc"                          # makes it, and Clips too. Fine if it's there already.
bloodline library import ~/Downloads/rain.wav --folder Audio
bloodline library move "$src" "Clips/xQc"                     # or the task's ID. All versions go along. / takes it out again.
bloodline library remove-folder "Clips/Old"                   # only if it's empty
```

### Asset instructions and tools

For separate deliverables, start one task per output. Start independent jobs without waiting for the others. For revisions find the asset ID and use `task iterate` in the original video folder. Include the requested dimensions, timing, voice and any reference paths. Use MP4 for a game clip or reaction, PNG for a game still, MP3 for narration and WAV or MP3 for a sound effect.

Every start and iteration includes the current `~/.bloodline/AGENTS.md` (or `$BLOODLINE_CONFIG/AGENTS.md`), then this video's `library/AGENTS.md`, then the request. Both files are optional regular UTF-8 files up to 32 KiB each. They're sent to the task agent. Keep secrets out and review instructions from other people before launching. Library instructions are hidden from the asset list.

**Inside an asset thread**, use the absolute tool path in the message as `$tool` and the exact primary filename including its directory as `$output`. Do not start another task. Examples for separate jobs follow.

```sh
"$tool" capture waddle 300 --output "$output"
"$tool" capture waddle 300..600 --size 1080x1920 --clean --final --output "$output"
"$tool" reaction "A streamer gasps and breaks into a grin" --aspect 9:16 --seconds 5 --output "$output"
"$tool" narrate "Watch the last penguin." --voice Rachel --output "$output"
```

- Capture runs Vibe Party's `./slop capture` in `$BLOODLINE_GAME` (default `~/.t3/projects/slappy-hand-game`). Use ticks at 60 Hz, `300..` through the end, optional `--seed`, `--seat 0` to `3`, `--clean` to hide overlays, `--phone` for landscape touch layout or `--size` for explicit dimensions. Use `--final` for release captures.
- Reactions use Seedance 2.5 draft at 480p, 4–30 seconds (default 5), default 16:9, silent unless `--audio`. Narration uses ElevenLabs Turbo v2.5 with a voice name or ID, default Rachel. Both spend fal credits. Use only when requested. The helper reads `FAL_KEY` or runs the user's private `fal-key` executable in the global config folder. Never print the key. Preserve the request ID and any draft ID in your reply. Check a failed job before retrying to avoid duplicate charges.
- **Sound effects come from Codex's sound generation**, never from fal or `$tool`. The message to every asset thread says so, on each start, iteration and retry, so a request only has to describe the sound: `bloodline task start "A short wooden knock, dry, no music" --output knock.wav --label Knock --at 3`. Inside the thread, use Codex's `generate-audio` skill with the Sound plugin's `generate_audio` tool. An agent that isn't Codex, or doesn't have the tool, runs `codex exec` with the brief. Submit each sound once and check an unclear job before another. Keep takes and the tool's other files in a temporary folder, since every file in the output folder becomes an asset, and convert the result to the format of `$output`. If Codex can't make it, stop and say why. Narration stays with `narrate`, and a capture or reaction keeps its own sound.
- Verify the output and report any failure. Never write to an earlier version or substitute a different provider.

### Start an asset's task and place it at once

When somebody asks for an asset in a video, decide where it goes and start it there, all in one command. It answers in a fraction of a second, whatever T3 is doing.

```sh
bloodline task start "A streamer gasps, 9:16" --output reaction.mp4 --label Reaction --size 1080x1920 --at 3 --length 2.5 --track front --id reaction --json
bloodline set reaction scale=0.4 x=300 y=-500
```

- The picture shows a box that says "Reaction [Placeholder]" with a loading sign and the time so far, exactly where and as large as the file is going to be. The block says it too. Move, trim, split, scale, fade and copy it like any other block. The file takes all of that over.
- `--at` places it, and `--length`, `--track` and `--id` work as in `add`. Without `--length` it's 4 seconds. `--label` is what people read, and comes from the filename otherwise. `--size` gives the proportions if they aren't the video's. The JSON has the block's name in `clip`. If there's no room, nothing is started. `--folder "Clips/xQc"` files it there in the library, and `--if <token>` starts nothing if the [timeline has changed](#several-edits-as-one-step).
- Start every asset of the video like this, one after the other, then go on with cuts, titles and sound. Leave out `--at` for replacements, library-only assets or when you cannot tell where it belongs.
- **When it arrives, make it fit.** Run `bloodline task wait "$id" --json` as a background command. It ends when the task is finished, or when it has a question (see [below](#questions-models-and-recovery)). `blocks` has each block's `length` and its `file`'s length. Keep the block's timing for pictures and clips, and use `bloodline set reaction from=1` if another moment of the file is better. For narration the voice sets the pace: give its block the length of the file and move what belongs to it. If a file ends early, shorten the block or fill the gap. `state` says so as well.
- **If it fails**, the block stays and says why. `bloodline task retry "$id"` or the Retry button does the same version again.

### Questions, models and recovery

All of this happens in Bloodline. Don't send the person to T3 Code for it.

```sh
bloodline task show "$id" --json                      # status, question, error, reply and model of each version
bloodline task answer "$id" "The blue one, no text"   # the same version goes on
bloodline task model                                  # what new tasks use, and models that T3 Code used lately
bloodline task model claudeAgent claude-sonnet-5-5    # from now on, for the tasks of all videos
bloodline task retry "$id"
bloodline task retry "$id" --provider codex --model gpt-6-luna    # another model for this task alone
bloodline task stop "$id"                             # give up on a try that's stuck, then retry
```

- **Status.** `task list`, `task show`, `library` and `state` say how tasks are doing. `starting` and `running` are at work, `waiting` needs an answer, and `completed` and `failed` are finished.
- **A question** is in `question` of the version, and in `placeholders` of `state --json`. Answer it yourself if the request or the video settles it, and otherwise ask the person here and pass on what they say. Then wait again with `task wait`. A task with a question can't be iterated.
- **A person** does the same in the window. **Answer** on the block, or **Details** in Library, shows the question with a field below it. The same panel has the error, the model, **Try again**, **Stop this task** and **Another version** (see [In the window](#in-the-window)).
- **No model is chosen** means that neither Bloodline nor T3 Code has one. Models cost differently, so ask the person which one, unless they've said. Set it with `task model`, then retry what failed. The choice lasts, and `task model default` leaves it to T3 Code again. A wrong name fails, and the error in `task show` lists the names that this provider has.
- `task model` also lists what each provider offers right now. T3 Code only names the first eight of each, and `more` says how many are left out. Those work too, if you know the name.
- **Stuck.** `task stop` marks the version as failed here, and `retry` begins in a new thread with an output folder of its own, so what the old agent still writes arrives nowhere. T3 Code's command can't interrupt an agent, so that thread may go on for a while and cost something.
- `--provider` and `--model` go together and work with `start`, `iterate` and `retry`. The task keeps them. A thread can't change its model, so `iterate` and `retry` go on in a new one, with the first request and the earlier versions.
- `--effort` goes with those two and says how hard the model thinks: `bloodline task start "Advise on the titles" --provider claudeAgent --model claude-opus-5-6 --effort xhigh`. Claude and Codex have `low`, `medium`, `high`, `xhigh` and `max`. Each model has its own levels, and a wrong one fails like a wrong model. `job` takes it too. The task keeps it until it gets another model. Use it only when somebody asks for a certain effort. Without it the model thinks as it usually does.
- **One exception:** a `waiting` version without a `question` is a permission, or a question asked with T3 Code's own tool. T3 Code's command can't answer those, so give the person the `link` from `task show`. In the window it's the button **Open in T3 Code**. Or stop the task and retry it.
- **One T3 project** has the tasks of all videos. It's called Bloodline and lies in `~/.bloodline/t3`. Threads are named after their video, and the files go to that video's `library/`. If agents may only write inside their T3 project's folder, choose the one that has all the videos in it: `bloodline task project ~/Documents/Videos`. `task project` says which it is, and `task project default` goes back. Tasks that have a thread stay where they are.

More about the agent and its files follows. Give the agent arbitrary instructions, including the source, desired format and timing where relevant. It can generate or retrieve assets using its own tools and permissions. For example, to extract a shot from footage already in this project, run

```sh
bloodline task start "Extract seconds 12 through 15 of media/walk.mov with its sound" --output walk-cut.mp4 --json
```

- This starts a visible thread in the running T3 Code. The command returns while the work continues. Bloodline uses `~/bin/t3` unless `BLOODLINE_T3` overrides it.
- Give one primary filename without folders in `--output`. Omit it for a text task and the reply becomes `result.md`. **If you are the agent of such a task**, write the primary file and any extra files directly into the absolute output folder in the prompt, because the T3 project's folder is shared by all videos. Leave the timeline and earlier versions alone. If you can't go on without a decision, don't use a question tool. Leave out the primary file and end your reply with a line that begins with `BLOODLINE QUESTION:`, followed by the question and its choices. The answer is your next message.
- Save the returned `id` as the asset ID. Use it for Bloodline task commands. The last entry of `versions` gives the `status` and the reserved project-relative `src`. Keep that exact path. The status begins as `starting`. Once T3 has the job it's `running`, and `task show` has the `threadId`, `runId` and link.
- In `library --json` a version that's `loading` also has `state` (`starting`, `running` or `waiting`) and `age` in seconds. `request` is the first line of what was asked for, a `waiting` one its `question`, and a `failed` one its `error`. The newest assets come first, then files without a task.
- The editor collects results automatically. With it closed, run `bloodline task list --json` or `bloodline task show "$id" --json` to refresh. Tool and render waits stay `running` and show elapsed time in the editor. For `waiting`, use `task answer`. For `failed`, inspect the version's `error` or `reply`, then use `task retry`. If a temporary connection problem appears in `notice`, retry the status check before starting duplicate work.

### Place, compare or revert

If the request is only to generate an asset, leave it off the timeline. Verify its version is `completed` and the library shows the expected file as `ready`. Inspect the output and report its path. An unplaced asset never blocks export.

To place a version later, whether it has arrived or not, set `src` to the returned version path and run

```sh
bloodline state --json
bloodline add "$src" --id walk-cut --at 3 --length 3 --track front
```

`bloodline state --json` lists what's missing in `placeholders`, with `src`, `task`, `label`, `status`, `age` in seconds and `error`. `loading` has only the paths still being made that a block shows. Pending blocks default to four seconds and keep the chosen timing when the file arrives. Stills show placeholders and name them. `check` and `export` refuse them, so do that when everything has arrived.

After Bloodline collects and saves a successful result, its T3 thread moves to settled history. Pinned and snoozed threads keep their place. Running tools, failed tasks and questions stay active. A temporary `settlementPending` on a completed version means Bloodline will retry settlement on refresh. The output is ready to use. `task iterate` resumes the conversation with its history intact.

After the run finishes, use the original project folder on this Mac to resume the same thread. Set `id` to the asset ID from the start response.

```sh
bloodline task iterate "$id" "Make the same shot brighter" --swap --json
```

With `--swap` every pinned block of this asset goes on showing the old version, marked **Updating**, and changes over when the new one is there. That's one undo step. Use it whenever somebody wants the asset in their video changed. In `state` such a block has `next`, and `bloodline set walk-cut next=` calls it off. An update on its way doesn't stop an export, but `check` mentions it.

Each iteration reserves a separate version. Without `--swap` nothing on the timeline changes. Compare them with their play buttons in Library, or place both for review. To switch just the chosen block, read `bloodline state` again, then use `bloodline set walk-cut "src=$new_src"` with the new version's exact path. Use `bloodline set walk-cut "src=$src"` to restore the original. Without `--swap`, another version never switches a pinned block. Live Blood links follow the shared source as described below.

### Editable Blood assets

Use a `.blood` asset for a reusable scripted block. Read [scripts.md](scripts.md) first. Import a script, save one directly in `library/`, or run a task with `--output card.blood`. In `bloodline library --json`, `source` is the shared editable file and `src` is the entry to place. For a loose script they start out as the same path. Use the returned version path for a task.

```sh
bloodline library source library/card.blood
bloodline library check library/card.blood
bloodline add library/card.blood --id fixed --at 0 --length 3
bloodline add library/card.blood --id follower --at 3 --length 3 --live
```

- **Change the asset** by editing the path printed by `library source`. Run `library check` on the entry to compile and sample the shared script even before placing it. A task's numbered version files are snapshots. Keep them intact. A new iteration updates a clean shared file and preserves hand edits with a notice.
- **Pin or follow**. Plain `add` pins a snapshot, including a pending task version. Only `--live` follows shared saves. `bloodline pin follower` freezes the current script. `bloodline link fixed` follows the shared source instead. The clip's `asset` in `state --json` is its shared path. Its `src` is what actually renders. Equal paths mean live.
- **Change just one block** with `bloodline set follower "Name=Ada"` for a control it exposes. For a code change, run `bloodline override follower` and edit the private path it prints under `clips/overrides/`. Never edit a shared path for a block-only request. Linking again leaves the override file available for undo.
- After saving, run `bloodline check` and inspect a still. On a failed reload, the open editor can still show the previous good render. Read the error in `check` or `state`, fix the indicated file and recheck. A visible picture alone doesn't mean the new code worked.

## The timeline

```sh
bloodline add ~/Desktop/walk.mov --at 0                 # copies it into media/
bloodline add media/walk.mov --at 8 --from 12 --length 3   # three seconds of it, from second 12
bloodline split walk --at 3.2
bloodline trim walk --end 2.8                           # or --start, or --length
bloodline move walk-2 --at 2.8 --track T1
bloodline remove walk-3 --close                         # and moves up what follows
bloodline remove walk run title                         # several at once, as one step of undo
bloodline set walk opacity=0.8 scale=1.2 x=-200 speed=1.5 fade_in=0.3
bloodline undo
```

- The first track is in front. Clips on one track can't overlap: put something on top with `--track front`, or on another track.
- A refusal says why and what would work. Nothing was changed then.
- Change several values of one block, track or video with one `set`. If one of them is wrong, none is changed. For several blocks, use [`do`](#several-edits-as-one-step).
- `bloodline replace walk media/run.mov` puts other media into a block, as **Replace** in the library does. Its cut, place, effects and sound settings stay, and so does the in-point if it fits. `--from 3` begins there instead. A video or picture replaces either, and a sound replaces a sound. Too little media is refused. An asset that's still loading changes over when it's ready.
- To lower game sound, find the clip ID with `bloodline state`, then use `bloodline set game volume=-6` if its ID is `game`. This sets an absolute level in dB from -60 to 24. Use `bloodline set game volume=3` to boost it or `bloodline set game volume=0` to restore the original level. This works for sound files and audio embedded in footage. Other clips stay as they were. Mute is separate (`bloodline set game muted=false` to unmute). Check the mix with `bloodline levels`.
- For three repeated narration blocks with IDs `one`, `two`, `three`, leave the first at 0, then use `bloodline set two pitch=0.5` and `bloodline set three pitch=1`. These are absolute semitone offsets from −24 to 24. Use `pitch=0` to reset. This works on sound files and audio in video without changing speed, cut times, duration or source files. Preview and export use the same shift. In `state --json` read the first enabled `pitch` effect's `set.semitones` (0 if no enabled pitch effect). Setting pitch updates that effect or adds one when needed. Bypassed effects stay bypassed.
- A block has the values `start`, `length`, `from` (where in the file it begins), `speed`, `x`, `y`, `scale`, `turn`, `opacity`, `fade_in`, `fade_out`, `volume` (dB), `pitch` (semitones for sound and video), `muted`, `id`, `src`, `track` and `next`. At `scale=1` footage is as large as it fits into the video. A track has `volume`, `muted`, `hidden` and `id`: `bloodline set T1 volume=-6`.
- `bloodline copy walk --at 6` makes a second one. `bloodline track add front --id titles`, `track move T2 1` (1 is in front) and `track remove T2` change the tracks.
- With the project open, `bloodline seek 2.5`, `play`, `pause`, `select walk`, `undo 2` and `redo` work as in the window. `select walk run` selects several clips together, as a box in the timeline does, and `select` alone selects nothing. In `state --json`, `selection` lists every selected clip or track. `selected` has the only one, and is empty if there are several. What's selected there stays selected while you edit, also when you add a block.
- A hit on a cut: `bloodline fx walk add punch amount=0.09 seconds=0.15` lets a block begin 9% larger and settle to its size. `x` and `y` are the point that stays where it is, in pixels from the middle of the video. The other effects for pictures are `color`, `blur`, `glow`, `shadow`, `grain` and `greenscreen`. `bloodline effects` has all of them with their knobs.
- Times are kept to the frame. Give a cut at frame 481 of a video with 60 fps as `8.0167`, and it's on that frame.
- A script that has to come exactly with a cut or a beat: put its block there, and let the script begin at `p.t = 0`.

### Several edits as one step

```sh
token=$(bloodline state --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
bloodline do "track add front --id Clips" "add library/a.mp4 --at 0 --track Clips" 'set title "Title=Day one"' --if "$token"
```

- `do` takes edits of the timeline, each in quotes as you'd type it: `add`, `new`, `move`, `copy`, `trim`, `split`, `remove`, `set`, `replace`, `fx`, `track`, `link`, `pin` and `override`. They happen in this order and are **one step of undo**. If one can't be done, none is, and the answer says which.
- `token` in `state --json` stands for the timeline as you read it. Every edit takes it as `--if`, and is refused if somebody has changed something since. Then read the state again and think again about your edit. Use it whenever an edit depends on what you read, and always if you work in the background.

## Sound

Every clip, every track and the whole video has a list of effects, from first to last. `bloodline effects` has all of them with their knobs.

```sh
bloodline fx voice add highpass                         # rumble
bloodline fx voice add compressor threshold=-22 ratio=3
bloodline fx music add duck                             # quieter while anything else can be heard
bloodline fx video add loudness                         # as loud as others on the web
bloodline fx video add limiter
bloodline fx voice                                      # lists them with their numbers
bloodline fx voice set compressor ratio=4
```

- `duck` goes quiet for every track that doesn't duck itself. If there's music on two tracks, give both of them `duck`, or one holds down the other. Footage with a sound of its own counts too: `set walk muted=true` if nobody needs that.
- Clean a voice in this order: highpass, gate if the room is noisy, compressor, then eq.
- You can't hear it, so measure. `bloodline levels` says how loud each track and the whole video are. A voice at about -18 LUFS, music 10 to 15 below that while somebody speaks, and the whole video at about -16 with its loudest moment at -1 dB suit most things on the web.
- Tell the person that you measured it and haven't heard it.

## In the window

For agents who see the screen and use the mouse. Files and commands are faster and exact, so use those if you can.

- The row at the top has a tab for each project. A yellow note says how many of its assets are loading or how many background tasks are at work, another how many questions they have, a green one that they're ready or done since somebody last looked, and a red one that some failed. Click a tab to go there and its × to close it. **+** (Command-T) opens a folder in a new tab, and an empty folder becomes a new project. The button beside it (Shift-Command-D) duplicates the project into a new tab.
- Command-W closes the tab, Control-Tab and Shift-Command-] go to the next one, Shift-Command-[ to the one before, and Command-1 to 9 to the one with that number (9 is the last). These work from the terminal too. An exporting tab can't be closed. The tabs come back when the window is opened again.
- Drag the speaker slider beside the clock to change playback volume from silent at the left to 100% at the right. It starts at 100% each session and applies to all tabs and Library previews. It leaves the project mix, `levels`, undo and exported audio unchanged.
- The timeline is below the picture, and every block has its name on it. Drag the middle of a block to move it, and its last few pixels at either end to trim it. It snaps to other blocks and to the playhead, and N turns that off and on.
- To select several blocks, press on an empty place of the timeline, between or below the blocks, and drag a box over them. Every block it touches is selected, on all tracks, also when you scroll while you draw. Backspace deletes them together, Shift and Backspace also closes their gaps, and one Command-Z brings all of them back. Escape while you draw keeps the earlier selection. A click on an empty place selects nothing. Dragging or trimming one of several selected blocks changes only that block and selects it alone, and the Inspector, volume and other buttons for a block need a single one.
- **Tasks** (Command-K) has the [background tasks](#background-tasks) of the project in front. Its button always says how they are.
- Command and L opens Library. **New asset** opens a form there: write what it should be, choose Picture, Video, Sound or Script, and press Return or **Create asset**. That starts the same background task as `task start` and closes the form. Escape or Cancel closes it too and keeps the words. The file is a png, mp4, mp3 or blood, with a name made from the request. Nothing goes on the timeline unless somebody presses **Only in the library for now**. It then says **Place it at the playhead**, and a placeholder of four seconds stands there while the asset is made. **Change model** lists the models to choose from for all new assets. If you can run commands, use `task start`, which can also place it and takes a model and a filename.
- For sharing in the editor, open **Library → This project** and choose **Make global** on a loose file or any version of a task, including a running one. This shares all versions, companion files and future versions of that task across this Mac's tabs. The originating project keeps its folders, task, thread and editable source. Retry or revise there. Keep that folder in place. From the terminal it's `bloodline library global <src>`. `library --json` still lists only this project, and `library global --json` what others share.
- In the destination tab, choose **Library → Global**, match the originating project and version, set the playhead and choose **Add at playhead**. Previewing a ready global row caches its file in the receiving project without placing a block. An unfinished version gets a placeholder immediately. Cross-project placements pin local copies as files become available. They do not follow edits to the original. A script that depends on other project files may need those files separately.
- To change one shot, select its timeline block, even if its source is outside Library. In Library click **Replace** beside a video or picture for a visual block, or a sound for a sound block. Ready media switches immediately. [Loading local assets reserve the block](#replace-an-existing-shot-while-its-asset-loads). This keeps the block ID, start, length, track, speed, framing, effects and audio settings. Embedded audio comes from the new file. Other blocks stay untouched. Switching sources clears any pending swap on this block. Command-Z restores it all.
- **Replace** keeps the old in-point if it fits, otherwise starts at zero. Pictures start at zero. For a specific start, play the candidate, pause with Space and scrub or step with the arrows. Above the rows choose **Replace at …s**, or **Set in at …s** for the current file. Leave at least the block length times its speed after that point. If there is too little media, the edit is refused. Choose an earlier point or a longer file. Success closes preview and shows the start of the cut. Use **Scale −/+** in Library and drag in the picture to reframe, then play through both cuts.
- To transfer edited timeline media, select each ready video, picture or audio block in the order wanted and click **Queue shot** in Library each time. In the receiving tab set the playhead, open Library and click **Paste N in a row**. This adds one front track with gapless cuts in queue order. Clip source offsets, duration, speed, transforms, effects and clip audio settings travel with them. Track and master settings stay with their projects. Only the current cut transfers, excluding pending replacements. **Clear** discards the queue. Successful paste clears it too. Undo and redo act on the whole row. The queue lasts for this window session.
- In Library, choose **New folder**, type a name and press Return. Click a folder to enter it, **Up** for its parent or the path for the library root. To organize an asset, choose **Move**, open or create the destination and choose **Move here**. All versions and companion files travel together. **Remove empty folder** appears inside an empty folder. **New asset** uses the open folder. What's imported or started from the command line appears at the root, or in its `--folder`.
- Folders leave every source path and timeline placement intact. `library --json` lists the whole project and includes `folder` for filed assets, e.g. `Audio/Bells`. Keep using the returned `src` as-is.
- **Import** (the arrow into a tray) brings files into the open folder. **Details** on a row opens that asset in Library, and **‹ Library** goes back. It has the request, the agent's reply and the text of a written answer. A question has a field and **Send answer**. A failed one has its whole error, **Change model** and **Try again**, and a running one **Stop this task**. **What should be different?** makes another version, and blocks that show the asset change over to it unless **Blocks keep the version they have** is chosen. The version buttons open earlier ones, which can be played and placed.
- Details of a global asset from another project only show how it's doing. **Open it in …** goes to that project, where it can be answered, tried again or changed.
- The newest assets come first. One that's being made says what was asked for and **Generating** with the time so far, **Has a question** or **Needs you in T3 Code**. A failed one says why.
- The play button in a ready row (an eye for a picture) shows that asset in the place of the video, without adding it to the timeline. Below it are play and pause, a line to drag through it, the time and **Close**. Space pauses, the arrows, Home and End move in the asset, and Escape closes it. A script plays for four seconds with its controls as written. The blocks, the playhead and undo stay as they were.
- Until a file is read it says **Loading**, and one that can't be played says why. Press its play button again to try once more. The preview closes when somebody plays the video, moves its playhead (`play`, `pause` and `seek` too), or goes to another tab. `state --json` has it in `preview`: `src`, `at`, `length`, `playing`, `ready` and `error`, or null. `still` always draws the video. Don't `seek` or `play` while somebody is watching an asset.
- Click a ready filename to reveal it in Finder. Add at playhead places a ready or loading version. With its block selected, Replace on another version switches that block. **Retry** on a failed block, or **Retry task** in Library, does a failed version again. **Answer** on a block, or **Answer task** in Library, opens the question in Library.
- Command-I or **Inspector** in the bar opens a panel on the right for the chosen block or track, or for the video if nothing is chosen. A block has its script's controls, time, place, scale, turn, opacity, volume, pitch, fades, effects and name. Type a value and press Return, or press − and +. A script's mistake stands there in full. **Ask an agent** makes a changed copy as a new asset, and the block goes over to it when it's there. A track has its name, volume, effects and order. The video has its size, frames per second, effects, new tracks, **Check project** and **Measure loudness**. Each change is one undo step.
- For Blood assets, **Edit asset** opens the shared file and **Add live** follows its changes. With a block selected, **Edit block** opens a local override. **Pin** freezes a live link and **Link live** reconnects it.
- Click **Terminal** above the tracks or press Command-J. A zsh shell opens below the timeline in the project's folder. Type `bloodline state` and press Return to see what's open. Ordinary shell commands work here too.
- Up recalls a command, Command-V pastes, and Control-C interrupts. Scroll to read earlier output. Drag the zsh bar to resize. Command-J hides the pane and leaves the shell running. After `exit`, press Return for a fresh shell.
- Click the timeline before using editing keys. While the terminal has focus, keys go to the shell.
- A press on a block chooses it. The keys below work on the chosen one.
- Click a sound or video block, then use **Clip volume** above the timeline. Press Space to listen and click **−** or **+** for 1 dB per click. **Reset** returns to 0 dB. Click the speaker to mute or unmute without losing the level. Command-Z undoes one click.
- Beside **Clip volume**, use **Pitch** − or + for 0.5 semitone per click. The readout is in semitones (st). Its **Reset** restores 0. For finer changes type a value in **Inspector → Sound → Pitch (st)** and press Return. Command-Z undoes and Shift-Command-Z redoes.
- Space plays. Left and Right go one frame, with Shift ten. S splits at the playhead. Backspace deletes, and Shift with it closes the gap too. Command and Z undoes. Command and D makes a second one, Command and N a new script, and Command and E exports. **Export** in the bar does that too, shows how far it is and can be pressed to stop. Afterwards **Watch the exported movie** beside it plays the file in the window.
- A green flash means that a script reloaded, and a blue one that a clip was changed from outside. A red block has a mistake, which is written on it.

## Before you say that it's done

For timeline edits, verify the following before finishing. For library-only work, verify the requested asset itself as described above.

1. `bloodline check` says "All is well", and `bloodline state` shows nothing that surprises you.
2. You've looked at stills from every clip that you touched, and at the moments where one goes over into the next.
3. `bloodline export` writes the movie next to the project. It refuses if `check` would find a mistake, waits for films, and says how loud it came out. Only export when somebody asked for the file.
