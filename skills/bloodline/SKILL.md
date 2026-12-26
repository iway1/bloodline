---
name: bloodline
description: Make and edit videos in Bloodline, a Mac video editor whose timeline blocks can be Blood scripts that reload the moment they are saved. Use when asked to make, cut, animate, title, score or export a video in a folder with a project.json from Bloodline, to write or change a .blood clip, to fix or mix its sound, or to work in the open Bloodline window.
---

# Bloodline

A project is a folder: `project.json` is the timeline, `clips/*.blood` are blocks that a script draws, `media/` is footage and sound, and `films/*.blood` are the few blocks in real 3D. People often watch in the open editor while you work. They see every change as it lands, and each one can be undone.

If `bloodline` isn't a command here, try `~/.local/bin/bloodline`, or `target/bloodline` in the folder that Bloodline was built in.

## How to work

1. `bloodline state` shows tracks, clips, times and mistakes. Do this first, and again before you move things, because somebody may be editing too. `--json` gives the same for programs.
2. Change something: a script, or the timeline with a command.
3. `bloodline check` waits until every script is compiled, runs a few moments of each and says what's wrong and where. It ends with 1 if anything is. A script usually takes 0.2 seconds.
4. **Look at it.** `bloodline still look.png --at 2.5` waits for your last save and writes that frame. `--at 0.2,1.5,2.9` puts several frames into one picture, which shows how something moves: take a clip's beginning, its middle, and just before it ends. Open the picture. A script that compiles can still look wrong. If the answer says MISTAKE, the picture shows the version before yours.

Times are seconds on the timeline, or `0:02.15` for minutes, seconds and frames. `+0.5` and `-0.5` are relative.

## Scripts

Run `bloodline help script` before you write one. It's short and lists everything that a script can draw with. Blood is a new language that you probably don't know: copy the style of what's there and don't guess at syntax.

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

- `bloodline new cup --film` makes `films/cup.blood`, which works, and puts it on the timeline. Start from that, and read `bloodline help film` first.
- `bloodline check` waits for a small draft, usually 10 to 20 seconds. `bloodline state` says how far the full picture is.
- The block goes on with the old movie until there's a new one. Get the shapes, the camera and the timing right on drafts, and don't wait for the full picture in between.
- Films of a project from somewhere else don't run before somebody allows it, because a film can do anything on this computer. Ask the person, and read the film first. They can press **Let its 3D films run**, or you run `bloodline allow` after they said yes. Never press it yourself without asking.

## Project library and background tasks

Run `bloodline library --json` to see available files, including loading versions. Put finished files directly in this project's `library/` or run `bloodline library import <file>` for a collision-safe copy. Neither changes the timeline.

```sh
bloodline task start "Make a blue card with a gold border" --output card.png --json
bloodline task list --json
bloodline task show <id> --json
bloodline task iterate <id> "Use a thinner border" --json
```

- Start takes arbitrary instructions. It registers this video folder with the running T3 Code and returns after starting a visible thread. Use the project's default model or pass `--provider <id> --model <slug>` together. The CLI is `~/bin/t3` or `BLOODLINE_T3`. Tasks use the agent's own tools and permissions.
- Give one expected filename with `--output`. For a text task omit it and the reply becomes `result.md`. If you're the background agent, put the finished files directly in the absolute output folder in the prompt, even if T3 opened a separate checkout. Don't edit the timeline or previous versions.
- The returned `id` identifies this asset and its task. `controller` and `threadId` identify the agent. Each entry in `versions` has a `src` and a `status`. Use the last entry for the new version. Check `task show` to collect results with the editor closed, inspect failures or find the thread link. Answer waiting requests in T3 Code. A temporary connection error can be retried.
- Placement is optional. Read `bloodline state` first. Use the exact project-relative `src`, even while loading, e.g. `bloodline add library/<id>/v1/card.png --at 3 --length 2 --track front`. Pending blocks default to four seconds. Their timing stays fixed. `state --json` lists loading paths. Check and export need placed assets to be ready.
- For changes, iterate from the original project folder on this Mac. This resumes the same thread and keeps each output separate. Compare the files, then explicitly switch just the chosen block with `bloodline set card src=library/<id>/v2/card.png`. Set its earlier path to revert. A new version never switches a placed block by itself.

## The timeline

```sh
bloodline add ~/Desktop/walk.mov --at 0                 # copies it into media/
bloodline add media/walk.mov --at 8 --from 12 --length 3   # three seconds of it, from second 12
bloodline split walk --at 3.2
bloodline trim walk --end 2.8                           # or --start, or --length
bloodline move walk-2 --at 2.8 --track T1
bloodline remove walk-3 --close                         # and moves up what follows
bloodline set walk opacity=0.8 scale=1.2 x=-200 speed=1.5 fade_in=0.3
bloodline undo
```

- The first track is in front. Clips on one track can't overlap: put something on top with `--track front`, or on another track.
- A refusal says why and what would work. Nothing was changed then.
- Change several things at once by writing `project.json` yourself. `bloodline help file` shows what's in it. The editor takes it over at once and flashes what changed.
- A script that has to come exactly with a cut or a beat: put its block there, and let the script begin at `p.t = 0`.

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

For agents who see the screen and use the mouse. Files and commands are faster and exact, so use those if you can, also by typing them into Terminal.

- The timeline is at the bottom, and every block has its name on it. Drag the middle of a block to move it, and its last few pixels at either end to trim it. It snaps to other blocks and to the playhead, and N turns that off and on.
- Command and L opens Library. Click a ready filename to reveal it in Finder. Add at playhead places a ready or loading version. With its block selected, Replace on another version switches that block. For other commands, open Terminal, go to the project's folder and use `bloodline`. `bloodline state` says which project is open, and what everything is called.
- A press on a block chooses it. The keys below work on the chosen one.
- Space plays. Left and Right go one frame, with Shift ten. S splits at the playhead. Backspace deletes, and Shift with it closes the gap too. Command and Z undoes. Command and D makes a second one, Command and N a new script, and Command and E exports.
- A green flash means that a script reloaded, and a blue one that a clip was changed from outside. A red block has a mistake, which is written on it.

## Before you say that it's done

1. `bloodline check` says "All is well", and `bloodline state` shows nothing that surprises you.
2. You've looked at stills from every clip that you touched, and at the moments where one goes over into the next.
3. `bloodline export` writes the movie next to the project. It refuses if `check` would find a mistake, waits for films, and says how loud it came out. Only export when somebody asked for the file.
