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

`project.json` is small and made to be written by hand or by an agent. The editor takes over what somebody else writes there, as one step that can be undone, and flashes what changed. If the file is broken, the editor keeps what it had and says where the mistake is.

What can be made again lies in `~/Library/Caches/Bloodline`, never in the project's folder.

## The window

It has no buttons for editing, because agents do that. It shows the timeline and plays it. Blocks can still be dragged and keys still work, for agents that use the screen. The one button besides those for playing lets a project's 3D films run, which has to be a person's decision.

## Commands

`bloodline` with a command talks to the open editor through a socket, so a change shows up on screen and in undo. If no editor is open, the same code changes the file directly. An export runs as a program of its own, so the editor stays quick meanwhile.

## Sound

The same mixer makes the sound for playback and for the export, so what you hear is what you get. Effects run in blocks of a few milliseconds, clip by clip, then track by track, then for the whole video. A track that ducks is mixed after all others, so it doesn't matter where it lies. Only pitch and loudness need a whole clip before they can start. During playback the sound is the clock, and pictures that come too late are skipped.

## What scripts may do

A script's package has no capabilities, so the compiler refuses files, the network, other programs and C functions. We tried each of those. A film is a program with a `main` of its own and can do anything, so films only run in a project where somebody allowed it, or made one.

## Measured

On a MacBook with an M4 Pro, macOS 15.4, with other programs open:

| | |
|---|---|
| Script saved, until it's on screen | 95 to 200 ms, also when going from block to block. The first one after opening took 240 ms |
| A mistake, until the message | about 200 ms |
| The example in a real window, 1080p at 60 frames a second | 721 frames shown in 12 s, none missed |
| Processor while nothing happens | about 1.5% |
| 3D film of 3 s at 1080p | draft after 13 s, all of it after about 3 minutes |
| Install from nothing | 144 s, or 38 s if Blood has compiled it before |

The tests run in a hidden window. That one waits for the graphics card after every frame, which a real one doesn't, so it misses up to 5% where a real one misses none.

## Building

Bloodshot's packages only build inside their own workspace. `./build` copies `app/` and `bl/` into the pinned Bloodshot in `vendor/` and builds there. To move to a newer Bloodshot, change the commit in `setup` and run `tests/editor.py`, and `tests/editor.py slow_film` too.
