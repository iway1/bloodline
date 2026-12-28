# How it works

## A saved script is on screen in about 0.2 seconds

Compiled together with Bloodshot, a change to a script took 2 to 4 seconds. So a script never sees Bloodshot. It compiles alone, against a small package of our own (`bl/`), and only says what to draw: a list of shapes and words. The editor has Bloodshot loaded all the time, and draws the list.

1. The editor notices the saved file and compiles it (`app/scripts.blood`). Up to three compilers stay in memory while the editor is open, about 130 MB each. Blood is only this quick if it compiles nearly the same thing again, so each compiler has a small workspace that never changes, and only the script in it is swapped. That way it's just as quick to go from block to block, and a mistake in one script doesn't hold up the others.
2. A small process beside the editor (`native/clip_host.c`) loads the new version while it runs, straight into memory (`native/load_mac.h`), and answers with shapes from then on.
3. The block flashes. If the script doesn't compile, crashes, or never finishes, the version before goes on, and the block says why.

A script is a function of time and its controls, and nothing else. So the editor can jump anywhere, and setting a control compiles nothing.

## 3D films

Path-traced 3D needs all of Bloodshot, so such a block is a whole Bloodshot program in `films/`. `native/film.sh` compiles and renders it in the background, one at a time: first a draft of a quarter of the size, then all of it. The block plays the movie that comes out, and the old one until then. Movies are kept under a name made from the code and the size, so nothing is rendered twice.

Films compile in a second copy of Bloodshot, `vendor/films`, because Blood can't build them in a workspace that has the editor in it.

## The project

`project.json` is small and easy to compare, and Bloodline writes it. People and agents change it with the window or with commands, which check every value and can be undone. That goes for the video's size and fps too: `set video width=1080 height=1920` is one step, and leaves the values of all blocks alone. The picture, stills and small pictures open again in the new size, and films are rendered again. If something else does write the file, such as Git, the editor takes that over, as one step that can be undone, and flashes what changed. If the file is broken, the editor keeps what it had and says where the mistake is.

Times are seconds. The file has them with six digits, and whatever is within a tenth of a millisecond of a frame is put on it when the file is read. Otherwise a block could lose its first frame at 60 fps, or leave a black one before the next. Footage is asked for a tenth of a millisecond later than the frame begins, so a rounding error never shows the frame before.

`create --from <edit.json>` takes over an edit of `bloodshot project`. `app/native/import.m` reads the JSON and answers in Bloodline's words: seconds for frames, a place from the middle and a scale for a rectangle and how it's filled. `app/import.blood` copies the media into a hidden folder and gives that its name when the project in it is complete. Mono sound gets 3 dB less, because Bloodshot spreads it over both sides and Bloodline gives all of it to each. Only files with video, pictures or sound are copied. Whatever has no counterpart is said and never dropped in silence. The usual zoom on a cut, two scale keys that ease out, is the effect `punch`. It only changes place and size while a frame is put together, so it costs no layer.

What can be made again lies in `~/Library/Caches/Bloodline`, never in the project's folder.

## Tabs

One process has one window, and every tab in it is a project (`app/tabs.blood`). A `Tab` holds what's cheap: the timeline with its undo steps, the playhead, the terminal, and what is loading. That is a few kilobytes, so there can be 24. What's expensive is its `Desk`: compilers, the process that draws scripts, and open footage. The tab in front always has one. Up to three others keep theirs for a minute after they were needed, and never lose it while a film renders or an agent waits. Waking up takes about a tenth of a second, and until the scripts are there the tab shows its last picture.

Bloodshot can have 32 videos open in one process, so all tabs share that. A `Library` therefore remembers what a video is (size, length, sound, small pictures) and only opens the video itself for a frame that shows it (`Library.need`). The tab in front keeps the last 24 open and closes the one that hasn't been shown for longest. While it plays, it opens what comes in the next two seconds, one at a time. Tabs behind close theirs as soon as they have drawn for an agent. If one still finds no room, `Tab.tend` closes those of all other tabs and it tries again. So the length of a timeline and the number of tabs don't matter. Only a single frame can't show more than 32 different videos, and `check` says when that would happen.

What macOS keeps for a tab (socket, jobs, script process, shell, library snapshot) has a seat, a number in `app/native/seat.h`. The loop runs on one thread and says whose turn it is with `Mac.seat`. Seat 0 is the window's own.

Tabs behind the one in front have their turn ten times a second. They take over what somebody writes into their project, collect assets, change over to new versions and save. Their shells are read every time, or a program that prints a lot would crawl. Each project still has its own socket and lock, so agents don't need to know about tabs. A command that needs scripts wakes the tab. `play`, `shot` and the test commands need the window, so a tab behind refuses them.

The window has a socket too, `window` in the caches. `bloodline open` asks there first and only becomes the window if nobody answers. It holds a lock like a project's, so two started at once end up as one. `--window` leaves all that out, and so do most tests. The open tabs are written to `tabs` in the caches whenever they change, so they return after a crash.

A copy of a project is made of APFS clones, next to its destination, and renamed when it's complete. History and the exported movie stay behind. The copied task records keep their versions and lose their thread, so two projects never talk in the same one. If a version was still being made, the record gets `follow`, the folder of the original task. The copy then looks there and clones the file when it's done, or fails with the same reason. A retry in the copy drops `follow` and starts a thread. The binding receipts have the folder in their name, so both can be valid at once.

## Global library and shot queue

Promotion writes a bookmark under `~/.bloodline/global` (or `$BLOODLINE_CONFIG/global`). Its key derives from the owner path and local task ID or loose filename. The bookmark contains those two values. It leaves project files, controller receipts, staging directories and task history alone. The window combines project rows and promoted rows from other owners in the background. Only local rows participate in folder moves, retry and the tab's task count. A placed placeholder also counts in its receiving tab.

For placement the native library verifies the requested path against the owner catalog. Each cross-project source lives under `library/.global/<key>/<version or file snapshot>/`. A ready file is copied via a temporary file and exclusive rename. For pending output a persistent waiting ticket identifies the exact file to copy after the owner publishes it. Background refresh can collect it with the owner closed. A ghost uses the original task state and the receiving clip's path. Neither undo nor closing a tab removes delivered files. Moving an owner folder breaks discovery and pending delivery until it returns. There is no automatic migration or cloud sync.

The shot queue holds clip snapshots with absolute media paths in the window loop. Paste clones each distinct file into a fresh media subfolder and assigns unique clip IDs on a new front track. The timeline is committed once after every file is present. Undo keeps those files for redo. Unpasted queues are temporary.

## New Task

Library sends `new-task` as an errand with the tab directory. The command without `--project` asks the shared window for its front directory once. The launcher in `native/quick.py` registers a local stdio MCP server with Claude in a dedicated T3 project under `~/.bloodline/edits` per video and build path. Each start explicitly selects `claudeAgent` and `claude-haiku-5-5`. T3 validates that selection. No asset controller or model preference participates. The workspace and local registration persist for reuse. The prompt directs the thread to use only MCP. This is not an OS sandbox.

The video Inspector and New Task use the same two reports. The Inspector queues errands so the window can keep answering its socket. The zero-argument MCP tools `check` and `levels` use the pinned project and fail if its tab is closed. `task-check` waits for the same script proofs and media as `check`. Both use the timeline’s source length warning (1.5 frames of tolerance) as a check failure. Export keeps its previous validation. `task-levels` requires a successful save reply and runs the mixer on that cut in another process. Track taps follow track effects and gain. The whole-video peak follows master effects and precedes sample clamping. Playback monitoring is outside this path.

AVFoundation readers can wait synchronously for work scheduled on the same dispatch pool. The native bridge limits audio reads to four and thumbnail strips to two across all tabs. Waiting jobs stay in operation queues without occupying dispatch threads. Headless commands skip thumbnail strips. Open-tab checks wait for the cut’s media and script proofs, independently of thumbnails. A queued socket request retains its slot until the editor replies or detects a disconnect. This keeps a cancelled check from consuming a future client’s reply. After 60 seconds waiting in the editor, a check fails with a diagnostic.

`check --snapshot` asks the open tab for `task-state`, compiles scripts and checks media in an independent process, then asks again to reject a changed cut. It uses its own compiler cache directory and never saves, collects deliveries, changes tabs or renders a still. It verifies the in-memory timeline, not on-disk project syntax. It refuses 3D films so this recovery path cannot launch a film. A regular check that connects but gets no answer reports the failure instead of falling through to offline processing.

The meter decodes audio without opening video frames or generating timeline thumbnails. Video without audio contributes silence. Missing or unreadable sound fails the report. The Inspector counts elapsed seconds from process launch, distinguishes queued work and allows cancellation without interrupting another errand. An empty worker response is an error. New Task gives the meter three minutes before returning a timeout. The Inspector reads a separate per-project meter file once a second. Changes in decoding, mixed duration or the track being measured reset its two-minute inactivity timer. On timeout it stops the worker and reports the last stage.

The server passes the pinned folder to the editor on every call. `timeline` combines the open editor's `task-state` snapshot with a Library listing. `apply` expands groups of clip IDs into one `task-apply` socket request. Neither command falls back to a closed project. In the editor loop, `app/quick.blood` checks the revision and a fingerprint of the snapshot, rejects active drags, and stages changes on a copy. Media replacements share the Library validator. Numeric and mute edits use Edit.set. A single Edit.commit publishes the checked project, flashes touched clips and preserves undo. An invalid batch leaves history alone.

## Background tasks

A larger job, such as finding clips and filing them, needs an agent that stays with it to the end, and nobody who asks it every minute how it's doing. In the window that's a **task**. In the code and as a command it's a `job`, because `task` was already one asset. It's not the library's: a job has no file that would be missing or arrive, no version that a block could show, and it's nothing to place. So its record lies in `.jobs/<id>/.task.json`, and only the reports beside it, as `vN/report.md`. `app/jobs.blood` has the command and the panel.

Under that it is the same machine. A record with `job` goes through the same `reserve`, `launch`, `refresh`, lock and local receipt as an asset (`app/native/library.m`), so a start is as quick, a thread is bound to its folder on this Mac, and a cut-off launch is noticed. What differs:

- **It edits by commands.** The message (`orders`) gives the agent the paths of this build's `bloodline`, the skill and the project, and nothing else to write to. The commands reach an open project through its socket and are steps of undo, like everybody's. An MCP server would have been a second way to do each of them, and New Task's is made for one batch of edits by a small model.
- **Its thread has several runs in one round.** T3 begins a new run when something is finished that the agent waited for in the background. So a job goes on with whichever run is the latest, except for those in `past`, which were over before the last message. Without that a report from before would count as the answer to it.
- **A failure has to be said.** There's no missing file, so the agent ends with `BLOODLINE FAILED:`. A question is `BLOODLINE QUESTION:`, as with assets.
- **Stop means stop.** The agent of an asset may go on, because its folder is forgotten. The agent of a job could go on changing the video. So `stop` sends T3's `thread.stop` over the same connection as `thread.settle`, which also ends the run's background work and delegated tasks. If T3 doesn't confirm it, the error says so. A retry goes on in the same thread, because it knows what it did.

The window's snapshot of the library has the jobs too, the latest 60. `hear_jobs` compares it with the one before and says what became of one. The bar and the tab count those that ended until somebody has had the panel open. `tasks-seen` in the caches remembers that. A copy of a project leaves `.jobs` behind, since those agents work on the original.

### Several at once

An agent that works in the background can't know what somebody does meanwhile, so the timeline has a `token`: a hash of the project as it would be written. It's the same in the open editor and in the file. Any edit with `--if` is refused if that's no longer the timeline. `do` runs several commands on the project and commits once, or puts everything back, so somebody who undoes an agent's work presses Command-Z once. A command from outside never changes what's selected in the window, except `select`. Otherwise somebody's next Backspace could hit a block that an agent just added.

An open project does one command after the other. A closed one is read, changed and written by each command's own process, so `bl_hold` lets the second one wait. The library's folders are one file that everybody rewrites, and have a lock of their own (`gate`).

## Library and background tasks

The library is the project's `library/` folder. Files at its top level appear automatically. Import copies to a hidden file and renames it exclusively, so simultaneous imports with the same name get separate files. An agent task has its own UUID folder with a `.task.json` record. Its ID is also the asset ID. Each version records its prompt, run, status, reply and final source path. The controller and thread ID belong to the whole history. Copies carry the files and history. A local receipt in Application Support binds the thread to the original project path, so opening a project from someone else cannot poll or resume one of this Mac's threads.

Library Replace and MCP `apply` with field `src` use `replace_media` for both ready media and pending replacements. An exact local Library path recognized by `can_wait_for` reserves the existing block through `next`, just like an iteration. The original `src` remains playable. A failed or stopped task keeps its reservation for retry. Library’s Cancel replacement and MCP `cancel_replace=yes` clear only the selected reservation. Neither stops the asset task.

On delivery, `Edit.arrive` works from the latest project and touches only blocks still waiting for that path. Each media cut goes through the same in-point and file checks as a ready replacement. A cut that no longer fits keeps its old source, clears its reservation and reports the problem. Other cuts can still switch. Arrival is a separate undo step. The editor removes the consumed reservation from undo history so undo restores the original without repeating the replacement.

For ready media, Library sends the selected block ID, candidate path and optional paused preview time to `Ui.swap_media`. A visual block can use a video or picture and a sound block can use a sound. The old path need not be in Library. Global files are cached as for Add. The editor probes the relevant track end because a movie may have a longer audio tail. A cut needs `length * speed` seconds after its in-point. An inherited offset can fall back to zero. An explicit offset must fit. Pictures use zero. A failed check leaves preview and undo alone.

One project commit changes only the source and offset and clears obsolete source bindings and pending updates. Undo restores them. The editor returns to the start of the cut for review. Library scale buttons and dragging in the picture are separate undoable edits.

The Library panel groups assets in nested folders. Each tab remembers its current path. New folder creates a child there. Move lets you browse to a destination and confirm with Move here. Only empty folders can be removed. A task started with New asset inherits the open folder. `library folder`, `move` and `remove-folder` do the same for agents, and `--folder` makes a path that isn't there yet.

The editor saves folder paths and membership atomically in `library/.folders.plist`, outside timeline undo. The key is a loose filename or a task UUID, so existing and future versions and companion files stay together. Labels never become filesystem paths. An absent index puts everything at the root. Catalog snapshots include empty folders and each filed row's `folder`. Listing from the command line still returns all versions across folders. Moving an asset leaves sources, pins, overrides and timeline references alone.

`app/native/controller.h` defines start, resume, inspect, settle and which models there are. The T3 adapter starts a visible thread and sends later prompts to that same thread. It passes arguments directly and never waits for the agent to finish. Each prompt specifies an absolute inbox, because the agent works in another folder. These are instructions to the agent, not a filesystem sandbox. A failed status request leaves the run pending for retry.

Tasks of all videos are in one T3 project. Once every video was its own, which filled T3's list, and each new one began without a default model. The project's folder is `t3` in `~/.bloodline`, and stays empty. It isn't the folder above the videos, because that's often a home folder or somebody's repository. `task project` chooses another, which agents need that may only write inside their project. The adapter registers the folder itself before it names it, or T3 would take a project around it. A thread stays in the project where it began.

The model comes from the task (`--provider` and `--model`), then from `task model`, then from T3. The last two aren't written into the task, so a retry uses what's chosen by then. `task-model` and `task-project` are text files in the global folder. Bloodline never picks a model by itself, because they cost differently. The T3 CLI can't list models. But it refuses a wrong name before it makes a thread, and says which there are, so `task model` and the window ask it for a model called `?`. It names eight for each provider and counts the rest. What T3's threads ran on comes from its list of threads. A thread keeps its model. An `effort` is only kept together with a model from the command, because each model has its own levels. It goes to T3 as `--option effort=…`, or `reasoningEffort` for Codex, and T3 refuses a level that the model doesn't have. When `retry` or `iterate` names another model, the effort goes too unless there's a new one, the record gets `fresh`, and the launch starts a new thread. The old one stays bound until T3 has confirmed that.

An agent asks by leaving out its file and ending its reply with a line that begins with `BLOODLINE QUESTION:`. The version is `waiting` then, with the `question`. `task answer` sends the answer to the thread, and its next run goes on with the same version. We do it this way because the T3 CLI can neither read nor answer a question that an agent asks with a tool, and because it works with every model. If somebody replies in T3 itself, the thread has a newer run than the one that asked, and Bloodline goes on with that. A permission can only be given in T3, and then the version is `waiting` without a question. T3 also calls a run `waiting` while it waits for a tool or a render, or winds down, and asks nobody anything. So the adapter reports `waiting` only when the latest run ID matches and `pendingRequestCount` is above zero. Otherwise Bloodline goes on showing progress and `task wait` goes on polling.

Only after publishing and saving a successful version does the library settle its locally bound thread. It saves `settlementPending` on that version so a restart or failed connection can retry cleanup without publishing twice. Copies and later versions drop the pending request. Old results are left alone.

The T3 CLI has no settle command. The adapter uses T3's loopback WebSocket and a 30-second CLI session scoped to orchestration read and operate. It revokes the session after the request. Under the task lock it rechecks the exact run, pending requests and background work before sending `thread.settle`. It respects pinned, snoozed, archived and already settled threads. Settlement leaves the messages in T3, and iteration sends a new message to the same thread.

On explicit start and iteration, `app/native/library.m` reads optional global and project instructions in order from `~/.bloodline/AGENTS.md` and `library/AGENTS.md`. `BLOODLINE_CONFIG` changes the global folder. Regular UTF-8 files up to 32 KiB each are sent to T3 ahead of the request. The catalog reserves the project filename and refuses to import it. The task record keeps the user's prompt. Changing a file takes effect on the next run.

The CLI passes the install root so each thread gets the absolute path to `skills/bloodline/asset.py`. The agent chooses the command. Capture copies the exact path printed by Vibe Party from its build cache. Reaction and narration submit once to fal, poll the returned queue URL, then download media without credentials. The helper publishes a finished temporary file with an exclusive hard link into the inbox. The editor never needs provider keys.

Sound effects have no command there, because Codex makes them itself with its Sound plugin. The message says so for every task, not only when a request seems to be about sound, since Bloodline doesn't guess what a prompt means. Another model can do the task too, and then runs `codex exec` for the sound.

`app/native/library.m` makes the reserved path `library/<id>/vN/name` visible as loading. The agent writes to `.vN/`. A matching completion publishes the folder with a single rename. Missing expected output fails that version. Directory locks and atomic writes coordinate independent command processes and the open window. A new version never retargets a pinned block unless it was asked for with `--swap`. Each pinned clip's normal `src` identifies its version, so add, replace, undo and redo use existing timeline edits. The media and script watchers pick up a published file. Pending blocks keep the timing chosen when added. Check and export refuse an unresolved block. Unplaced work never holds up a video.

The window reads snapshots from a background queue twice a second. Roughly every three seconds it also asks T3 about active threads. That has a turn of its own, because the CLI can take seconds, and rows shouldn't stand still or come late meanwhile. The server keeps running after the window closes. Reopening or querying the library or tasks collects results. Headless rendering also refreshes pending sources. Task launch and library commands run in the calling process, outside the editor socket. A terminal should run this build's `bloodline` in the video folder and use `--json` for results. The editor socket still owns add, set and undo.

### Placeholders

Editing never waits for a task. The T3 CLI can take seconds to answer, so a start has two halves. The first is local and quick. It makes the folder, writes the record with the status `starting` and the message for the agent, and holds the task's lock. If `--at` was given, the same command puts the reserved path on the timeline through the usual `add`, and takes the reservation back if there's no room. The second half is this program once more, detached, as `task launch <id>`. It inherits the open lock, talks to T3 and writes down the thread and the run. So a task that says `starting` while nobody holds its lock was cut off, and becomes `failed`. Its message may have reached T3, which is why the error says to look there before a retry.

`bl_ghost` answers what stands in for a missing file: the label, the status, the time so far and why it failed. The block says it on the timeline. `Desk.look` draws it into the picture as shapes of a script, so moves, scales, fades and effects work on it like on the file that replaces it. Placeholders are in the window and in stills. An export refuses them. A retry fills the same version path, so its blocks need no edit.

`task iterate --swap` leaves `src` alone and writes the awaited path into the clip's `next`. When that file is there, the open editor or the next command makes it `src`, as one step that can be undone. The awaited path is then taken out of all earlier steps too. Otherwise undo would bring back a block that waits, and the swap would happen again. A block without anything to show yet gets the new path right away. An update on its way doesn't hold up an export, but `check` mentions it.

A file keeps the length of the block that waited for it. One that ends early is marked in the window and in `state`, and fails `check` at 1.5 frames or more. `task wait` reports both lengths, so that whoever asked for a voice can move the cut to fit.

## Blood assets

Each library script has one editable `source`. For a loose file this is the file itself. For a generated asset it is `library/<id>/source/<name>.blood`. A published `vN` file is a separate snapshot. A new generation updates the working copy when it still matches the preceding version. If someone has edited it, publication keeps both and adds a notice to the new version. The background agent gets the working path as context and writes into the new inbox.

The optional `asset` field of a clip remembers the shared path. The existing `src` always names what to draw. A live link has `src == asset`, a pinned block uses a published version or a private snapshot under `library/.pins/`, and a local edit gets a file under `clips/overrides/`. Copies and splits of local edits get independent files. The editor keeps those files so undo and redo can put the exact paths back. Script controls, timing and transforms stay on each block.

The usual script watcher compiles a shared path once for all live placements. When a block forks a new script slot, the editor gives it a copy of the previous compiled program to cover its first build. A failed compilation or reload leaves the last working program in memory, reports the error, and blocks export. A successful save clears it. `library check` uses the same compiler and sample draws with a temporary four-second placement in memory. A mistake in an unplaced working copy cannot prevent export of a pinned version.

## The window

The library sits beside the picture. Command-L toggles it. **New asset** opens a form in it. What's sent goes through the same `start` as `task start`, in the window's own process, like Retry: the reservation is local and quick, and the detached launcher talks to T3. So the window has no code of its own for projects, models or threads. An agent has to know which file to write, which is why the form asks for a kind and makes the filename from the words. It adds a line to the request with what the words can't say: the size of the video, or where a script's rules are. It only goes on the timeline, at the playhead, if somebody asks for that in the form. The words are kept until a task has them, so neither Escape nor an error loses them. Clicking a ready filename reveals that version in Finder. Add at playhead and script version changes use the same commands as agents. Blocks can be dragged and keys still work. Letting a project's 3D films run is a person's decision.

### Several blocks at once

`pick` is the one block or track that's chosen, and everything about a single block asks for it. A box in the timeline fills `many` instead and leaves `pick` empty, so none of those has to know about several. A box that touches one block sets `pick`, like a click. While it's drawn, the box begins at a moment and a height of the tracks, not at a point of the window, so scrolling makes it larger. It isn't a change of the project and doesn't hold up commands, saving or undo, only the change to another tab. `Edit.remove` takes a list and commits once, for the window and for `bloodline remove`.

### One asset, and its agent

`app/panel.blood` shows one asset in place of the list. `detail` in `library.m` reads its record about twice a second and never asks T3 Code. Retry, stop and another version only reserve something, so they run in the window's process. An answer, the list of models, an import and measuring the loudness can take seconds. Those are **errands**: this program once more, with a command, as job 6 of the tab, one after the other. If one fails, the words that somebody typed stay in the field.

`stop` marks the version as failed and forgets its thread. The next try gets a new thread and its own inbox (`tries` in the version), so an agent that goes on can't publish into it.

A global asset of another project is read from its owner. Its record, thread and inbox are over there, so the panel offers none of that here. It opens the owner's tab at the same asset instead.

### The inspector

`app/inspector.blood` has no way of its own to change anything. Every field and button runs the same command that an agent would (`set`, `fx`, `track`), so the checks and undo are the same. A field holds a draft until Return, a click elsewhere or another selection, and Escape drops it. **Ask an agent** iterates an asset that a task made. For any other file it starts a new asset with that file as its beginning. The awaited version goes into the clip's `next`.

### Watching an asset

The play button in the library makes a project with one block, which is never saved (`app/preview.blood`). The usual desk draws it and the usual mixer plays it, so an asset looks and sounds as it would in the video, and there's no second player. The real project, the playhead and undo aren't involved. The preview has its own time, and only one of the two can play. Whatever goes somewhere in the video closes the preview, so what's shown is always what the controls are for.

The files it opens are marked as guests of that preview. When it closes, or another one opens, they're closed too, unless a block uses them by now. Otherwise looking through a large library would fill the memory with sound and use up the 64 places for pictures. A guest that can't be read is an error of the preview and never one of the project.

## The terminal

**Terminal** or Command-J makes room below the timeline. The picture, the tracks and the places where files can be dropped all use the same pane height. The focused pane gets keystrokes before the editor's shortcuts. A click on the timeline gives them back.

The first time it opens, `app/native/terminal.m` starts macOS's interactive zsh on a pseudo-terminal in the project folder. It skips user startup files and puts this build's `target` first on PATH, so `bloodline` works even after a double-click in Finder. The shell handles history, completion and job control. Its display is monochrome, with basic cursor and erase sequences and a ring of 1,024 lines including the visible rows.

`app/terminal.blood` reads and writes a little each turn of the editor loop. A command like `bloodline check` needs that same loop to answer it. Hiding the pane keeps draining output. Closing the editor hangs up the terminal and reaps the shell. The session stays out of project.json and undo.

## Commands

`bloodline` with a command talks to the open editor through a socket, so a change shows up on screen and in undo. The editor holds a per-project lock until its tab closes so a second window cannot take over the socket while the first is busy. If no editor is open, the same code changes the file directly. An export runs as a program of its own, so the editor stays quick meanwhile.

## Sound

Select a video or sound block to see **Clip volume** above the timeline. Minus and plus change the selected clip by 1 dB per click, from -60 to 24 dB. Reset restores 0 dB. The speaker toggles mute independently. Each click commits one undo step. For a game recording with clip ID `game`, `bloodline set game volume=-6` sets the same field to -6 dB. The waveform and mixer both use that value, leaving other clips on the track alone.

**Pitch** beside Clip volume and in Inspector → Sound changes the selected block by half a semitone per click. Type a fractional amount between −24 and 24 in the Inspector, use `bloodline set voice pitch=0.5`, or set `pitch` in a New Task batch. Reset returns to zero. Each control edits the first enabled pitch effect, leaving bypassed effects alone. Older files omitted the former −3 default, so the reader restores it and the writer now saves semitones explicitly.

The mixer shifts the cut from decoded sound or video in memory with a phase vocoder. It caches the result by clip ID, source and audio revision, in-point, source span and semitones. Zero skips the shift. Reading the same number of frames at the original speed preserves timing and leaves the source untouched.

The same mixer makes the sound for playback and export. The speaker slider changes only the output volume of the Mac audio engine’s main mixer node, downstream of the playback buffer and peak meters. Timeline and Library playback share that node. Even at zero the audio clock keeps running. The window carries the setting across tab changes and starts at full volume on launch. Effects run in blocks of a few milliseconds, clip by clip, then track by track, then for the whole video. A track that ducks is mixed after all others, so it doesn't matter where it lies. Only pitch and loudness need a whole clip before they can start. During playback the sound is the clock, and pictures that come too late are skipped.

## What scripts may do

A script's package has no capabilities, so the compiler refuses files, the network, other programs and C functions. We tried each of those. A film is a program with a `main` of its own and can do anything, so films only run in a project where somebody allowed it, or made one.

## Measured

On a MacBook with an M4 Pro, macOS 15.4, with other programs open:

| | |
|---|---|
| Script saved, until it's on screen | 95 to 200 ms, also when going from block to block. The first one after opening took 240 ms |
| A mistake, until the message | about 200 ms |
| The example in a real window, 1080p at 60 frames a second | 721 frames shown in 12 s, none missed |
| Processor while nothing happens | about 1.5%, or 2.5% with 16 tabs |
| Going to a tab that rested | about 0.1 s |
| 3D film of 3 s at 1080p | draft after 13 s, all of it after about 3 minutes |
| Install from nothing | 144 s, or 38 s if Blood has compiled it before |

The tests run in a hidden window, in projects that `bloodline create` makes. That one waits for the graphics card after every frame, which a real one doesn't, so it misses up to 5% where a real one misses none.

## Building

Bloodshot's packages only build inside their own workspace. `./build` copies `app/` and `bl/` into the pinned Bloodshot in `vendor/` and builds there. To move to a newer Bloodshot, change the commit in `setup` and run `tests/editor.py`, and `tests/editor.py slow_film` too.
