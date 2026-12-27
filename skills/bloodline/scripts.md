# What scripts and films can do

The same as `bloodline help script` and `bloodline help film`. Reading it here is enough.

## Scripts

````text
A script draws one frame of its block. It's a file in clips/ with one function:

    namespace title
    pub fn draw(mut p: bl.Pen) { p.text("Hello", x: p.w * 0.5, y: p.h * 0.5, size: 160.0, align: .Center) }

p.t is the time in seconds since the block began, p.long how long the block is, p.w and p.h the size of the video.
Pixels count from the top left. What's drawn later lies on top. Where nothing is drawn, the tracks behind show through.
The same p.t has to draw the same picture: there's no clock, no state from frame to frame and no files.

Draw
  p.text(words, x:, y:, size: 80.0, align: .Left|.Center|.Right, weight: .Regular|.Medium|.Bold|.Mono, color:, spacing: 0.0)   y is the middle of the line
  p.box(x:, y:, w:, h:, round: 0.0, color:, edge: 0.0, shadow: 0.0)       x and y are the top left corner; edge draws only an outline
  p.circle(x:, y:, r:, color:, edge: 0.0)      p.glow(x:, y:, r:, color:)      p.line(x:, y:, to_x:, to_y:, wide:, color:)
  p.triangle(x1, y1, x2, y2, x3, y3, color)
  p.fill(color)      p.shade(top:, bottom:)    the whole picture, in one color or from one to another
  p.image("media/logo.png", x:, y:, w:, h:, opacity:)      p.video("media/cat.mp4", at, x:, y:, w:, h:, opacity:)
  p.group(bl.Group { x: 0.0, y: 0.0, scale: 1.0, turn: 0.0, opacity: 1.0, blur: 0.0 }) { mut p => ... }   moves, turns and fades all of it as one. Groups can be in groups

  p.wide(words, size:, weight:, spacing:)      how wide these words will be, for a line under them or a box behind them

An edge is so many pixels wide. A shadow goes from 0 to 1, how dark it is; under a see-through box it shows through.
Colors mix like light does: something dark at 0.6 lets a bright background through more than you may expect. Look at a still.
Shapes that should touch have to overlap by a pixel, or a thin line shows between them.

At most 4096 shapes in a frame, 64 images, and about 60 groups that turn, fade, blur or have text in them.

Color      bl.rgb(0xff4d2e)   bl.hsl(hue, much, light)   bl.WHITE   bl.BLACK   color.fade(0.5)   color.mix(other, 0.5)      The type is bl.Color.
Movement   p.ramp(from, lasts): 0 before, 1 after.   p.leave(lasts): 1, and down to 0 at the block's end.
           bl.ease(u) both ends soft   bl.out(u) arrives   bl.into(u) leaves   bl.back(u) overshoots   bl.mix(a, b, u)
           bl.sin(x)   bl.cos(x)   bl.random(n) from 0 to 1, always the same for the whole number n   bl.wander(x, n) wanders smoothly from 0 to 1
Controls   p.number("Speed", start, from, to)   p.color("Accent", 0xff4d2e)   p.words("Title", "Hello")   p.toggle("Shadow", true)
           `bloodline set <clip> "Title=Hello"` changes one without touching the code, for that clip alone. Call them in every frame, at the top.

Blood in short
  let x = 1.0        variables can be changed: x += 0.5. Numbers with a point are f32 here; 1 is a whole number. i.to_f32() turns one into the other.
  for i in 0..10u32 { }      if a { } else { }      let y = if a { 1.0 } else { 2.0 }      fn helper(mut p: bl.Pen, x: f32) { }   and call helper(mut p, 3.0)
  In a list or a tuple the first number says its type: [1.0f32, 2.0], (x, 300.0f32).   std.f32.cos(a), sin, exp, floor, round, sqrt; angles there are in radians.
  "${n} of 10" puts values into text. No semicolons at line ends; a ; between two statements on one line.
  A mistake never stops the video: the last version that worked goes on, and `bloodline check` says what's wrong and where.
````

## 3D films

````text
A film is a block with all of Bloodshot in it, for what a script can't draw: path-traced 3D, glass, metal, soft light, puppets, simulations.
It's a whole program in films/, with a main. `bloodline new cup --film` writes one that works and puts it on the timeline. Start from that.

It isn't instant. Compiling takes about 20 seconds the first time and a few after that. Then the block shows a small, coarse draft,
and a full render replaces it when it's done, which can take minutes. All of that happens in the background, and until then the old version plays on.
So: use a script for words, shapes and anything flat, and a film only for what needs it. Keep films short.

  bloodline check               waits until the draft is there, or says what's wrong
  bloodline state               says how far it is
  bloodline export              waits until every film is there in full
  bloodline allow               lets the films of a project from somewhere else run. They're whole programs and can do anything that you can, so
                                look at them first. Those that you add yourself just run.

Everything in a film follows from sample.t_ns. Trace3D.spp is how many rays each pixel gets: half of it is twice as fast and noisier.
What else there is: vendor/bloodshot/skills/bloodshot/SKILL.md in Bloodline's folder, and its references. A film ends where its Scene.duration_ns says.
````
