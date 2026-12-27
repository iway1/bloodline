# Bloodline

A small video editor for the Mac where any block on the timeline can be a script. Save the script, and the block flashes and plays the new version about 0.2 seconds later.

![The editor: a title over a timeline with four tracks](docs/editor.jpg)

- **Your agent edits, you watch.** Agents write the scripts, run commands, or drag the blocks with the mouse. You see every change as it happens, and play it whenever you like.
- **Everything an editor needs.** Tracks, clips, trimming, snapping, undo, playback with sound, export to mp4.
- **Blocks are code.** Scripts are [Blood](https://blood-lang.org), a fast new language. If one has a mistake, the last good version goes on, and the block says what's wrong and in which line.
- **Mix the sound.** Compressor, EQ, ducking, noise gate, reverb, loudness and more, on every clip, every track and the whole video.
- **3D in the background.** A block can also be a whole [Bloodshot](https://github.com/anomalyco/bloodshot) film with real light and reflections. A draft is there after 10 to 20 seconds, and the full picture when it's done.

## Install

You need a Mac with Apple silicon, macOS 15 and Xcode's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/iway1/bloodline.git
cd bloodline
./setup
./install
bloodline example
```

`./setup` fetches Bloodshot and Blood into this folder and builds everything, which takes one to three minutes. `./install` puts Bloodline into Applications and the skill where your agents find it. Leave the folder where it is: the editor compiles your scripts with what's in it.

## Make something

```sh
bloodline create my-video
bloodline my-video
```

`bloodline new hello` makes a new block and its script, `clips/hello.blood`. Every time that's saved, the block reloads. A script is one function that draws one moment:

```blood
namespace hello

pub fn draw(mut p: bl.Pen) {
    let words = p.words("Words", "Hello")
    let come = bl.out(p.ramp(0.0, 0.5))
    p.text(words, x: p.w * 0.5, y: p.h * 0.5 + (1.0 - come) * 80.0, size: 200.0, align: .Center, color: bl.WHITE.fade(come))
}
```

`p.words`, `p.color`, `p.number` and `p.toggle` can be changed without the code: `bloodline set hello "Words=Good morning"`. `bloodline help script` lists everything that a script can draw.

Click **Terminal** above the tracks or press **⌘J** to open a shell below the timeline. It starts in your project folder. Try `bloodline state` and press Return. Control-C interrupts a command. Drag the zsh bar to resize the pane, or press ⌘J to hide it and keep the session running.

Click the timeline to use the editing keys again.

Press **⌘I** for the **Inspector**. It has every value, script control and effect of the chosen block or track, and the size and frame rate of the video if nothing is chosen. **Ask an agent** has a block changed by one. **Export** in the bar writes the movie, and the button beside it plays it.

## Several videos at once

Every project you open is a tab in the same window: its own timeline, playhead, undo and terminal. Press **⌘T** or run `bloodline open other-video`. A tab shows how many of its assets are still loading and turns green when they're ready, so you can cut one video while others generate. The tabs are there again next time.

**⇧⌘D** duplicates the whole project into a new tab, for another version of the same video. In a shell it's `bloodline create version-b --from my-video`.

Agents work in any tab without taking yours away. Only the few tabs used last keep compilers in memory, so many can stay open.

| Key | |
|---|---|
| Space | play or stop |
| ⌘T, ⌘W | open a project in a tab, close the tab |
| ⌃Tab, ⌘1 to ⌘9 | the next tab, or the one with that number |
| ⇧⌘D | duplicate the project into a new tab |
| Left, Right | one frame, or ten with Shift |
| S | split at the playhead |
| ⌘L, ⌘I, ⌘J | library, inspector, terminal |
| Drag from an empty place of the timeline | a box that selects every block it touches |
| Backspace | delete what's selected, and close the gaps with Shift |
| ⌘Z, ⌘D | undo, duplicate |

## Share between tabs

Open **Library** (⌘L) and click **Make global** beside a file or a generating asset in **This project**. In another tab, open **Library → Global**, find the original project and version, and click **Add at playhead**. All versions of that task appear together. A pending block fills in when ready. Keep the original project in place for browsing and unfinished work. Finished placements have their own local copies.

For edited gameplay, select each timeline block in the desired order and click **Queue shot** in Library. Switch tabs, set the playhead, open Library and click **Paste N in a row**. One undo removes the whole new track.

## Project library

Press **⌘L** to browse this video's assets. **New asset** makes one: say what it should be, choose picture, video, sound or script, and an agent makes it in the background while you go on editing. Its row shows the time so far, then the finished file, or why it failed and a button to try again. It can stand on the timeline at once, and **Import** brings in files that you have.

**Details** has everything about one asset: its request, its agent's question with a field for your answer, the model, **Try again**, **Stop this task** and **Another version**.

Press the play button beside a finished asset to watch it right there, in place of the video. The timeline stays as it is, and **Close** or Escape brings the video back. Click the filename to reveal it in Finder, or **Add at playhead** to place a ready or loading version. Select a block and click **Replace** on another version to compare them. Undo restores the previous version.

```sh
bloodline library import ~/Desktop/sky.mov
bloodline task start "Make a sunset color card" --output sunset.png
bloodline task list
bloodline library
```

These tasks use a running T3 Code and `~/bin/t3`. Those of all videos are in one T3 project, and the files stay with their video. `bloodline task model` shows and sets the model that they use. If a task has a question, press **Answer** on its block and type the answer there, or use `bloodline task answer <id> "..."`. Use `bloodline task iterate <id> "Make it dusk"` for another version in the same thread. With `--at`, a placeholder is on the timeline and in the picture at once, so editing goes on while the asset is made. See [the skill](skills/bloodline/SKILL.md) for placement and version paths.

### Background tasks for larger jobs

**Tasks** in the bar (⌘K) hands a whole job to an agent: find five clips and file them in a folder, make a first cut, or spread clips out in a new video. It works in the background until it's done, starts a task of its own for each asset, and edits the open project like you do, with undo. The button and the project's tab say when it's working, has a question, failed or is done, and the panel has its report.

```sh
bloodline job start "Find five rain sounds and file them in Audio/Rain" --label "Rain sounds"
bloodline job list
bloodline job stop <id>
```

### Instructions for asset threads

Write defaults in `~/.bloodline/AGENTS.md` and per-video preferences in `library/AGENTS.md`. Bloodline sends both on each task start and revision. Keep secrets out of these files. For example, a video can specify “Use vertical shots and narrate in Rachel's voice.”

```sh
bloodline task start "Capture Waddle ticks 300..600, clean vertical" --output play.mp4
bloodline task start "Make a five-second surprised reaction" --output reaction.mp4 --label Reaction --at 3 --length 2.5
bloodline task start "Narrate: Watch the last penguin." --output voice.mp3
bloodline task start "A short wooden knock, dry" --output knock.wav
```

Each thread gets the [asset helper](skills/bloodline/asset.py). Gameplay uses a local Vibe Party checkout with `./slop capture` (set `BLOODLINE_GAME` in the agent environment). Seedance 2.5 Draft and ElevenLabs Turbo v2.5 both use paid fal requests. Set `FAL_KEY` in the agent environment or supply a private executable at `~/.bloodline/fal-key` that prints the key to the helper. Sound effects are made with Codex's sound generation, whichever model the task runs on, so they need `codex` with its Sound plugin. See the [skill](skills/bloodline/SKILL.md) for flags and defaults.

### Editable Blood assets

Import a `.blood` script or request one with `bloodline task start "Draw a title card" --output card.blood`. **Edit asset** opens the shared source. **Add at playhead** pins a version. **Add live** follows saves to the shared source. Select a block and choose **Edit block** for a private copy, **Pin** to freeze it, or **Link live** to follow the asset again. An open editor keeps the last good picture if a reload fails and shows the error on the block.

## For agents

Every new project has an `AGENTS.md`, so an agent that works in its folder knows what to do. `./install` links [the skill](skills/bloodline/SKILL.md) into `~/.agents/skills` for ChatGPT and Codex, and into `~/.claude/skills` for Claude Code.

OpenAI doesn't say whether Skydive reads skills. So tell it once, in ChatGPT under Settings, Integrations, Skydive, Custom instructions. The text is in [docs/skydive.txt](docs/skydive.txt), and this copies it:

```sh
pbcopy < docs/skydive.txt
```

Then ask for what you want: "Open with a title that slides in, cut the walk to three seconds, and duck the music under the voice."

## Is it safe to open somebody else's project?

Scripts can't read files, use the network or start programs: the compiler refuses that, and they run in a process of their own. Films in `films/` are whole programs that could do anything, so those only run once you've allowed it for that project.

## Limits

- 1080p plays at 60 frames a second without missing any. With many layers, in 4K, or while a 3D film renders, playback may skip some. The export has all of them.
- A frame can have 4096 shapes, 64 pictures and 32 different videos. A timeline can have any number of videos.
- It pins one version of Bloodshot, which is young and changes a lot.

[How it works](docs/how-it-works.md) says why it's built this way, and what was measured. `tests/editor.py` tests the real editor, hidden and silent.

MIT licensed. The widths of the letters in `bl/wide.blood` are from Bloodshot, which is [MIT licensed](licenses/bloodshot.txt) too.
