#!/usr/bin/env python3
"""Tests of the real editor: each one makes a project, opens it in a hidden and silent window, and does to it what
people and agents do. They need a Mac, ffmpeg, and a finished ./build.

    tests/editor.py            all of them
    tests/editor.py drag undo  only those with that in their name
    tests/editor.py check_workers  native audio queue and socket regression only, no editor
    tests/editor.py slow_meter  two-minute Inspector inactivity timeout, only by name
    tests/editor.py slow_film  3D films: about a minute, and only by name
"""
import atexit, concurrent.futures, json, math, os, shutil, signal, struct, subprocess, sys, tempfile, time, traceback, wave

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHES = tempfile.mkdtemp(prefix="bl-caches-", dir="/tmp"); atexit.register(shutil.rmtree, CACHES, True)
os.environ["BLOODLINE_CACHES"] = CACHES
os.environ["T3CODE_HOME"] = CACHES
os.environ["BLOODLINE_CONFIG"] = CACHES
with open(os.path.join(CACHES, "AGENTS.md"), "w") as rules:
    rules.write("Global test preference")
os.environ["BLOODLINE_T3"] = os.path.join(ROOT, "tests", "t3.py")
BLOODLINE = os.path.join(ROOT, "target", "bloodline")
SCRIPT = """namespace title
pub fn draw(mut p: bl.Pen) {
    let color = p.color("Color", 0xff0000)
    let wide = p.number("Wide", 1.0, 0.0, 1.0)
    p.box(x: 0.0, y: 0.0, w: p.w * wide, h: p.h, color: color)
}
"""


class Editor:
    """A project of its own, and an editor that has it open."""

    def __init__(self, name, opened=True, size=(640, 360), env=None):
        self.env = env or os.environ
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix=f"bloodline-{name}-"))
        self.window = None
        # A block of four seconds called title, on T1.
        self.do("create", self.dir)
        self.write("clips/title.blood", SCRIPT)
        self.do("set", "video", f"width={size[0]}", f"height={size[1]}")
        if opened: self.open()

    def open(self):
        self.window = subprocess.Popen([BLOODLINE, self.dir, "--window", "--hidden", "yes", "--quiet", "yes"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=self.env)
        until = time.time() + 20
        while time.time() < until:
            if self.window.poll() is not None: raise AssertionError("the editor stopped: " + self.window.stdout.read().decode())
            if self.state()["open"]: break
            time.sleep(0.05)
        self.do("check")

    def ask(self, *words):
        r = subprocess.run([BLOODLINE, *map(str, words)], cwd=self.dir, capture_output=True, text=True, timeout=60, env=self.env)
        return r.returncode, (r.stdout + r.stderr).strip()

    def do(self, *words):
        code, said = self.ask(*words)
        assert code == 0, f"{words}: {said}"
        return said

    def refuse(self, *words):
        code, said = self.ask(*words)
        assert code != 0, f"{words} should be refused, but: {said}"
        return said

    def state(self): return json.loads(self.do("state", "--json"))
    def clip(self, id): return next((c for c in self.state()["project"]["clips"] if c["id"] == id), None)
    def file(self): return json.loads(self.read("project.json"))
    def read(self, path): return open(f"{self.dir}/{path}").read()
    def write(self, path, text):
        with open(f"{self.dir}/{path}", "w") as f: f.write(text)

    def wait_for(self, path, expected=None):
        until = time.monotonic() + 5
        while time.monotonic() < until:
            if os.path.isfile(f"{self.dir}/{path}"):
                text = self.read(path).strip()
                if text and (expected is None or text == expected): return
            time.sleep(0.02)
        raise AssertionError(f"timed out waiting for {path} ({expected})")

    def sound(self, path, seconds, hz=440, loud=0.25):
        os.makedirs(os.path.dirname(f"{self.dir}/{path}"), exist_ok=True)
        with wave.open(f"{self.dir}/{path}", "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
            w.writeframes(b"".join(struct.pack("<h", int(32767 * loud * math.sin(2 * math.pi * hz * i / 48000))) for i in range(int(seconds * 48000))))

    def sent(self, thread, what):
        """What T3 got for a thread: its message, where the output goes, the model and the folder of its T3 project."""
        return self.read(f"{thread}.{what}")
    def task(self, *words):
        """Starts a task and waits until T3 has it. The command itself answers before that."""
        t = json.loads(self.do("task", *words, "--json"))
        assert t["versions"][-1]["status"] == "starting", t
        until = time.monotonic() + 8
        while time.monotonic() < until:
            t = json.loads(self.do("task", "show", t["id"], "--json"))
            if t["versions"][-1]["status"] != "starting": return t
            time.sleep(0.05)
        raise AssertionError("the task doesn't start")

    # ── The window ──
    def poke(self, *words): self.do("poke", *words)
    def place(self, id):
        """Where a block is in the window: left, right and its middle, in points."""
        s = self.state(); p = s["project"]
        y = 640 - s["down"]
        for t in p["tracks"]:
            on = [c for c in p["clips"] if c["track"] == t["id"]]
            h = 48 if on and all(c["src"].endswith((".wav", ".mp3")) for c in on) else 62
            for c in on:
                if c["id"] == id: return 148 + (c["start"] - s["left"]) * s["zoom"], 148 + (c["start"] + c["length"] - s["left"]) * s["zoom"], y + h / 2
            y += h + 5
        raise AssertionError(f"no block {id}")
    def where(self, label):
        """Where something in the window is that has this label: left, top, width, height."""
        return [float(n) for n in self.do("where", label).split()]
    def drag(self, x, y, dx, dy, let_go=True):
        self.poke("down", x, y)
        for k in (0.1, 0.5, 1): self.poke("move", x + dx * k, y + dy * k)
        if let_go: self.poke("up", x + dx, y + dy)
    def shot(self): return self.do("shot", self.dir + "/shot.png")
    def still(self, at): return self.do("still", self.dir + "/still.png", "--at", at).split("\n")[0]

    def close(self):
        if self.window:
            if self.window.poll() is None: self.ask("close")
            try: self.window.wait(10)
            except subprocess.TimeoutExpired: self.window.kill(); raise AssertionError("the editor doesn't close")
            finally: self.window.stdout.close()
        shutil.rmtree(self.dir, ignore_errors=True)


class Tabs:
    """A window with several projects in it. What it remembers lies in a place of its own."""

    def __init__(self, name):
        self.caches = tempfile.mkdtemp(prefix="bl-tabs-", dir="/tmp")
        self.env = {**os.environ, "BLOODLINE_CACHES": self.caches}
        self.window = None; self.all = []

    def project(self, name, color="0xff0000"):
        """A project that isn't open yet. Its video is all in one color."""
        e = Editor(name, opened=False, env=self.env)
        e.write("clips/title.blood", SCRIPT.replace("0xff0000", color)); self.all.append(e)
        return e

    def open(self, e, *words):
        """Opens a project as a person would, in the window that's there or in a new one."""
        cmd = [BLOODLINE, "open", e.dir, "--hidden", "yes", "--quiet", "yes", *words]
        if self.window and self.window.poll() is None: return subprocess.run(cmd, capture_output=True, text=True, timeout=20, env=self.env, check=True).stdout.strip()
        self.window = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=self.env)
        wait_for(lambda: self.window.poll() is not None or e.state()["open"], 20)
        assert self.window.poll() is None, self.window.stdout.read().decode()

    def tabs(self): return json.loads(subprocess.run([BLOODLINE, "tabs", "--json"], capture_output=True, text=True, timeout=20, env=self.env, check=True).stdout)
    def tab(self, e): return next(t for t in self.tabs() if t["dir"] == e.dir)
    def order(self): return [t["dir"] for t in self.tabs()]
    def front(self): return next(t["dir"] for t in self.tabs() if t["front"])
    def shows(self, e):
        """Waits until this tab is in front."""
        wait_for(lambda: self.front() == e.dir)
    def click(self, e, label):
        x, y, w, h = e.where(label); e.poke("down", x + w / 2, y + h / 2); e.poke("up", x + w / 2, y + h / 2)
    def hosts(self):
        """How many tabs have a process that draws their scripts."""
        return subprocess.run(["pgrep", "-P", str(self.window.pid), "-f", "clip-host"], capture_output=True, text=True).stdout.split()

    def close(self):
        if self.window:
            if self.window.poll() is None: self.window.kill()
            self.window.wait(10); self.window.stdout.close()
        for e in self.all: shutil.rmtree(e.dir, ignore_errors=True)
        subprocess.run(["pkill", "-f", self.caches])
        shutil.rmtree(self.caches, ignore_errors=True)


def pixel(path, x, y):
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", f"format=rgb24,crop=1:1:{int(x)}:{int(y)}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True).stdout
    return tuple(out[:3])
def near(a, b, far=0.02): return abs(a - b) <= far
def alike(a, b, far=30): return len(a) == len(b) and all(abs(x - y) <= far for x, y in zip(a, b))
def is_near(what, a, b, far=0.02): assert near(a, b, far), f"{what} is {a}, not {b}"
def probe(path): return json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path], capture_output=True, text=True).stdout)


# ── Scripts ──────────────────────────────────────────────────────────────────────────────────

def test_reload(e):
    """A saved script is on the screen at once, and its block flashes."""
    took = []
    for n, color in enumerate((0x00FF00, 0x0000FF, 0xFFFF00, 0x00FFFF, 0xFF00FF)):
        e.write("clips/title.blood", SCRIPT.replace("0xff0000", hex(color)))
        t = time.time(); e.do("check"); took.append((time.time() - t) * 1000)
        assert "title" in e.state()["flashing"], "the block doesn't flash"
        want = (color >> 16, color >> 8 & 255, color & 255)
        got = pixel(e.still(1), 300, 200)
        assert alike(got, want), f"after save {n + 1} the picture is {got}, not {want}"
        time.sleep(0.3)
    e.reload = sorted(took)[len(took) // 2]
    assert e.reload < 400, f"a reload took {took}"

def test_reload_twice(e):
    """Saved again while the first version still compiles: the last one counts."""
    for color in ("0x00ff00", "0x0000ff", "0x00ff00", "0xffffff"): e.write("clips/title.blood", SCRIPT.replace("0xff0000", color)); time.sleep(0.03)
    e.do("check")
    assert alike(pixel(e.still(1), 300, 200), (255, 255, 255)), "an old version is on the screen"

def test_reload_each(e):
    """Whoever goes from block to block doesn't wait any longer, and a mistake in one block doesn't hold up the others."""
    names = ["one", "two", "three", "four"]; one = SCRIPT.replace("w: p.w * wide", "w: 160.0 * wide")
    for k, n in enumerate(names):
        e.write(f"clips/{n}.blood", one.replace("x: 0.0", f"x: {k * 160}.0")); e.do("add", f"clips/{n}.blood", "--at", 0, "--length", 4, "--track", "front")
    def shows(k): return pixel(e.dir + "/still.png", k * 160 + 80, 200)
    def save(k, color, bad=False): e.write(f"clips/{names[k]}.blood", one.replace("x: 0.0", f"x: {k * 160}.0").replace("0xff0000", f"0x{color:06x}") + ("fn (" if bad else ""))
    e.do("check"); took = []
    for turn in range(2):
        for k, color in enumerate((0x00FF00, 0x0000FF, 0xFFFF00, 0xFF00FF)):
            color ^= 0xFFFFFF * turn; save(k, color); t = time.time(); e.do("check"); took.append(round((time.time() - t) * 1000))
            e.still(1); assert alike(shows(k), (color >> 16, color >> 8 & 255, color & 255)), f"{names[k]} doesn't show what was saved"
    e.reload = sorted(took)[len(took) // 2]
    save(0, 0xFFFFFF, bad=True); assert "clips/one.blood" in e.refuse("check")
    save(1, 0x808080); said = e.refuse("check"); assert "two" not in said, said
    e.still(1); assert alike(shows(1), (128, 128, 128)), "a mistake in one script keeps another from changing"
    # All at once, twice, the second time while the first still compiles.
    for color in (0x202020, 0x00FFFF):
        for k in range(4): save(k, color)
        time.sleep(0.04)
    e.do("check"); e.still(1)
    for k in range(4): assert alike(shows(k), (0, 255, 255)), f"{names[k]} is an old version"
    assert max(took) < 450, f"a reload took {took}"

def test_bad_scripts(e):
    """Whatever a script does wrong, the last version that worked goes on, and somebody says what's wrong and where."""
    begin = "    let color"
    for name, code, said in (
        ("a mistake", SCRIPT.replace("p.h, color: color", "p.hh, color: color"), "clips/title.blood:5"),
        ("a crash", SCRIPT.replace(begin, "    let v: Vec<f32> = []; let bad = v[3]\n" + begin), "line 3"),
        ("a crash near its end", SCRIPT.replace(begin, "    let v: Vec<f32> = [1.0]; let bad = v[if p.t > 3.0 { 7 } else { 0 }]\n" + begin), "line 3"),
        ("a loop without an end", SCRIPT.replace(begin, "    let k = 1.0f32; while k > 0.0 { k += p.t + 1.0 }\n" + begin), "too long"),
        ("too deep", SCRIPT.replace(begin, "    let k = deep(p.t)\n" + begin) + "fn deep(x: f32) -> f32 { deep(x + 1.0) + deep(x) }\n", "crashed"),
        ("no draw", "namespace title\n", "pub fn draw"),
        ("nothing", "", "pub fn draw"),
        ("not text", b"\xff\x00\xfe", "title.blood"),
    ):
        with open(e.dir + "/clips/title.blood", "wb") as f: f.write(code if isinstance(code, bytes) else code.encode())
        code, why = e.ask("check"); assert code, f"{name} isn't found: {why}"
        assert said in why, f"{name}: {why}"
        assert alike(pixel(e.still(1), 300, 200), (255, 0, 0)), f"{name}: the old version is gone"
        assert "MISTAKE in clips/title.blood" in e.do("still", "look.png"), f"{name}: a still doesn't say that it's an old version"
        e.write("clips/title.blood", SCRIPT); e.do("check")
    os.remove(e.dir + "/clips/title.blood")
    assert "There's no file" in e.refuse("check")

def test_controls(e):
    """A script's controls can be set, and refuse what they don't know."""
    e.do("set", "title", "Color=#00ff00", "Wide=0.5")
    still = e.still(1)
    assert alike(pixel(still, 100, 200), (0, 255, 0)) and alike(pixel(still, 500, 200), (0, 0, 0)), "the picture doesn't show it"
    assert "Colour" in e.refuse("set", "title", "Colour=#00ff00")
    assert e.clip("title")["controls"]["Color"] == "#00ff00"

def test_groups(e):
    """Groups move, turn and fade what's in them, also inside of each other."""
    e.write("clips/title.blood", """namespace title
pub fn draw(mut p: bl.Pen) {
    let c = bl.rgb(0x00ff00)
    p.group(bl.Group { x: 100.0 }) { mut p =>
        p.box(x: 0.0, y: 0.0, w: 20.0, h: 20.0, color: c)
        p.group(bl.Group { scale: 2.0, around_x: 0.0, around_y: 0.0 }) { mut p => p.box(x: 50.0, y: 50.0, w: 20.0, h: 20.0, color: c) }
        p.group(bl.Group { turn: 90.0, around_x: 0.0, around_y: 0.0 }) { mut p => p.box(x: 200.0, y: 0.0, w: 40.0, h: 20.0, color: c) }
        p.box(x: 40.0, y: 0.0, w: 20.0, h: 20.0, color: c)
    }
    for i in 0..200u32 { p.group(bl.Group { x: i.to_f32() * 2.0, y: 300.0 }) { mut p => p.box(x: 0.0, y: 0.0, w: 1.0, h: 20.0, color: c) } }
    p.group(bl.Group { opacity: 0.5 }) { mut p => p.box(x: 600.0, y: 0.0, w: 40.0, h: 40.0, color: bl.WHITE) }
    p.box(x: 0.0, y: 340.0, w: 20.0, h: 20.0, color: c)
}
"""); e.do("check"); still = e.still(1)
    for what, x, y, want in (("moved", 110, 10, 255), ("beside it", 90, 10, 0), ("grown in it", 220, 120, 255), ("turned in it", 90, 220, 255), ("after those", 150, 10, 255), ("the last of many", 398, 310, 255), ("below all", 10, 350, 255)):
        got = pixel(still, x, y); assert abs(got[1] - want) < 40, f"{what}: {got} at {x}, {y}"
    half = pixel(still, 620, 20); assert 90 < half[0] < 200, f"half is {half}"

def test_many_shapes(e):
    """A script may draw thousands of things."""
    e.write("clips/title.blood", "namespace title\npub fn draw(mut p: bl.Pen) {\n    for i in 0..3000u32 { p.box(x: (i % 100).to_f32() * 6.4, y: (i / 100).to_f32() * 12.0, w: 5.4, h: 11.0, color: bl.rgb(0x00ff00)) }\n}\n")
    e.do("check"); still = e.still(1)
    for x, y in ((2, 5), (322, 185), (637, 352)): assert alike(pixel(still, x, y), (0, 255, 0), 60), f"nothing at {x}, {y}: {pixel(still, x, y)}"


# ── Hands ────────────────────────────────────────────────────────────────────────────────────

def test_clip_pitch(e):
    """Three cuts of one source rise by half steps of a semitone, then embedded audio drops."""
    e.sound("media/voice.wav", 2)
    voice = e.dir + "/media/voice.wav"
    movie = e.dir + "/media/game.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=160x90:d=2",
                    "-i", voice, movie], check=True)
    def sources():
        return [open(path, "rb").read() for path in (voice, movie)]
    original = sources()
    ids = ["one", "two", "three", "game"]
    for i, name in enumerate(ids):
        e.do("add", "media/game.mp4" if i == 3 else "media/voice.wav", "--at", i, "--id", name, "--length", 1)
    before = [e.clip(name) for name in ids]
    def pitch(name):
        return next((x["set"]["semitones"] for x in e.clip(name).get("effects", []) if x["kind"] == "pitch"), 0)
    e.do("select", "two")
    click_button(e, "Raise clip pitch"); assert pitch("two") == 0.5
    e.poke("key", "z", "cmd"); assert e.clip("two") == before[1]
    e.poke("key", "z", "cmd", "shift"); assert pitch("two") == 0.5
    click_button(e, "Reset clip pitch"); assert pitch("two") == 0
    click_button(e, "Raise clip pitch")
    e.do("select", "three"); e.poke("key", "i", "cmd")
    scroll_to(e, "Pitch (st)"); fill_over(e, "Pitch (st)", "0.5"); e.poke("key", "enter")
    click_button(e, "Pitch (st) up"); assert pitch("three") == 1
    e.poke("key", "i", "cmd")
    e.do("select", "game")
    for x, action in [(-24, "Lower"), (24, "Raise")]:
        e.do("set", "game", f"pitch={x}"); click_button(e, action + " clip pitch"); assert pitch("game") == x
    e.do("set", "game", "pitch=-0.25"); click_button(e, "Lower clip pitch")
    for x in ("-24.01", "24.01", "nan", "bad"): e.refuse("set", "game", "pitch=" + x)
    assert [pitch(name) for name in ids] == [0, .5, 1, -.75]
    for name, old in zip(ids, before):
        clip = e.clip(name); assert len(clip.pop("effects", [])) == (name != "one") and clip == old
    e.do("seek", 1); e.do("play"); e.do("pause")
    e.do("export", "pitch.mp4")
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", e.dir + "/pitch.mp4",
                                   "-ar", "48000", "-ac", "1", "-f", "s16le", "-"])
    samples = struct.unpack(f"<{len(raw)//2}h", raw)
    is_near("duration", len(samples) / 48000, 4, .05)
    for i, shift in enumerate((0, .5, 1, -.75)):
        part = samples[i * 48000 + 4800:(i + 1) * 48000 - 4800]
        hz = sum(a <= 0 < b for a, b in zip(part, part[1:])) / .8
        is_near(ids[i], hz, 440 * 2 ** (shift / 12), 2)
    assert sources() == original


def test_pitch_compatibility(e):
    """An omitted legacy pitch meant -3. A new or reset pitch must survive reopening at zero."""
    e.sound("media/voice.wav", 1)
    e.do("add", "media/voice.wav", "--id", "voice")
    e.do("fx", "voice", "add", "pitch")
    assert e.clip("voice")["effects"][0]["set"]["semitones"] == 0
    e.do("close"); e.window.wait(10); e.window.stdout.close()
    project = e.file()
    next(c for c in project["clips"] if c["id"] == "voice")["effects"] = [{"kind": "pitch"}]
    e.write("project.json", json.dumps(project)); e.open()
    assert e.clip("voice")["effects"][0]["set"]["semitones"] == -3
    e.do("set", "voice", "pitch=0")
    e.do("close"); e.window.wait(10); e.window.stdout.close(); e.open()
    assert e.clip("voice")["effects"][0]["set"]["semitones"] == 0
    e.do("fx", "voice", "off", 1); e.do("set", "voice", "pitch=0.5")
    first, second = e.clip("voice")["effects"]
    assert not first["on"] and second["set"]["semitones"] == .5


def test_clip_volume(e):
    """Click the game footage and adjust its embedded sound independently of a separate audio block."""
    def click(label):
        x, y, w, h = e.where(label)
        e.poke("down", x + w / 2, y + h / 2); e.poke("up", x + w / 2, y + h / 2)
    def pick(id):
        x, _, y = e.place(id)
        e.poke("down", x + 40, y); e.poke("up", x + 40, y)
    def peak():
        line = next(l for l in e.do("levels").splitlines() if l.startswith(track + ":"))
        return float(line.split("loudest moment ")[1].split(" dB")[0])
    os.makedirs(e.dir + "/media", exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=160x90:d=3",
                    "-f", "lavfi", "-i", "sine=frequency=440:duration=3", e.dir + "/media/game.mp4"], check=True)
    e.do("add", "media/game.mp4", "--id", "game", "--at", 0)
    track = e.clip("game")["track"]
    pick("game"); before = peak()
    click("Lower clip volume"); is_near("game sound", peak(), before - 1, 0.2)
    e.poke("key", "z", "cmd"); is_near("undo", peak(), before, 0.2)
    click("Play"); click("Raise clip volume"); click("Pause")
    is_near("boost", peak(), before + 1, 0.2)
    click("Mute clip"); assert e.clip("game")["muted"]
    click("Unmute clip"); click("Reset clip volume"); is_near("reset", peak(), before, 0.2)
    e.do("set", "game", "volume=-6"); is_near("CLI", peak(), before - 6, 0.2)
    e.sound("media/voice.wav", 3); e.do("add", "media/voice.wav", "--at", 0)
    pick("voice"); click("Raise clip volume")
    assert e.clip("voice")["volume"] == 1 and e.clip("game")["volume"] == -6
    for value, button in ((24, "Raise"), (-60, "Lower")):
        e.do("set", "voice", f"volume={value}"); click(button + " clip volume")
        assert e.clip("voice")["volume"] == value

def test_drag_moves(e):
    x0, x1, y = e.place("title"); s = e.state()["zoom"]
    e.drag(x0 + 60, y, 1.5 * s, 0)
    is_near("start", e.clip("title")["start"], 1.5, 0.04); is_near("length", e.clip("title")["length"], 4)
    e.poke("key", "z", "cmd"); is_near("start after undo", e.clip("title")["start"], 0)
    e.poke("key", "z", "cmd", "shift"); is_near("start after redo", e.clip("title")["start"], 1.5, 0.04)

def test_drag_trims(e):
    x0, x1, y = e.place("title"); s = e.state()["zoom"]
    e.drag(x1 - 3, y, -1.0 * s, 0); is_near("length", e.clip("title")["length"], 3, 0.06)
    e.drag(x0 + 3, y, 0.5 * s, 0); c = e.clip("title")
    is_near("start", c["start"], 0.5, 0.06); is_near("its end", c["start"] + c["length"], 3, 0.06); 
    e.sound("media/tone.wav", 3); e.do("add", "media/tone.wav", "--at", 0, "--id", "tone"); x0, x1, y = e.place("tone")
    e.drag(x0 + 3, y, 1.0 * s, 0); c = e.clip("tone"); is_near("a sound goes on from the same place", c["from"], c["start"], 0.001)
    e.drag(x0 + 1.0 * s + 3, y, -2.0 * s, 0); c = e.clip("tone"); is_near("it can't begin before its file", c["start"], 0); is_near("length", c["length"], 3)

def test_drag_snaps(e):
    e.do("new", "other", "--at", 5, "--length", 2)
    x0, x1, y = e.place("other"); s = e.state()["zoom"]
    e.drag((x0 + x1) / 2, y, -1.0 * s + 5, 0); is_near("start", e.clip("other")["start"], 4, 0.001)
    # It can't lie on another block, so it goes to the closest place that's free.
    x0, x1, y = e.place("other"); e.drag((x0 + x1) / 2, y, -1.2 * s, 0); is_near("start", e.clip("other")["start"], 4, 0.001)

def test_drag_to_track(e):
    e.do("track", "add", "back", "--id", "B"); e.do("add", "clips/title.blood", "--at", 0, "--length", 1, "--track", "front", "--id", "up")
    x0, x1, y = e.place("up"); down = e.place("title")[2] - y
    e.drag((x0 + x1) / 2, y, 0, down * 2)
    assert e.clip("up")["track"] == "B", f"it's on {e.clip('up')['track']}"

def test_drag_cancelled(e):
    """Holding a block and pressing Escape puts it back."""
    x0, x1, y = e.place("title"); e.drag(x0 + 60, y, 200, 0, let_go=False)
    assert e.clip("title")["start"] > 0.5, "it doesn't move with the pointer"
    e.poke("key", "escape"); e.poke("up", x0 + 260, y); is_near("start", e.clip("title")["start"], 0)

def three_blocks(e):
    """title on T1 from 0 to 4, near beside it from 5 to 6, and up on a track in front from 1 to 2."""
    e.do("add", "clips/title.blood", "--at", 5, "--length", 1, "--track", "T1", "--id", "near")
    e.do("add", "clips/title.blood", "--at", 1, "--length", 1, "--track", "front", "--id", "up")
    e.do("select", "")
def ids(e): return sorted(c["id"] for c in e.state()["project"]["clips"])

def test_box_deletes(e):
    """A box from an empty place chooses what it touches, on any track, and Backspace deletes that as one step."""
    three_blocks(e); was = e.state()["project"]; z = e.state()["zoom"]
    x0, x1, y = e.place("title"); up = e.place("up")
    # From below the tracks to the block in front. The one beside them isn't touched.
    e.drag(x1 + 0.5 * z, y + 60, up[0] + 10 - x1 - 0.5 * z, up[2] - y - 60)
    s = e.state(); assert sorted(s["selection"]) == ["title", "up"] and s["selected"] == "", s["selection"]
    assert s["project"] == was, "drawing a box changes the video"
    assert "selected: " in e.do("state"); e.where("text:2 clips selected. Backspace deletes them together.")
    e.poke("key", "back"); assert ids(e) == ["near"] and e.state()["selection"] == []
    e.poke("key", "z", "cmd"); assert e.state()["project"] == was, "one step back doesn't bring all of it back"
    e.poke("key", "z", "cmd", "shift"); assert ids(e) == ["near"]
    e.poke("key", "z", "cmd"); time.sleep(0.4); assert e.file()["clips"] == was["clips"]

def test_box_closes_gaps(e):
    """Shift and Backspace also moves up what comes after each of them, on its own track."""
    e.do("remove", "title")
    for k in range(4): e.do("add", "clips/title.blood", "--at", k, "--length", 1, "--track", "T1", "--id", f"c{k}")
    was = e.state()["project"]; z = e.state()["zoom"]; x0, _, y = e.place("c1")
    e.drag(x0 + 0.5 * z, y + 60, z, -60); assert e.state()["selection"] == ["c1", "c2"], e.state()["selection"]
    e.poke("key", "back", "shift"); assert ids(e) == ["c0", "c3"]; is_near("start", e.clip("c3")["start"], 1, 0.001)
    e.poke("key", "z", "cmd"); assert e.state()["project"] == was

def test_box_choice(e):
    """A box over one block chooses it like a click. A press on nothing, Escape and other blocks do what they always did."""
    three_blocks(e); was = e.state()["project"]; z = e.state()["zoom"]
    x0, x1, y = e.place("near")
    def box(let_go=True): e.drag(x1 + 20, y + 60, x0 + 30 - x1 - 20, -60, let_go)
    box(); assert e.state()["selected"] == "near", e.state()["selection"]
    e.poke("down", x1 + 20, y); e.poke("up", x1 + 20, y); assert e.state()["selection"] == [], "a press on nothing keeps the choice"
    # Escape brings back what was chosen before, and the rest of the drag does nothing.
    e.do("select", "title", "up"); box(let_go=False); assert e.state()["selection"] == ["near"]
    e.poke("key", "escape"); e.poke("move", x0 - 200, y); e.poke("up", x0 - 200, y); assert e.state()["selection"] == ["title", "up"]
    # A box over nothing chooses nothing.
    e.drag(x1 + 20, y, 40, 30); assert e.state()["selection"] == []; e.poke("key", "back"); assert e.state()["project"] == was
    # Whoever takes one block of several has that one, and moves only that.
    e.do("select", "title", "near"); e.drag((x0 + x1) / 2, y, z, 0)
    assert e.state()["selection"] == ["near"]; is_near("start", e.clip("near")["start"], 6, 0.04); is_near("the other", e.clip("title")["start"], 0)
    e.do("select", "title", "near"); t0, t1, _ = e.place("title"); e.drag(t1 - 3, y, (t0 - t1) / 4, 0)
    assert e.state()["selection"] == ["title"]; is_near("length", e.clip("title")["length"], 3, 0.06); is_near("the other", e.clip("near")["length"], 1)

def test_box_scrolls(e):
    """The box begins at a place of the timeline, so it grows when somebody scrolls while they draw it."""
    three_blocks(e); e.do("add", "clips/title.blood", "--at", 30, "--length", 2, "--track", "T1", "--id", "far")
    for _ in range(4): e.poke("key", "=", "cmd")
    e.poke("wheel", 600, 700, -9000, 0); s = e.state(); assert s["left"] == 0 and 32 * s["zoom"] > 1300, "it's all in sight already"
    x0, x1, y = e.place("title"); e.drag(400, y + 60, 100, -60, let_go=False); assert e.state()["selection"] == ["title"]
    e.poke("wheel", 500, y, 28 * s["zoom"], 0); assert sorted(e.state()["selection"]) == ["far", "near", "title"], e.state()["selection"]
    e.poke("up", 500, y); e.poke("key", "back"); assert ids(e) == ["up"]

def test_select_several(e):
    """An agent can choose and remove several as well, and other people's edits leave the choice alone."""
    three_blocks(e); was = e.state()["project"]
    assert "nope" in e.refuse("select", "title", "nope"); e.do("select", "title", "near", "title"); assert e.state()["selection"] == ["title", "near"]
    e.do("set", "up", "opacity=0.5"); e.refuse("do", "add clips/title.blood --at 9", "move nope --at 1"); assert e.state()["selection"] == ["title", "near"]
    e.do("remove", "near"); time.sleep(0.1); assert e.state()["selected"] == "title", "what's gone stays chosen"
    e.do("undo", 2); assert e.state()["project"] == was
    e.refuse("remove", "title", "nope"); assert e.state()["project"] == was, "a mistake removes some of them"
    e.do("remove", "title", "near"); assert ids(e) == ["up"]; e.do("undo"); assert e.state()["project"] == was, "it's more than one step"

def test_keys(e):
    e.do("select", "title"); e.do("seek", 1)
    e.poke("key", "right"); is_near("playhead", e.state()["playhead"], 1 + 1 / 30, 0.001)
    e.poke("key", "s"); assert len(e.state()["project"]["clips"]) == 2, "S doesn't split"
    e.poke("key", "back"); assert len(e.state()["project"]["clips"]) == 1, "Backspace doesn't delete"
    e.poke("key", "z", "cmd"); e.poke("key", "z", "cmd"); assert len(e.state()["project"]["clips"]) == 1 and e.clip("title")["length"] == 4

def test_terminal(e):
    """Typing goes to an interactive shell in the project, including when Bloodline itself is the command."""
    e.do("select", "title"); e.do("seek", 1)
    x, y, w, h = e.where("Terminal")
    e.poke("down", x + w/2, y + h/2); e.poke("up", x + w/2, y + h/2)
    _, top, _, height = e.where("Terminal input")
    assert near(top + height, 900), "the terminal isn't at the bottom"
    e.poke("text", "test -t 0 && test -t 1 && pwd > here")
    e.poke("key", "enter")
    e.wait_for("here", e.dir)
    e.poke("text", "echo")
    e.poke("key", "space"); e.poke("key", "s"); e.poke("key", "back")
    e.poke("text", "café >> typed")
    e.poke("key", "enter")
    e.wait_for("typed", "café")
    e.poke("key", "up"); e.poke("key", "enter")
    e.wait_for("typed", "café\ncafé")
    assert len(e.state()["project"]["clips"]) == 1 and e.clip("title")
    is_near("playhead", e.state()["playhead"], 1)
    e.poke("text", "bloodline move title --at 2 && echo done > moved")
    e.poke("key", "enter")
    e.wait_for("moved", "done")
    is_near("moved", e.clip("title")["start"], 2)
    e.poke("key", "j", "cmd")
    e.refuse("where", "Terminal input")
    e.poke("key", "z", "cmd")
    is_near("undone", e.clip("title")["start"], 0)

def test_terminal_session(e):
    """A running job leaves the editor responsive. Hiding and resizing preserve the shell."""
    e.poke("key", "j", "cmd")
    _, top, _, height = e.where("Terminal input")
    e.poke("text", "cd clips && echo $$ > pid && sleep 30")
    e.poke("key", "enter")
    e.wait_for("clips/pid")
    e.do("seek", 1)
    e.poke("key", "c", "ctrl")
    e.poke("text", "pwd > cwd"); e.poke("key", "enter")
    e.wait_for("clips/cwd", e.dir + "/clips")
    e.poke("key", "j", "cmd"); e.poke("key", "j", "cmd")
    e.poke("text", "echo $$ > again"); e.poke("key", "enter")
    e.wait_for("clips/again", e.read("clips/pid").strip())
    e.drag(600, top - 14, 0, -75)
    _, new_top, _, new_height = e.where("Terminal input")
    is_near("height", new_height, height + 75)
    x, y, _, _ = e.where("Track T1")
    e.poke("down", x + 10, y + 10); e.poke("up", x + 10, y + 10)
    e.poke("key", "right")
    is_near("focus back on the timeline", e.state()["playhead"], 1 + 1/30, 0.001)
    e.poke("down", 20, new_top + 8); e.poke("up", 20, new_top + 8)
    e.poke("text", "exit"); e.poke("key", "enter")
    pid = int(e.read("clips/pid"))
    until = time.monotonic() + 4
    while time.monotonic() < until:
        try: os.kill(pid, 0)
        except ProcessLookupError: break
        time.sleep(0.02)
    else: raise AssertionError("shell wasn't reaped")
    e.poke("key", "enter")
    e.poke("text", "pwd > restarted; echo $$ > shell; sh -c 'echo $$ > job; exec sleep 30'")
    e.poke("key", "enter")
    e.wait_for("restarted", e.dir); e.wait_for("job")
    e.do("close"); e.window.wait(5)
    for path in ("shell", "job"):
        try: os.kill(int(e.read(path)), 0)
        except ProcessLookupError: continue
        raise AssertionError(f"{path} still here after closing")

def test_terminal_output(e):
    """Long output scrolls. Both stdout and stderr reach the screen, after wrapping the ring."""
    e.poke("key", "j", "cmd")
    _, top, _, _ = e.where("Terminal input")
    # Fill the ring, leave a page of blank lines, then print two wide lines on different streams.
    e.poke("text", "print -l {1..1400}; repeat 20 echo; echo X{1..40}; echo E{1..40} >&2; echo done > printed")
    e.poke("key", "enter")
    e.wait_for("printed", "done")
    def ink():
        # Count bright pixels far to the right of the prompt, excluding the header.
        crop = f"scale=1440:900,crop=200:180:420:{int(top)},format=gray"
        data = subprocess.check_output(["ffmpeg", "-v", "error", "-i", e.shot(), "-vf", crop, "-f", "rawvideo", "-"])
        return [sum(b > 80 for b in data[i:i+3600]) for i in range(1200, len(data)-3599, 3600)]
    # The marker can precede the frame that presents the last chunk of output.
    until = time.monotonic() + 4
    while time.monotonic() < until:
        if sum(n > 70 for n in ink()) == 2: break
    else: raise AssertionError("stdout or stderr missing from the pane")
    e.poke("wheel", 100, top + 20, 0, -180)
    assert not any(ink()), "scrolling didn't reveal the blank page"

def test_no_buttons(e):
    """The main toolbar stays compact. Asset actions belong in the library."""
    e.do("select", "title"); e.where("Play")
    for label in ("New script", "Add files", "Export as a movie", "Cut at the playhead", "Remove", "Duplicate", "Undo", "Redo", "Add an effect", "New track", "Hide T1", "Mute T1", "Open the code", "Name of the clip", "Let this project's films run"):
        assert "Nothing here is called" in e.refuse("where", label), f"there's still something called {label}"

def test_app_elsewhere(e):
    """The app works from any folder, and macOS accepts how it's signed."""
    app = e.dir + "/Else.app"; subprocess.run(["cp", "-R", ROOT + "/target/Bloodline.app", app], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    r = subprocess.run([app + "/Contents/MacOS/bloodline", "check", "--project", e.dir], capture_output=True, text=True); assert r.returncode == 0, r.stdout + r.stderr
    e.do("close"); e.window.wait(10); e.window.stdout.close(); e.window = None
    r = subprocess.run([app + "/Contents/MacOS/bloodline", "check", "--project", e.dir], capture_output=True, text=True, timeout=60); assert "All is well" in r.stdout, r.stdout + r.stderr

def test_scrub(e):
    s = e.state()["zoom"]; e.drag(148 + 1 * s, 621, 1 * s, 0); is_near("playhead", e.state()["playhead"], 2, 0.04)


# ── Commands and the file ────────────────────────────────────────────────────────────────────

def test_commands(e):
    """The same commands, with and without an open editor."""
    for opened in (True, False):
        if not opened: e.do("close"); e.window.wait(10)
        e.do("move", "title", "--at", 1); e.do("split", "title", "--at", 3); second = next(c["id"] for c in e.state()["project"]["clips"] if c["id"] != "title")
        is_near("length", e.clip("title")["length"], 2); is_near("second", e.clip(second)["start"], 3); is_near("from", e.clip(second)["from"], 2)
        e.do("trim", second, "--length", 1); is_near("length", e.clip(second)["length"], 1)
        assert "no room" in e.refuse("move", second, "--at", 1.5)
        e.do("fx", "title", "add", "blur", "radius=10"); e.do("fx", "title", "remove", "blur")
        e.do("copy", "title", "--at", 6, "--track", "front"); assert len(e.state()["project"]["clips"]) == 3
        for bad in (("move", "nobody", "--at", 1), ("set", "title", "opacity=5"), ("set", "title", "what=5"), ("fx", "title", "add", "magic"), ("add", "nothing.mp4"), ("dance",), ("trim", "title", "--length", "abc")): e.refuse(*bad)
        assert "opacity" not in e.clip("title")
        for c in e.state()["project"]["clips"]:
            if c["id"] != "title": e.do("remove", c["id"])
        e.do("set", "title", "start=0", "length=4", "from=0")
    e.window = None

def test_video_size(e):
    """The video gets another size with a command, open and closed: the picture, the window, the movie and the file have it, and the blocks stay."""
    def size(): p = e.state()["project"]; return p["width"], p["height"]
    def still(at=1): path = e.still(at); s = probe(path)["streams"][0]; return path, (s["width"], s["height"])
    # Something at the bottom right shows that scripts are told the new size, and that nothing is stretched or cut off.
    e.write("clips/title.blood", SCRIPT.replace("p.box(x: 0.0", "p.box(x: p.w - 40.0, y: p.h - 40.0, w: 40.0, h: 40.0, color: bl.rgb(0x00ff00))\n    p.box(x: 0.0").replace("h: p.h,", "h: p.h - 40.0,"))
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=640x360", "-frames:v", "1", e.dir + "/wide.png"], check=True)
    e.do("add", "wide.png", "--at", 0, "--length", 1, "--track", "front", "--id", "wide"); e.do("set", "wide", "y=100", "scale=0.5"); e.do("set", "title", "Wide=1")
    e.do("check"); blocks = e.state()["project"]["clips"]
    for opened in (True, False):
        if not opened: e.do("close"); e.window.wait(10); e.do("set", "video", "width=640", "height=360")
        said = e.do("set", "video", "width=1080", "height=1920"); assert "1080x1920" in said and "30 fps" in said, said
        assert size() == (1080, 1920) and e.state()["project"]["clips"] == blocks, "a block changed with the video"
        path, got = still(2); assert got == (1080, 1920), got
        assert alike(pixel(path, 1070, 1910), (0, 255, 0)) and alike(pixel(path, 1070, 1800), (255, 0, 0)) and alike(pixel(path, 5, 5), (255, 0, 0)), "the script isn't drawn in the new size"
        # As wide as the video at scale 1, so half of that here: 540 by 304 pixels, 100 below the middle.
        path, _ = still(0.5); inside, above, beside = pixel(path, 540, 1060), pixel(path, 540, 890), pixel(path, 200, 1060)
        assert inside[2] > 200 and above[0] > 200 and beside[0] > 200, f"the picture doesn't fit: {inside}, {above}, {beside}"
        assert e.do("check").startswith("All is well")
        # None of these changes anything, not even the half that would have been right.
        for bad, why in ((("width=720", "height=1281"), "even"), (("width=720", "height=9"), "16 to 7680"), (("width=7682",), "7680"), (("width=720.5",), "whole number"), (("fps=29.97",), "whole number"), (("width=720", "size=9"), "no size"), (("height=tall",), "needs a number")):
            assert why in e.refuse("set", "video", *bad); assert size() == (1080, 1920), f"{bad} changed something"
        if opened:
            e.poke("move", 1, 1); assert e.shot()
            e.do("undo"); assert size() == (640, 360), "width and height aren't one step"; assert still(2)[1] == (640, 360)
            e.do("redo"); assert size() == (1080, 1920) and still(2)[1] == (1080, 1920)
            wait_for(lambda: (e.file()["width"], e.file()["height"]) == (1080, 1920))
    e.window = None; assert (e.file()["width"], e.file()["height"]) == (1080, 1920)
    e.do("set", "title", "length=1"); e.do("export", "out.mp4"); v = next(s for s in probe(e.dir + "/out.mp4")["streams"] if s["codec_type"] == "video")
    assert (v["width"], v["height"]) == (1080, 1920) and "rotation" not in str(v), v

def test_frames(e):
    """At 60 frames a second every block shows the right pictures, also after the file was written and read again, and no frame is empty."""
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=black:s=64x64:r=60:d=1", "-vf", "geq=lum='16+N*3':cb=128:cr=128", "-pix_fmt", "yuv420p", "-crf", "0", "-preset", "ultrafast", e.dir + "/count.mp4"], check=True)
    e.do("close"); e.window.wait(10); e.window = None
    e.do("set", "video", "width=64", "height=64", "fps=60"); e.do("remove", "title")
    e.do("add", "count.mp4", "--at", 7 / 60, "--from", 5 / 60, "--length", 10 / 60, "--id", "a"); e.do("add", "count.mp4", "--at", 17 / 60, "--from", 20 / 60, "--length", 10 / 60, "--id", "b", "--track", e.clip("a")["track"])
    def shown(): return [round(pixel(e.still(repr(f / 60)), 30, 30)[0] * 219 / 255 / 3) for f in range(7, 27)]
    want = [*range(5, 15), *range(20, 30)]; got = shown(); assert got == want, got
    # Files from before had four digits.
    p = e.file()
    for c in p["clips"]: c.update({k: round(c[k], 4) for k in ("start", "length", "from")})
    e.write("project.json", json.dumps(p)); got = shown(); assert got == want, f"with four digits: {got}"

def test_punch(e):
    """A punch-in begins larger around its point, slows down and stops, and the second half of a split doesn't do it again."""
    e.write("clips/title.blood", "namespace title\npub fn draw(mut p: bl.Pen) { p.box(x: p.w * 0.5 - 50.0, y: p.h * 0.5 - 50.0, w: 100.0, h: 100.0, color: bl.rgb(0x00ff00)) }\n"); e.do("check")
    e.do("fx", "title", "add", "punch", "amount=1", "seconds=1", "y=50")
    def box(at):
        path = e.still(at); green = lambda x, y: pixel(path, x, y)[1] > 128
        return sum(green(x, 180) for x in range(160, 480, 4)) * 4, next(y for y in range(359, 0, -2) if green(320, y))
    # The bottom edge is the point that stays: 50 below the middle of 360.
    for at, wide in ((0, 200), (0.5, 125), (1, 100), (2, 100)): got = box(at); is_near(f"the width at {at}", got[0], wide, 6); is_near(f"the bottom at {at}", got[1], 230, 3)
    assert "amount" in e.refuse("fx", "title", "set", "punch", "amount=9")
    e.do("split", "title", "--at", 2); second = next(c for c in e.state()["project"]["clips"] if c["id"] != "title")
    assert not second.get("effects") and e.clip("title")["effects"][0]["kind"] == "punch"

def test_import(e):
    """An edit made for Bloodshot becomes a project: the media copied, everything in its place, and what's missing is said."""
    src = tempfile.mkdtemp(prefix="bloodline-edit-"); to = src + "/made/video"
    try:
        for d in ("game", "see", "bs"): os.mkdir(f"{src}/{d}")
        for path, color, size in (("game/a.mp4", "red", "108x116"), ("see/a.mp4", "blue", "120x80")): subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color={color}:s={size}:r=60:d=2", "-pix_fmt", "yuv420p", f"{src}/{path}"], check=True)
        e.sound("tone.wav", 1); shutil.move(e.dir + "/tone.wav", src + "/bs/tone.wav")
        ease = lambda a: [{"at": 0, "value": 1 + a, "ease": "bezier", "bezier": [.33, .67, .67, 1]}, {"at": 9, "value": 1}]
        edit = {"version": 1, "rate": "60", "size": [108, 192], "media": {"game": "../game/a.mp4", "face": "../see/a.mp4", "tone": "tone.wav", "words": {"type": "text", "text": "Hi"}}, "markers": {"drop": 30}, "clips": [
            {"id": "play", "src": "game", "track": 1, "at": 0, "in": 5, "duration": 61, "audio": False, "rect": [0, 76, 108, 116], "fit": "cover", "transform": {"scale_x": ease(.09), "scale_y": ease(.09), "anchor_y": 76}},
            {"id": "look", "src": "face", "track": 0, "at": 0, "in": 0, "duration": 61, "audio": False, "rect": [-6, 0, 120, 80], "fit": "cover", "speed": "209/250"},
            {"id": "tone", "src": "tone", "track": 10, "at": 7, "in": 0, "duration": 30, "video": False, "gain_db": -8.5, "fade_out": 6},
            {"id": "words", "src": "words", "track": 2, "at": 0, "in": 0, "duration": 30},
            {"id": "glow", "src": "game", "track": 1, "at": 61, "in": 0, "duration": 20, "audio": False, "opacity": 0.5, "effects": [{"type": "blur"}]}]}
        file = src + "/bs/edit.json"
        def save(): open(file, "w").write(json.dumps(edit))
        save(); before = {p: open(f"{src}/{p}", "rb").read() for p in ("game/a.mp4", "see/a.mp4", "bs/tone.wav", "bs/edit.json")}
        said = e.do("create", to, "--from", file)
        assert "drop at 0.5 s" in said and "words: the whole clip is left out" in said and "glow: its effects are left out" in said and "play:" not in said and "look:" not in said, said
        assert all(open(f"{src}/{p}", "rb").read() == b for p, b in before.items()), "the original changed"
        def ask(*words): return subprocess.run([BLOODLINE, *map(str, words), "--project", to], capture_output=True, text=True, env=e.env)
        p = json.loads(ask("state", "--json").stdout)["project"]; clips = {c["id"]: c for c in p["clips"]}
        assert (p["width"], p["height"], p["fps"]) == (108, 192, 60) and [t["id"] for t in p["tracks"]] == ["T1", "T0", "T10"], p
        # Two files with one name both come along, whatever they're called.
        names = {c["src"] for c in p["clips"]}; assert len(names) == 3 and {open(f"{to}/{n}", "rb").read() for n in names} == {before[k] for k in before if k != "bs/edit.json"}, names
        for id, want in (("play", {"y": 38, "from": 5 / 60, "length": 61 / 60, "muted": True}), ("look", {"y": -56, "speed": .836, "scale": 120 / 108}), ("tone", {"start": 7 / 60, "length": .5, "volume": -8.5 - 3.0103, "fade_out": .1}), ("glow", {"start": 61 / 60, "opacity": .5})):
            for k, v in want.items(): is_near(f"{k} of {id}", clips[id][k], v, 0.0001)
        punch = clips["play"]["effects"][0]; assert punch["kind"] == "punch" and near(punch["set"]["amount"], .09, .001) and near(punch["set"]["y"], -20, .001), punch
        assert "All is well" in ask("check").stdout; still = src + "/still.png"; ask("still", still, "--at", 0.5)
        assert alike(pixel(still, 54, 74), (0, 0, 255), 40) and alike(pixel(still, 54, 78), (255, 0, 0), 40), "the pictures aren't where they were"
        # Refused as a whole, and nothing stays behind.
        for change, why in (({"rate": "23.976"}, "frames a second"), ({"version": 2}, "isn't an edit"), ({"media": {**edit["media"], "tone": "../no.wav"}}, "isn't there"), ({"media": {**edit["media"], "tone": "edit.json"}}, "Only video")):
            was = dict(edit); edit.update(change); save(); assert why in e.refuse("create", src + "/made/bad", "--from", file); edit.clear(); edit.update(was)
        save(); assert "already" in e.refuse("create", to, "--from", file); assert os.listdir(src + "/made") == ["video"], os.listdir(src + "/made")
    finally: shutil.rmtree(src, ignore_errors=True)

def test_skill(e):
    """Agents read the skill and not `bloodline help`, so what scripts and films can do has to be the same in both."""
    text = open(os.path.join(ROOT, "skills", "bloodline", "scripts.md")).read()
    for topic in ("script", "film"): assert e.do("help", topic) in text, f"skills/bloodline/scripts.md isn't what `bloodline help {topic}` says"

def test_names(e):
    """A name means one thing, and whoever has none gets a free one."""
    e.sound("media/T1.wav", 1); e.do("add", "media/T1.wav", "--at", 0); assert e.clip("T1-2"), "a clip is called like a track"
    assert "both called" in e.refuse("set", "title", "id=T1"); assert e.clip("title")
    e.do("new", "video"); assert e.clip("video-2"); e.do("copy", "title"); assert e.clip("title-2")
    e.do("set", "title", "id=intro"); assert e.clip("intro") and e.clip("intro")["src"] == "clips/title.blood"

def test_undo(e):
    was = e.state()["project"]
    e.do("move", "title", "--at", 2); e.do("set", "title", "opacity=0.5"); e.do("split", "title", "--at", 3); e.do("undo", 3)
    assert e.state()["project"] == was, "undo leaves something behind"
    e.do("redo", 3); assert len(e.state()["project"]["clips"]) == 2 and e.clip("title")["opacity"] == 0.5

def test_outside(e):
    """Another program writes project.json. The editor takes it over, and shows whose block changed."""
    p = e.file(); p["clips"][0]["start"] = 2; e.write("project.json", json.dumps(p)); time.sleep(0.15)
    is_near("start", e.clip("title")["start"], 2); assert e.state()["flashing"] == ["title"]
    e.write("project.json", '{ "version": 1, "clips": [ oh'); time.sleep(0.15)
    is_near("start", e.clip("title")["start"], 2); assert "project.json" in e.refuse("check")
    e.write("project.json", json.dumps(p)); time.sleep(0.15); e.do("check")
    e.do("undo"); is_near("start after undo", e.clip("title")["start"], 0); time.sleep(0.3); is_near("in the file", e.file()["clips"][0]["start"], 0)

def test_files_change(e):
    """A picture and a sound that somebody saves again are new on screen and on the timeline, also while the video plays."""
    def paint(color): subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"color={color}:s=64x64", "-frames:v", "1", e.dir + "/media/card.png"], check=True)
    def middle(): e.still(0.5); return pixel(e.dir + "/still.png", 320, 180)
    e.sound("media/tone.wav", 3); paint("red"); e.do("remove", "title")
    e.do("add", "media/card.png", "--at", 0); e.do("add", "media/tone.wav", "--at", 0); e.do("set", "card", "length=20"); e.do("check")
    r, g, b = middle(); assert r > 200 and g < 60, (r, g, b)
    e.do("play"); time.sleep(0.3); paint("lime"); until = time.time() + 5
    while time.time() < until and middle()[1] < 200: time.sleep(0.05)
    r, g, b = middle(); assert g > 200 and r < 60, f"still the old picture: {(r, g, b)}"
    assert e.state()["playing"], "it stopped"
    os.remove(e.dir + "/media/card.png"); until = time.time() + 5
    while time.time() < until and "There's no file media/card.png" not in e.do("state"): time.sleep(0.05)
    assert "There's no file media/card.png" in e.refuse("check"); paint("blue"); e.do("pause"); time.sleep(0.7)
    e.do("check"); r, g, b = middle(); assert b > 200 and g < 60, f"it's back, but not on screen: {(r, g, b)}"

def test_films_ask(e):
    """A film is a whole program. One that came with somebody else's project doesn't run before somebody allowed it."""
    p = e.file(); os.makedirs(e.dir + "/films"); e.write("films/theirs.blood", "namespace theirs\npub fn main() -> u8 { 0u8 }\n")
    p["clips"][0]["src"] = "films/theirs.blood"; e.write("project.json", json.dumps(p)); time.sleep(0.2)
    said = e.refuse("check"); assert "bloodline allow" in said, said
    assert "bloodline allow" in e.refuse("export", "out.mp4"); assert not e.state()["scripts"][-1]["note"], "it runs already"
    e.do("select", "title"); x, y, w, h = e.where("Let this project's films run"); e.poke("down", x + w / 2, y + h / 2); e.poke("up", x + w / 2, y + h / 2)
    time.sleep(0.3); s = next(s for s in e.state()["scripts"] if s["src"] == "films/theirs.blood"); assert s["note"] == "compiling", s

def test_one_editor(e):
    """Even if the first editor is busy, a second one can't take its command socket."""
    e.window.send_signal(signal.SIGSTOP)
    try:
        r = subprocess.run([BLOODLINE, "open", e.dir, "--window", "--hidden", "yes", "--quiet", "yes"],
                           capture_output=True, text=True, timeout=6)
        assert r.returncode and "open already" in r.stderr, r.stderr
    finally:
        e.window.send_signal(signal.SIGCONT)
    assert e.state()["open"]

def test_saved_after_kill(e):
    """What was done is in the file a moment later, whatever happens to the editor."""
    e.do("move", "title", "--at", 1); time.sleep(0.4); e.window.kill(); e.window.wait(); is_near("start", e.file()["clips"][0]["start"], 1)
    assert not e.state()["open"]; e.window.stdout.close(); e.open(); is_near("start", e.clip("title")["start"], 1)


# ── Playing and exporting ────────────────────────────────────────────────────────────────────

def monitor(e, before, after):
    x, y, w, h = e.where(f"Playback volume {before}%")
    e.drag(x + w / 2, y + h / 2, (w - 10) * (after / 100 - .5), 0)
    e.where(f"Playback volume {max(0, min(100, after))}%")


def test_monitor(e):
    """Listening quietly leaves the mix, the file and undo alone."""
    e.sound("library/tone.wav", 4)
    e.do("add", "library/tone.wav", "--at", 0, "--id", "tone")
    levels = e.do("levels")
    before = e.read("project.json")
    e.do("play", 0)
    monitor(e, 100, 25)
    monitor(e, 25, -10)
    at = e.state()["playhead"]
    wait_for(lambda: e.state()["playhead"] > at)
    e.do("pause")
    assert e.do("levels") == levels
    open_library(e, "Play library/tone.wav")
    click_button(e, "Play library/tone.wav")
    wait_for(lambda: preview(e)["at"] > 0)
    monitor(e, 0, 50)
    assert preview(e)["playing"]
    monitor(e, 50, 110)
    click_button(e, "Close preview")
    assert e.read("project.json") == before
    e.do("undo")
    assert e.clip("tone") is None


def test_play(e):
    """A second of playing takes a second, and it stops at the end."""
    e.sound("media/tone.wav", 3); e.do("add", "media/tone.wav", "--at", 0)
    t = time.time(); e.do("play", 0); time.sleep(1.5); at, took = e.state()["playhead"], time.time() - t
    is_near("playhead", at, took, 0.25)
    e.do("pause"); at = e.state()["playhead"]; time.sleep(0.3); assert e.state()["playhead"] == at and not e.state()["playing"]
    e.do("play", 3.5); time.sleep(1); s = e.state(); assert not s["playing"]; is_near("playhead", s["playhead"], 4)

def test_reload_while_playing(e):
    e.do("play", 0); e.write("clips/title.blood", SCRIPT.replace("0xff0000", "0x00ff00")); e.do("check"); s = e.state()
    assert s["playing"] and "title" in s["flashing"], "it stops playing"

def test_export(e):
    """The movie is as long as the timeline, shows what the editor showed, and has the sound at the right moment."""
    e.sound("media/tone.wav", 1, hz=1000); e.do("add", "media/tone.wav", "--at", 2, "--id", "tone"); e.do("set", "title", "length=3")
    monitor(e, 100, 0)  # Export must still contain the full-level tone.
    out = e.do("export", "out.mp4"); path = e.dir + "/out.mp4"; assert path in out, out
    p = probe(path); kinds = {s["codec_type"]: s for s in p["streams"]}
    assert (kinds["video"]["width"], kinds["video"]["height"], kinds["video"]["nb_frames"]) == (640, 360, "90"), kinds["video"]
    is_near("length", float(p["format"]["duration"]), 3, 0.05)
    frame = e.dir + "/frame.png"; subprocess.run(["ffmpeg", "-v", "error", "-ss", "1", "-i", path, "-frames:v", "1", frame]); got = pixel(frame, 300, 200)
    assert alike(got, (255, 0, 0), 40), f"the picture is {got}"
    def loud(a, b):
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ss", str(a), "-to", str(b), "-ac", "1", "-f", "s16le", "-"], capture_output=True).stdout
        v = struct.unpack(f"<{len(raw) // 2}h", raw); return math.sqrt(sum(x * x for x in v) / max(len(v), 1)) / 32768
    assert loud(0.2, 1.9) < 0.002 and near(loud(2.1, 2.9), 0.25 / math.sqrt(2), 0.03), f"sound: {loud(0.2, 1.9)}, then {loud(2.1, 2.9)}"
    # And back in, as a video.
    e.do("add", "out.mp4", "--at", 4, "--id", "movie"); is_near("length", e.clip("movie")["length"], 3, 0.05)
    got = pixel(e.still(5), 300, 200); assert alike(got, (255, 0, 0), 40), f"as a video it is {got}"

def test_export_refuses(e):
    """No movie with a hole in it."""
    e.write("clips/title.blood", SCRIPT + "oops"); assert "title.blood" in e.refuse("export", "out.mp4")
    assert not os.path.exists(e.dir + "/out.mp4")

def test_sound_effects(e):
    """Effects work on a clip, a track and the whole video, and can be heard in the export."""
    e.sound("media/tone.wav", 2, hz=1000, loud=0.9); e.do("add", "media/tone.wav", "--at", 0, "--id", "tone"); track = e.clip("tone")["track"]; e.do("set", "title", "length=2")
    def loud():
        e.do("export", "out.mp4"); raw = subprocess.run(["ffmpeg", "-v", "error", "-i", e.dir + "/out.mp4", "-ss", "1", "-to", "1.5", "-ac", "1", "-f", "s16le", "-"], capture_output=True).stdout
        v = struct.unpack(f"<{len(raw) // 2}h", raw); return 20 * math.log10(max(math.sqrt(sum(x * x for x in v) / len(v)) / 32768, 1e-6))
    plain = loud(); is_near("a tone", plain, 20 * math.log10(0.9 / math.sqrt(2)), 1.0)
    e.do("fx", "tone", "add", "compressor", "threshold=-24", "ratio=4", "makeup=0"); squeezed = loud(); assert squeezed < plain - 8, f"compressed: {squeezed}, before {plain}"
    e.do("fx", "tone", "remove", 1); e.do("set", track, "volume=-12"); is_near("quieter track", loud(), plain - 12, 0.5)
    e.do("set", track, "volume=0"); e.do("fx", "video", "add", "limiter", "ceiling=-12"); assert loud() < plain - 5


# ── 3D films, in the background ─────────────────────────────────────────────────────────────

def slow_film(e):
    def wait(what, until, seconds=150):
        end = time.time() + seconds
        while time.time() < end:
            s = e.state()
            if until(next(x for x in s["scripts"] if x["src"] == "films/ball.blood"), s): return s
            time.sleep(0.1)
        raise AssertionError(f"{what}: {e.do('state')}")
    def middle(): e.still(0.1); return pixel(e.dir + "/still.png", 480, 300)
    e.do("remove", "title"); e.do("new", "ball", "--film")
    # Cheap: a red wall that fills the picture, for less than half a second.
    short = e.read("films/ball.blood").replace("ms(3000)", "ms(400)").replace("spp: 48u32", "spp: 4u32").replace("Mesh3D.sphere(0.42, 5)", "Mesh3D.sphere(2.6, 5)").replace("exposure: 1.1", "exposure: 6.0")
    e.write("films/ball.blood", short)
    said = e.do("check"); assert "All is well" in said, said
    wait("the length", lambda f, s: near(s["project"]["clips"][0]["length"], 0.4, 0.05), 10)
    r, g, b = middle(); assert r > 60 and r > 2 * g and r > 2 * b, f"not red: {(r, g, b)}"
    wait("in full", lambda f, s: not f["note"] and not s["flashing"])

    # Saved again: the old picture stays until there's a new one, and then the block flashes.
    blue = short.replace("albedo: v(0.62, 0.02, 0.03)", "albedo: v(0.02, 0.03, 0.62)"); assert blue != short
    e.write("films/ball.blood", blue.replace("0.62)", "0.1)")); time.sleep(1.5); e.write("films/ball.blood", blue)
    r, g, b = middle(); assert r > 60 and r > 2 * b, f"the old picture is gone already: {(r, g, b)}"
    wait("the flash", lambda f, s: "ball" in s["flashing"])
    r, g, b = middle(); assert b > 60 and b > 2 * r, f"not blue: {(r, g, b)}"

    # A mistake says where it is, and the block goes on with what it had.
    wait("in full", lambda f, s: not f["note"])
    line = next(i for i, l in enumerate(blue.split("\n"), 1) if "let t = bloodshot.secs" in l)
    e.write("films/ball.blood", blue.replace("bloodshot.secs(", "bloodshot.seconds("))
    said = e.refuse("check"); assert "films/ball.blood" in said and str(line) in said and "bl_ball" not in said, said
    r, g, b = middle(); assert b > 60 and b > 2 * r, f"a mistake took the picture away: {(r, g, b)}"
    assert "ball" in e.refuse("export", "out.mp4")

    # An export wants all of it, not a draft, also while the editor is making the same film.
    e.write("films/ball.blood", blue.replace("exposure: 6.0", "exposure: 6.5")); time.sleep(0.5)
    r = subprocess.run([BLOODLINE, "export", "out.mp4"], cwd=e.dir, capture_output=True, text=True, timeout=200); assert r.returncode == 0, r.stdout + r.stderr
    v = next(x for x in probe(e.dir + "/out.mp4")["streams"] if x["codec_type"] == "video"); assert (v["width"], v["height"]) == (960, 540), v
    r, g, b = pixel(e.dir + "/out.mp4", 480, 300); assert b > 60 and b > 2 * r, f"in the export: {(r, g, b)}"
    wait("in full", lambda f, s: not f["note"])

    # Opened again, nothing is rendered a second time.
    e.ask("close"); e.window.wait(10); e.window.stdout.close(); began = time.time(); e.open()
    assert time.time() - began < 5, "opening rendered the film again"
    r, g, b = middle(); assert b > 60 and b > 2 * r, f"opened again: {(r, g, b)}"


def test_centered(e):
    """Words in the middle are in the middle, and `p.wide` knows how wide they are."""
    for words, weight in (("Harbour Swim", "Bold"), ("Café Ünique", "Regular"), ("illicit", "Medium"), ("MONO wide", "Mono")):
        e.write("clips/title.blood", f"""namespace title
pub fn draw(mut p: bl.Pen) {{
    p.text("{words}", x: 320.0, y: 100.0, size: 60.0, align: .Center, weight: .{weight}, color: bl.rgb(0xff0000))
    p.text("{words}", x: 640.0, y: 180.0, size: 60.0, align: .Right, weight: .{weight}, color: bl.rgb(0xff0000))
    p.box(x: 0.0, y: 260.0, w: p.wide("{words}", size: 60.0, weight: .{weight}), h: 40.0, color: bl.rgb(0xff0000))
}}
"""); path = e.still(1)
        def span(y, h):
            raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", f"format=rgb24,crop=640:{h}:0:{y}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True).stdout
            on = [x for x in range(640) if any(raw[(k * 640 + x) * 3] > 120 for k in range(h))]; return on[0], on[-1]
        a, b = span(60, 80); is_near(f"the middle of {words}", (a + b) / 2, 320, 4); is_near(f"the width of {words}", span(260, 40)[1], b - a, 9)
        is_near(f"the right end of {words}", span(140, 80)[1], 636, 5)

def test_newcomer(e):
    """What somebody ran into who had only read the skill."""
    e.sound("media/tone.wav", 3)
    assert "no option --form" in e.refuse("add", "media/tone.wav", "--form", 1); assert "Values of a clip" in e.do("export", "--help"); assert not [f for f in os.listdir(e.dir) if f.endswith(".mp4")], "asking for help exports"
    e.do("add", "media/tone.wav", "--from", 1, "--at", 4); c = e.clip("tone"); is_near("from", c["from"], 1); is_near("what's left of it", c["length"], 2); assert "from=1" in e.do("state")
    e.refuse("add", "media/tone.wav", "--from", 3)
    # A picture asked for right after saving shows what was saved.
    e.write("clips/title.blood", SCRIPT.replace("0xff0000", "0x00ff00")); assert alike(pixel(e.still(1), 300, 200), (0, 255, 0)), "a still shows the script as it was before"
    assert "the video goes from 0 to 6" in e.refuse("still", "x.png", "--at", 9)
    said = e.do("still", "sheet.png", "--at", "0,1,5"); assert "0 1 5" in said, said; v = probe(e.dir + "/sheet.png")["streams"][0]; assert v["width"] == 1920, v
    assert alike(pixel(e.dir + "/sheet.png", 1400, 200), (0, 255, 0)) and alike(pixel(e.dir + "/sheet.png", 400, 900), (0, 0, 0)), "the wrong frames are on the sheet"
    # A script that's off the timeline doesn't matter any more, whatever happens to it.
    e.do("new", "probe", "--at", 6); e.write("clips/probe.blood", "namespace probe\npub fn"); assert "probe" in e.refuse("check")
    e.do("remove", "probe"); assert "All is well: 1 script" in e.do("check"); os.remove(e.dir + "/clips/probe.blood"); time.sleep(0.1); assert "probe" not in e.do("check") + e.do("still", "x.png")
    # A script that crashes later on stops an export too, before there's half a movie.
    e.write("clips/title.blood", SCRIPT.replace("    let color", "    let v: Vec<f32> = [1.0]; let bad = v[if p.t > 3.0 { 7 } else { 0 }]\n    let color")); assert "title" in e.refuse("export", "out.mp4"); assert not os.path.exists(e.dir + "/out.mp4")

def test_verify_video(e):
    """The video Inspector runs both reports on the current cut, without changing it."""
    e.sound("media/tone.wav", 3, 440, 0.5)
    e.do("add", "media/tone.wav", "--at", 0)
    e.do("set", "tone", "volume=-6")
    e.sound("media/short.wav", 2, 440, 0.5)
    os.replace(e.dir + "/media/short.wav", e.dir + "/media/tone.wav")
    wait_for(lambda: e.ask("check")[0] != 0)
    e.do("select", "video")
    before = e.state()["project"]
    assert "tone (media/tone.wav): source ends 1 s early" in e.refuse("check")
    assert "loudest moment -12 dB" in e.do("levels")
    e.poke("key", "i", "cmd")
    wait_for(lambda: shows(e, "Check project"))
    click_button(e, "Check project")
    wait_for(lambda: shows(e, "text:tone (media/tone.wav): source ends 1 s early."))
    click_button(e, "Measure loudness")
    measured = e.do("levels")
    wait_for(lambda: shows(e, "text:" + measured))
    assert e.state()["project"] == before
    e.do("set", "tone", "length=2", "muted=true")
    assert "All is well" in e.do("check")
    assert "Whole video: silent" in e.do("levels")


def pause_test_meter(e):
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=440:duration=60", e.dir + "/tone.wav"], check=True)
    e.do("add", "tone.wav", "--at", 0)
    e.poke("key", "escape"); e.poke("key", "i", "cmd")
    wait_for(lambda: shows(e, "Measure loudness"))
    click_button(e, "Measure loudness")
    # Pause only the meter spawned by this test's private editor.
    def meter():
        r = subprocess.run(["pgrep", "-P", str(e.window.pid), "-f", "task-levels"], capture_output=True, text=True)
        return r.stdout.strip()
    wait_for(meter)
    pid = int(meter())
    os.kill(pid, signal.SIGSTOP)
    return meter


def slow_meter(e):
    """A frozen worker times out two minutes after its last progress, releasing queued work."""
    from pathlib import Path
    meter = pause_test_meter(e)
    cache, = Path(CACHES).glob("*/meter")
    time.sleep(5)
    # Stand in for the suspended worker reporting a later phase.
    cache.write_text("Measuring whole video")
    wait_for(lambda: shows(e, "text:Measuring whole video"))
    advanced = time.monotonic()
    click_button(e, "Check project")
    time.sleep(117)
    assert meter() and shows(e, "Stop measuring")
    wait_for(lambda: shows(e, "text:No progress for two minutes (Measuring whole video). Check the project and retry."), 10)
    assert time.monotonic() - advanced >= 119 and not meter()
    wait_for(lambda: shows(e, "text:LAST CHECK"))
    click_button(e, "Measure loudness")
    wait_for(lambda: shows(e, "text:LAST MEASUREMENT"))
    assert not shows(e, "text:MEASUREMENT FAILED")


def test_measure_feedback(e):
    """A stalled meter gives elapsed time, can be stopped and retries after a source error."""
    meter = pause_test_meter(e)
    wait_for(lambda: shows(e, "text:Measuring… 1 s"))
    wait_for(lambda: shows(e, "text:Long sources and effects can take time. You can keep editing or stop and retry."), 13)
    click_button(e, "Stop measuring")
    wait_for(lambda: shows(e, "text:Measurement stopped. Measure again to retry."))
    assert not meter()
    os.rename(e.dir + "/tone.wav", e.dir + "/away.wav")
    click_button(e, "Measure loudness")
    wait_for(lambda: shows(e, "text:MEASUREMENT FAILED"))
    assert shows(e, "text:There's no file tone.wav.")
    os.rename(e.dir + "/away.wav", e.dir + "/tone.wav")
    click_button(e, "Measure loudness")
    measured = e.do("levels")
    wait_for(lambda: shows(e, "text:" + measured), 10)
    assert "LUFS" in measured and not shows(e, "text:MEASUREMENT FAILED")


def test_measure_silent_video(e):
    """A video-only file is silence, while unreadable audio must not masquerade as silence."""
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=64x64:d=1", e.dir + "/quiet.mp4"], check=True)
    e.do("add", "quiet.mp4", "--at", 0)
    assert "Whole video: silent" in e.do("levels")
    e.sound("tone.wav", 1)
    e.do("add", "tone.wav", "--at", 0)
    e.write("tone.wav", "unreadable")
    assert "tone.wav has no sound" in e.refuse("task-levels")


def test_levels(e):
    """Ducking works wherever the voice is, a limiter keeps the time, and the numbers say how loud it is."""
    def level(who): return float(next(l for l in e.do("levels").split("\n") if l.startswith(who + ":")).split("loudest moment ")[1].split(" dB")[0])
    e.sound("media/music.wav", 4, 440, 0.5); e.sound("media/voice.wav", 4, 900, 0.5); e.do("remove", "title")
    e.do("add", "media/music.wav", "--id", "music", "--at", 0); e.do("add", "media/voice.wav", "--id", "voice", "--at", 0)
    music, voice = e.clip("music")["track"], e.clip("voice")["track"]; quiet = 20 * math.log10(0.5); is_near("the music", level(music), quiet, 0.3)
    def later():
        """How loud the music is once the voice has been there for a while."""
        e.do("trim", "music", "--start", 1); x = level(music); e.do("undo"); return x
    for who in ("music", music):
        for place in (1, 2):
            e.do("track", "move", voice, place); e.do("fx", who, "add", "duck", "down=20"); e.do("set", "voice", "fade_in=0")
            assert later() < quiet - 10, f"{who} doesn't go quiet, voice in place {place}: {later()}"; e.do("fx", who, "remove", "duck")
    is_near("the voice", level(voice), quiet, 0.3); assert "crackles" not in e.do("levels"); e.do("set", music, "volume=6"); assert "limiter" in e.do("levels")

    def click():
        e.do("export", "out.mp4"); raw = subprocess.run(["ffmpeg", "-v", "error", "-i", e.dir + "/out.mp4", "-ac", "1", "-ar", "48000", "-f", "s16le", "-"], capture_output=True).stdout
        v = struct.unpack(f"<{len(raw) // 2}h", raw); top = max(map(abs, v)); return next(i for i, x in enumerate(v) if abs(x) > top * 0.6)
    e.do("remove", "voice"); e.do("set", music, "volume=0"); e.do("move", "music", "--at", 1); plain = click()
    for who in ("music", music, "video"): e.do("fx", who, "add", "limiter")
    assert abs(click() - plain) < 60, f"limiters make it late: {click()}, not {plain}"


# ── Project library and background tasks ───────────────────────────────────────────────────────

def wait_for(predicate, seconds=8):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        if predicate(): return
        time.sleep(0.08)
    raise AssertionError("the editor didn't get there in time")


def click_button(e, name):
    x, y, w, h = e.where(name)
    e.poke("down", x + w / 2, y + h / 2)
    e.poke("up", x + w / 2, y + h / 2)


def test_terminal_library(e):
    """Import in the shell, place from the library, then undo in the same shell."""
    e.sound("sounds/bell.wav", 1)
    e.do("seek", 2)
    e.poke("key", "l", "cmd")
    e.poke("key", "j", "cmd")
    e.poke("text", "bloodline library import sounds/bell.wav")
    e.poke("key", "enter")
    wait_for(lambda: e.ask("where", "Add at playhead")[0] == 0)
    _, y, _, h = e.where("Add at playhead")
    assert y + h <= e.where("Terminal input")[1]
    click_button(e, "Add at playhead")
    placed = e.state()["project"]["clips"][-1]
    assert placed["src"] == "library/bell.wav" and placed["start"] == 2, placed
    click_button(e, "Terminal input")
    e.poke("text", "bloodline undo")
    e.poke("key", "enter")
    wait_for(lambda: not e.clip(placed["id"]))
    assert "library/bell.wav" in e.do("library")


def make_folder(e, name):
    click_button(e, "New folder")
    wait_for(lambda: shows(e, "Folder name"))
    click_button(e, "Folder name")
    e.poke("text", name)
    click_button(e, "Create")
    wait_for(lambda: shows(e, "▸  " + name))


def test_library_folders(e):
    """Move an already placed asset into nested folders, reopen, place again and move back."""
    e.sound("sounds/bell.wav", 1)
    e.do("library", "import", "sounds/bell.wav")
    click_button(e, "Project library")
    wait_for(lambda: shows(e, "Add at playhead"))
    click_button(e, "Add at playhead")
    before = e.state()["project"]
    make_folder(e, "Audio")
    for invalid in ["audio", "../escape"]:
        click_button(e, "New folder")
        click_button(e, "Folder name")
        e.poke("text", invalid)
        click_button(e, "Create")
        assert shows(e, "Folder name")
        click_button(e, "Cancel")
    click_button(e, "Move")
    click_button(e, "▸  Audio")
    make_folder(e, "Bells")
    click_button(e, "▸  Bells")
    click_button(e, "Move here")
    wait_for(lambda: shows(e, "Add at playhead"))
    assert e.state()["project"] == before
    click_button(e, "Up")
    assert not shows(e, "Move")
    e.do("close")
    e.window.wait(10)
    e.window.stdout.close()
    e.open()
    click_button(e, "Project library")
    wait_for(lambda: shows(e, "▸  Audio"))
    assert not shows(e, "Add at playhead")
    click_button(e, "▸  Audio")
    click_button(e, "▸  Bells")
    click_button(e, "Add at playhead")
    assert e.state()["project"]["clips"][-1]["src"] == "library/bell.wav"
    e.do("undo")
    click_button(e, "Move")
    click_button(e, "Library / Audio/Bells")
    click_button(e, "Move here")
    wait_for(lambda: shows(e, "Move"))
    click_button(e, "▸  Audio")
    click_button(e, "▸  Bells")
    click_button(e, "Remove empty folder")
    wait_for(lambda: not shows(e, "▸  Bells"))
    assert e.state()["project"] == before


def test_folder_versions(e):
    """New assets inherit the folder. Moving one version carries the whole task."""
    click_button(e, "Project library")
    click_button(e, "New folder")
    wait_for(lambda: shows(e, "Folder name"))
    e.poke("text", "Cards")
    e.poke("key", "enter")
    wait_for(lambda: shows(e, "▸  Cards"))
    click_button(e, "▸  Cards")
    ask_for(e, "Red card", "Script")
    click_button(e, "Create asset")
    wait_for(lambda: tasks(e) and tasks(e)[0]["versions"][0]["status"] == "running")
    task = tasks(e)[0]
    v = task["versions"][0]
    wait_for(lambda: shows(e, "Add at playhead"))
    click_button(e, "Add at playhead")
    e.write(f'library/{task["id"]}/.v1/{task["name"]}', SCRIPT)
    e.write(v["runId"], "completed")
    wait_for(lambda: not e.state()["loading"])
    e.task("iterate", task["id"], "Make it blue")
    def rows(): return json.loads(e.do("library", "--json"))
    assert [a["folder"] for a in rows()] == ["Cards", "Cards"]
    wait_for(lambda: shows(e, "Replace"))
    click_button(e, "Move")
    click_button(e, "Up")
    click_button(e, "Move here")
    wait_for(lambda: shows(e, "Replace"))
    assert [a.get("folder", "") for a in rows()] == ["", ""]
    assert e.state()["project"]["clips"][-1]["src"] == v["src"]
    click_button(e, "Replace")
    assert e.state()["project"]["clips"][-1]["src"] == rows()[0]["src"]
    e.do("undo")
    assert e.state()["project"]["clips"][-1]["src"] == v["src"]


def test_library(e):
    """Loose files, collision-free imports, explicit placement and isolation across projects."""
    e.sound("one/same.wav", 1)
    e.sound("two/same.wav", 1, hz=220)
    other = Editor("other", opened=False)
    try:
        for n, folder in enumerate(["one", "two"]):
            src = json.loads(e.do("library", "import", folder + "/same.wav", "--json"))["src"]
            assert src == ("library/same-2.wav" if n else "library/same.wav")
            assert open(e.dir + "/" + src, "rb").read() == open(e.dir + "/" + folder + "/same.wav", "rb").read()
        e.write("library/notes.md", "notes")
        assert len(json.loads(e.do("library", "--json"))) == 3
        assert json.loads(other.do("library", "--json")) == []
        assert len(e.state()["project"]["clips"]) == 1
        e.do("seek", 2)
        e.poke("key", "l", "cmd")
        wait_for(lambda: e.ask("where", "Add at playhead")[0] == 0)
        click_button(e, "Add at playhead")
        placed = e.state()["project"]["clips"][-1]
        assert placed["start"] == 2 and placed["src"] in ("library/same.wav", "library/same-2.wav"), placed
        e.do("undo")
        assert not e.clip(placed["id"]) and "same.wav" in e.do("library")
        other.refuse("add", "library/same.wav")
        e.refuse("add", "library/same.wav", "--project", other.dir)
        assert not os.path.exists(other.dir + "/media/same.wav")
        e.refuse("task", "start", "test", "--output", "../out.png")
        e.refuse("task", "start", "test", "--provider", "foo")
        e.refuse("task", "show", "../other")
    finally: other.close()


def test_blood_asset(e):
    """Loose asset edits fan out only to explicit live placements. Block edits are private."""
    e.write("card.blood", SCRIPT)
    row = json.loads(e.do("library", "import", "card.blood", "--json"))
    src = row["src"]
    assert row["source"] == src == e.do("library", "source", src)
    e.do("library", "check", src)
    assert len(e.state()["project"]["clips"]) == 1
    e.refuse("add", "clips/title.blood", "--live")
    e.refuse("override", "title")
    e.refuse("library", "source", "library/../clips/title.blood")
    for name, start in [("still", 4), ("first", 6), ("second", 8)]:
        e.do("add", src, "--id", name, "--at", start, "--length", 2, *([] if name == "still" else ["--live"]))
    e.do("check")
    pin = e.clip("still")["src"]
    assert pin != src and e.read(pin) == SCRIPT
    assert e.clip("first")["src"] == e.clip("second")["src"] == src
    def colors(first, second):
        for t, rgb in [(5, (255, 0, 0)), (7, first), (9, second)]:
            got = pixel(e.still(t), 300, 200)
            assert alike(got, rgb), (t, got, rgb)
    blue, green = (0, 0, 255), (0, 255, 0)
    e.write(src, SCRIPT.replace("0xff0000", "0x0000ff"))
    e.do("check")
    colors(blue, blue)
    e.do("set", "first", "Wide=0.8")
    local = e.do("override", "first")
    assert local.startswith("clips/overrides/") and e.clip("first")["asset"] == src
    e.write(local, "namespace broken\npub fn")
    assert local in e.refuse("check")
    colors(blue, blue)
    e.write(local, SCRIPT.replace("0xff0000", "0x00ff00"))
    e.do("check")
    assert e.do("override", "first") == local
    colors(green, blue)
    e.write(src, SCRIPT.replace("p.h,", "p.hh,"))
    assert src in e.refuse("check") and "MISTAKE" in e.do("state")
    assert src in e.refuse("library", "check", src)
    colors(green, blue)
    e.write(src, SCRIPT.replace("let color", "let bad: Vec<f32> = []; let fail_here = bad[3]\n    let color"))
    assert src in e.refuse("check")
    colors(green, blue)
    e.write(src, SCRIPT)
    e.do("check")
    colors(green, (255, 0, 0))
    assert e.do("link", "first") == src
    e.do("undo")
    assert e.clip("first")["src"] == local
    e.do("close")
    e.window.wait(10)
    e.window.stdout.close()
    e.open()
    colors(green, (255, 0, 0))
    assert e.clip("first")["controls"]["Wide"] == "0.8"
    e.do("link", "first")
    frozen = e.do("pin", "second")
    e.write(src, SCRIPT.replace("0xff0000", "0x0000ff"))
    e.do("check")
    colors(blue, (255, 0, 0))
    assert e.read(frozen) == SCRIPT and e.read(pin) == SCRIPT


def test_blood_task(e):
    """A pending task can feed a live and a fixed block. New runs respect hand edits."""
    task = e.task("start", "Draw a card", "--output", "card.blood")
    v1 = task["versions"][0]["src"]
    shared = task["source"]
    assert shared == json.loads(e.do("library", "--json"))[0]["source"]
    e.do("add", v1, "--at", 4, "--id", "frozen")
    e.do("add", v1, "--at", 8, "--id", "follow", "--live")
    assert set(e.state()["loading"]) == {v1, shared}
    e.refuse("override", "follow")
    def finish(t, code):
        assert t["threadId"] == task["threadId"]
        with open(e.sent(t["threadId"], "path"), "w") as f: f.write(code)
        e.write(t["versions"][-1]["runId"], "completed")
        assert "completed" in e.do("task", "show", t["id"])
        wait_for(lambda: not e.state()["loading"])
        e.do("check")
    finish(task, SCRIPT)
    assert e.do("library", "source", v1) == shared
    assert e.clip("follow")["src"] == shared and e.clip("frozen")["src"] == v1
    v2 = e.task("iterate", task["id"], "Turn it blue")
    finish(v2, SCRIPT.replace("0xff0000", "0x0000ff"))
    assert alike(pixel(e.still(9), 300, 200), (0, 0, 255))
    assert alike(pixel(e.still(5), 300, 200), (255, 0, 0))
    e.write(shared, SCRIPT.replace("0xff0000", "0x00ff00"))
    e.do("check")
    v3 = e.task("iterate", task["id"], "Try white")
    finish(v3, SCRIPT.replace("0xff0000", "0xffffff"))
    assert "notice" in json.loads(e.do("task", "show", task["id"], "--json"))["versions"][-1]
    assert alike(pixel(e.still(9), 300, 200), (0, 255, 0))
    assert e.read(v1) == SCRIPT and e.read(v2["versions"][-1]["src"]) != e.read(shared)
    e.do("set", "frozen", "src=" + v3["versions"][-1]["src"])
    e.do("check")
    assert alike(pixel(e.still(5), 300, 200), (255, 255, 255))
    e.do("undo")
    assert e.clip("frozen")["src"] == v1


def test_blood_buttons(e):
    """The Library distinguishes shared source, live placements and local edits."""
    src = json.loads(e.do("library", "import", "clips/title.blood", "--json"))["src"]
    click_button(e, "Project library")
    wait_for(lambda: e.ask("where", "Edit asset")[0] == 0)
    click_button(e, "Edit asset")
    click_button(e, "Add live")
    wait_for(lambda: e.clip("title-2") is not None)
    assert e.clip("title-2")["src"] == src
    click_button(e, "Pin")
    assert e.clip("title-2")["src"].startswith("library/.pins/")
    click_button(e, "Link live")
    assert e.clip("title-2")["src"] == src
    click_button(e, "Edit block")
    local = e.clip("title-2")["src"]
    assert local.startswith("clips/overrides/") and e.read(local) == e.read(src)
    e.do("copy", "title-2")
    other = e.clip("title-2-2")["src"]
    assert other != local and e.read(local) == e.read(other)
    e.do("split", "title-2", "--at", 2)
    fork = e.clip("title-2-3")["src"]
    assert fork != local and fork != other
    e.write(local, SCRIPT.replace("0xff0000", "0x0000ff"))
    assert e.read(fork) == e.read(other) == e.read(src)
    e.do("undo")
    assert not e.clip("title-2-3")


def test_asset_instructions(e):
    os.makedirs(e.dir + "/library", exist_ok=True)
    e.write("library/AGENTS.md", "Local test preference")
    assert json.loads(e.do("library", "--json")) == []
    e.refuse("library", "import", "library/AGENTS.md")
    task = e.task("start", "One request")
    thread = task["threadId"]
    message = e.sent(thread, "message")
    assert message.index("Global test preference") < message.index("Local test preference") < message.index("One request")
    assert os.path.join(ROOT, "skills/bloodline/asset.py") in message
    def sounds(message):
        """Sound effects come from Codex, whoever does the task, and narration doesn't."""
        line = next(l for l in message.splitlines() if "sound effect" in l)
        assert "Generate every sound effect with Codex's own sound generation" in line
        assert "generate-audio" in line and "generate_audio" in line and "codex exec" in line
        assert "narration, which stays with narrate" in line
        assert "narrate for ElevenLabs Turbo v2.5" in message
        assert message.index(line) < message.index("Global test preference")
    sounds(message)
    e.write(task["versions"][0]["runId"], "completed")
    e.do("task", "show", task["id"])
    e.write("library/AGENTS.md", "New preference")
    e.task("iterate", task["id"], "Another request")
    message = e.sent(thread, "message")
    assert "New preference" in message and "Local test preference" not in message and message.endswith("Another request")
    sounds(message)
    e.write(json.loads(e.do("task", "show", task["id"], "--json"))["versions"][-1]["runId"], "failed")
    e.do("task", "show", task["id"])
    e.task("retry", task["id"])
    sounds(e.sent(thread, "message"))
    os.unlink(e.dir + "/library/AGENTS.md")
    os.symlink(e.dir + "/clips/title.blood", e.dir + "/library/AGENTS.md")
    assert "regular UTF-8" in e.refuse("task", "start", "Do not send")


def test_task_versions(e):
    """A pending version can be placed, finishes after reopen, and stays pinned across iteration."""
    prompt = 'Make a color card.\nKeep "$HOME" literal.'
    task = e.task("start", prompt, "--output", "card.png")
    thread, key = task["threadId"], task["id"]
    v1 = task["versions"][0]
    assert task["controller"] == "t3" and v1["src"] == f"library/{key}/v1/card.png"
    assert e.sent(thread, "message").endswith(prompt)
    assert json.loads(e.do("library", "--json"))[0]["status"] == "loading"
    assert len(e.state()["project"]["clips"]) == 1
    e.refuse("add", v1["src"].replace("card.png", "other.png"))
    e.do("add", v1["src"], "--at", 1, "--length", 2, "--track", "front")
    assert e.state()["loading"] == [v1["src"]]
    assert "Loading" in e.refuse("check") and "Loading" in e.refuse("export", "early.mp4")
    e.do("undo")
    e.do("check")
    e.do("redo")
    e.do("close")
    e.window.wait(10)
    e.window.stdout.close()
    assert e.state()["loading"] == [v1["src"]]
    e.refuse("task", "iterate", key, "not yet")
    def finish(v, color):
        dest = e.sent(thread, "path")
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color={color}:size=64x36", "-frames:v", "1", dest], check=True)
        assert not os.path.exists(e.dir + "/" + v["src"])
        e.write(v["runId"], "completed")
    finish(v1, "cyan")
    e.do("check")
    assert "ready" in e.do("library")
    e.open()
    assert not e.state()["loading"] and alike(pixel(e.still(1.5), 300, 200), (0, 255, 255))
    task = e.task("iterate", key, "now magenta")
    assert task["threadId"] == thread and len(task["versions"]) == 2
    v2 = task["versions"][-1]
    assert v2["src"] == f"library/{key}/v2/card.png" and v2["runId"] != v1["runId"]
    e.write(v2["runId"], "stale")
    assert "loading" in e.do("library")
    finish(v2, "magenta")
    wait_for(lambda: os.path.exists(e.dir + "/" + v2["src"]))
    assets = json.loads(e.do("library", "--json"))
    assert [a["version"] for a in assets] == [2, 1]
    assert all(a["threadId"] == thread and a["controller"] == "t3" and a["status"] == "ready" for a in assets)
    assert e.clip("card")["src"] == v1["src"] and alike(pixel(e.still(1.5), 300, 200), (0, 255, 255))
    e.do("select", "card")
    click_button(e, "Project library")
    wait_for(lambda: e.ask("where", "Replace")[0] == 0)
    click_button(e, "Replace")
    assert e.clip("card")["src"] == v2["src"] and alike(pixel(e.still(1.5), 300, 200), (255, 0, 255))
    e.do("undo")
    assert e.clip("card")["src"] == v1["src"]
    e.do("set", "card", "src=" + v2["src"])
    e.do("set", "card", "src=" + v1["src"])
    assert e.clip("card")["start"] == 1 and e.clip("card")["length"] == 2


def test_task_pending(e):
    """The library button can place an unfinished script. It reloads without an edit."""
    task = e.task("start", "Make the background blue", "--output", "blue.blood")
    v = task["versions"][0]
    e.do("seek", 1)
    e.poke("key", "l", "cmd")
    wait_for(lambda: e.ask("where", "Add at playhead")[0] == 0)
    click_button(e, "Add at playhead")
    wait_for(lambda: e.state()["loading"] == [v["src"]])
    assert "Loading" in e.refuse("check")
    assert "loading" in e.do("state") and "MISTAKE" not in e.do("state")
    assert any(s["note"] == "loading" and not s["said"] for s in e.state()["scripts"])
    block = e.clip("blue")
    e.where(f'blue, script on {block["track"]}, from 1 to 5 seconds, loading')
    with open(e.sent(task["threadId"], "path"), "w") as f:
        f.write(SCRIPT.replace("0xff0000", "0x0000ff"))
    e.write(v["runId"], "completed")
    wait_for(lambda: not e.state()["loading"])
    e.do("check")
    assert e.clip("blue") == block
    assert alike(pixel(e.still(2), 300, 200), (0, 0, 255))


def test_task_movie(e):
    """An unfinished movie holds its place and publishes with its accompanying files."""
    task = e.task("start", "Make a two second shot", "--output", "shot.mp4")
    v = task["versions"][0]
    e.do("add", v["src"], "--track", "front", "--at", 1, "--from", 0.5, "--length", 1)
    before = e.clip("shot")
    assert before["start"] == 1 and before["from"] == 0.5 and before["length"] == 1
    assert e.state()["loading"] == [v["src"]]
    dest = e.sent(task["threadId"], "path")
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=yellow:size=320x180:duration=2",
                    "-pix_fmt", "yuv420p", dest], check=True)
    with open(os.path.join(os.path.dirname(dest), "notes.txt"), "w") as f: f.write("Notes")
    assert len(json.loads(e.do("library", "--json"))) == 1
    e.write(v["runId"], "completed")
    wait_for(lambda: not e.state()["loading"])
    e.do("check")
    assets = json.loads(e.do("library", "--json"))
    assert len(assets) == 2 and all(a["status"] == "ready" and a["id"] == task["id"] for a in assets)
    assert e.clip("shot") == before and alike(pixel(e.still(1.5), 300, 200), (255, 255, 0))


def paint(e, task, color="cyan", size="64x36", seconds=None):
    """What the agent of a task does: writes the file and says that it's done."""
    dest = e.sent(task["threadId"], "path")
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color={color}:size={size}" + (f":duration={seconds}" if seconds else ""),
                    *(["-pix_fmt", "yuv420p"] if seconds else ["-frames:v", "1"]), dest], check=True)
    e.write(task["versions"][-1]["runId"], "completed")


def test_placeholder(e):
    """Starting an asset puts it on the timeline and into the picture at once, however long T3 takes."""
    e.write("t3-slow", "")
    began = time.monotonic()
    said = json.loads(e.do("task", "start", "A streamer gasps", "--output", "gasp.mp4", "--label", "Reaction", "--at", 1, "--length", 2,
                           "--track", "front", "--id", "reaction", "--size", "360x360", "--json"))
    took = time.monotonic() - began
    assert took < 1.5, f"it took {took:.2f} s"
    assert said["clip"] == "reaction" and said["versions"][0]["status"] == "starting" and "threadId" not in said
    clip, src = e.clip("reaction"), said["versions"][0]["src"]
    assert clip["src"] == src and clip["start"] == 1 and clip["length"] == 2
    ghost = e.state()["placeholders"][0]
    assert ghost["label"] == "Reaction" and ghost["status"] == "starting", ghost
    # A square in the middle, and what lies behind it shows beside it.
    look = e.do("still", e.dir + "/still.png", "--at", 2)
    assert "Placeholder: Reaction" in look
    assert alike(pixel(e.dir + "/still.png", 160, 40), (0x1b, 0x20, 0x27)) and alike(pixel(e.dir + "/still.png", 60, 180), (255, 0, 0))
    e.do("set", "reaction", "scale=0.5", "x=100"); e.do("move", "reaction", "--at", 1.5); e.do("split", "reaction", "--at", 2.5)
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "running")
    os.unlink(e.dir + "/t3-slow")
    paint(e, json.loads(e.do("task", "show", said["id"], "--json")), "yellow", "360x360", 3)
    wait_for(lambda: not e.state()["placeholders"])
    e.do("check")
    after = e.clip("reaction")
    assert after["scale"] == 0.5 and after["start"] == 1.5 and after["length"] == 1 and e.clip("reaction-2")["src"] == src
    for t in (2, 3): assert alike(pixel(e.still(t), 420, 180), (255, 255, 0))
    done = json.loads(e.do("task", "wait", said["id"], "--json"))
    assert done["tasks"][0]["versions"][0]["status"] == "completed" and len(done["blocks"]) == 2
    is_near("the file", done["blocks"][0]["file"], 3, 0.1)


def test_placeholder_refused(e):
    """Without room nothing is started and nothing is left behind."""
    assert "no room" in e.refuse("task", "start", "Draw", "--output", "a.png", "--at", 1, "--track", "T1")
    e.refuse("task", "start", "Draw", "--output", "a.md", "--at", 1)
    e.refuse("task", "start", "Draw", "--output", "a.png", "--at", 1, "--size", "big")
    e.refuse("task", "start", "Draw", "--output", "a.png", "--length", 1)
    e.refuse("task", "start", "Draw", "--at", 1)
    assert json.loads(e.do("task", "list", "--json")) == [] and len(e.state()["project"]["clips"]) == 1
    assert [n for n in os.listdir(e.dir + "/library") if n != "AGENTS.md"] == []
    task = e.task("start", "Draw", "--output", "a.png")
    paint(e, task)
    wait_for(lambda: "ready" in e.do("library"))
    assert "No block" in e.refuse("task", "iterate", task["id"], "again", "--swap")
    assert len(json.loads(e.do("task", "show", task["id"], "--json"))["versions"]) == 1


def test_placeholder_failed(e):
    """A task that fails says why in its block. Retry fills the same place."""
    e.write("t3-down", "")
    e.do("seek", 2)
    task = e.task("start", "Draw", "--output", "card.png", "--at", 1, "--length", 3, "--track", "front")
    v = task["versions"][0]
    assert v["status"] == "failed" and "isn't running" in v["error"]
    wait_for(lambda: e.state()["placeholders"] and e.state()["placeholders"][0]["status"] == "failed")
    said = e.refuse("check")
    assert "isn't running" in said and "task retry" in said and "no file" not in said, said
    assert "FAILED" in e.do("state") and "failed" in e.do("task", "wait", task["id"])
    os.unlink(e.dir + "/t3-down")
    click_button(e, "Retry")
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "running")
    task = json.loads(e.do("task", "show", task["id"], "--json"))
    assert len(task["versions"]) == 1 and task["versions"][0]["src"] == v["src"]
    # The agent finishes without its file. A second try goes to the same thread and still fits the block.
    e.write(task["versions"][0]["runId"], "completed")
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "failed")
    e.do("task", "retry", task["id"])
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "running")
    again = json.loads(e.do("task", "show", task["id"], "--json"))
    assert again["threadId"] == task["threadId"] and again["versions"][0]["runId"] != task["versions"][0]["runId"]
    paint(e, again)
    wait_for(lambda: not e.state()["placeholders"])
    e.do("check")
    assert alike(pixel(e.still(2), 300, 200), (0, 255, 255))
    e.refuse("task", "retry", task["id"])


def test_task_swap(e):
    """A revision leaves the old picture until the new one is there. Undo brings the old one back for good."""
    task = e.task("start", "Draw", "--output", "card.png", "--at", 0, "--length", 3, "--track", "front")
    v1 = task["versions"][0]["src"]
    paint(e, task)
    wait_for(lambda: not e.state()["placeholders"])
    task = e.task("iterate", task["id"], "Make it yellow", "--swap")
    v2 = task["versions"][1]["src"]
    c = e.clip("card")
    assert c["src"] == v1 and c["next"] == v2
    assert "still shows" in e.do("check") and alike(pixel(e.still(1), 300, 200), (0, 255, 255))
    e.do("trim", "card", "--length", 2)
    paint(e, task, "yellow")
    wait_for(lambda: e.clip("card")["src"] == v2)
    assert "next" not in e.clip("card") and e.clip("card")["length"] == 2
    assert alike(pixel(e.still(1), 300, 200), (255, 255, 0))
    e.do("undo")
    time.sleep(1.2)
    assert e.clip("card")["src"] == v1 and e.clip("card")["length"] == 2
    e.do("undo")
    time.sleep(1.2)
    assert e.clip("card")["src"] == v1 and e.clip("card")["length"] == 3 and "next" not in e.clip("card")
    # The same with the editor closed.
    task = e.task("iterate", task["id"], "Make it blue", "--swap")
    e.do("close"); e.window.wait(10); e.window.stdout.close()
    paint(e, task, "blue")
    e.do("state")
    assert e.clip("card")["src"] == task["versions"][2]["src"]
    e.open()


def shade(i): return (i % 4 * 80, i // 4 % 4 * 80, i // 16 % 4 * 80)


def footage(e, n, each=0.5, stacked=False):
    """Puts `n` different videos on the timeline, one after the other, or all at once in a grid."""
    os.makedirs(e.dir + "/media", exist_ok=True)
    for i in range(n):
        r, g, b = shade(i)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"color=0x{r:02x}{g:02x}{b:02x}:s=128x72:r=30:d={each}", "-pix_fmt", "yuv420p", f"{e.dir}/media/c{i}.mp4"], check=True)
    e.do("remove", "title")
    for i in range(n):
        if not stacked: e.do("add", f"media/c{i}.mp4", "--at", i * each, "--id", f"c{i}", *(["--track", "T1"] if i else [])); continue
        e.do("add", f"media/c{i}.mp4", "--at", 0, "--track", "front", "--id", f"c{i}")
        e.do("set", f"c{i}", "scale=0.1", f"x={(i % 8 - 3.5) * 70}", f"y={(i // 8 - 2) * 45}")


def test_many_videos(e):
    """Any number of videos fits on a timeline. Only what's in the picture has to be open."""
    n = 40; footage(e, n)
    assert "All is well" in e.do("check")
    for i in (0, n - 1, 20, 1, 33, 0): assert alike(pixel(e.still(i * 0.5 + 0.2), 300, 180), shade(i)), i
    # Many moments in one picture, and an asset in place of the video.
    e.do("still", e.dir + "/sheet.png", "--at", ",".join(str(i * 0.5 + 0.2) for i in range(n)))
    os.makedirs(e.dir + "/library", exist_ok=True); shutil.copy(e.dir + "/media/c5.mp4", e.dir + "/library/other.mp4")
    e.poke("key", "l", "cmd"); wait_for(lambda: shows(e, "Play library/other.mp4")); click_button(e, "Play library/other.mp4")
    wait_for(lambda: (e.state()["preview"] or {}).get("ready")); assert not e.state()["preview"]["error"]; e.poke("key", "escape")
    # It plays through all of them.
    e.do("seek", 0); e.do("play"); wait_for(lambda: e.state()["playhead"] > 8, 20); e.do("pause")
    assert e.state()["frames"]["shown"] > 60, e.state()["frames"]
    # A video that changes while it's closed shows its new picture.
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=white:s=128x72:r=30:d=0.5", "-pix_fmt", "yuv420p", e.dir + "/media/c2.mp4"], check=True)
    wait_for(lambda: alike(pixel(e.still(1.2), 300, 180), (255, 255, 255)))
    e.do("undo"); e.do("redo"); assert "All is well" in e.do("check")
    e.do("export", "all.mp4")
    is_near("the movie", float(probe(e.dir + "/all.mp4")["format"]["duration"]), n * 0.5, 0.1)
    for i in (0, 7, 31, 32, 33, n - 1):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", str(i * 0.5 + 0.2), "-i", e.dir + "/all.mp4", "-frames:v", "1", e.dir + "/f.png"], check=True)
        assert alike(pixel(e.dir + "/f.png", 300, 180), shade(i)), i
    # The same with the editor closed.
    e.do("close"); e.window.wait(10); e.window.stdout.close()
    assert "All is well" in e.do("check") and alike(pixel(e.still(16.7), 300, 180), shade(33)); e.open()


def test_videos_at_once(e):
    """32 different videos can be in one picture. With one more, check says when that is, and an export doesn't begin."""
    footage(e, 32, stacked=True); assert "All is well" in e.do("check")
    path = e.still(0.2)
    for i in (1, 17, 31): assert alike(pixel(path, int(320 + (i % 8 - 3.5) * 70), int(180 + (i // 8 - 2) * 45)), shade(i)), i
    shutil.copy(e.dir + "/media/c1.mp4", e.dir + "/media/more.mp4"); e.do("add", "media/more.mp4", "--at", 0.1, "--track", "front", "--id", "more", "--length", 0.2)
    assert "At 0.1 there are 33 videos" in e.refuse("check") and "33 videos" in e.refuse("export", "no.mp4")
    e.refuse("still", "--at", 0.2)
    # The rest of the video still works, and so does everything after that's mended.
    e.do("still", e.dir + "/still.png", "--at", 0.4); e.do("set", e.clip("more")["track"], "hidden=true"); assert "All is well" in e.do("check"); e.do("still", "--at", 0.2)


def tasks(e): return json.loads(e.do("task", "list", "--json"))
def shows(e, label): return e.ask("where", label)[0] == 0


def ask_for(e, words, kind=None):
    """Fills in the form under New asset, as a person does."""
    if not shows(e, "New asset"): e.poke("key", "l", "cmd")
    if not shows(e, "What should it be?"): click_button(e, "New asset")
    wait_for(lambda: shows(e, "What should it be?"))
    if kind: click_button(e, kind)
    click_button(e, "What should it be?")
    e.poke("text", words)


def test_new_asset(e):
    """The library's button asks what to make, starts an agent, and shows how it goes until the file can be placed."""
    e.do("seek", 1)
    e.poke("key", "l", "cmd")
    click_button(e, "New asset")
    # The field has the keyboard at once, and its keys aren't the editor's: S would split, and Backspace would delete.
    time.sleep(0.3)
    e.do("select", "title")
    e.poke("text", "Make a red logo, 100% on white")
    for key in ("s", "back", "space"): e.poke("key", key)
    assert not e.state()["playing"] and len(e.state()["project"]["clips"]) == 1
    e.poke("key", "enter")
    wait_for(lambda: len(tasks(e)) == 1)
    e.poke("key", "enter")
    assert not shows(e, "What should it be?")
    wait_for(lambda: tasks(e)[0]["versions"][0]["status"] == "running")
    t = tasks(e)[0]; v = t["versions"][0]
    assert len(tasks(e)) == 1 and t["name"] == "red-logo-100-white.png" and t["title"], t
    assert v["prompt"].startswith("Make a red logo, 100% on white") and "640x360 at 30 fps" in v["prompt"], v
    row = json.loads(e.do("library", "--json"))[0]
    assert row["status"] == "loading" and row["state"] == "running" and row["age"] < 20 and row["request"].startswith("Make a red logo"), row
    # Nothing goes on the timeline by itself.
    assert len(e.state()["project"]["clips"]) == 1
    wait_for(lambda: shows(e, "Add at playhead"))
    label = f"Show {v['src']} in Finder"
    assert not shows(e, label)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=cyan:size=64x36", "-frames:v", "1", f"{e.dir}/library/{t['id']}/.v1/{t['name']}"], check=True)
    e.write(v["runId"], "completed")
    wait_for(lambda: shows(e, label))
    row = json.loads(e.do("library", "--json"))[0]
    assert row["status"] == "ready" and "state" not in row and "age" not in row, row
    click_button(e, "Add at playhead")
    wait_for(lambda: len(e.state()["project"]["clips"]) == 2)
    placed = e.state()["project"]["clips"][-1]
    assert placed["src"] == v["src"] and placed["start"] == 1, placed


def movie(e, path, color="blue", seconds=3):
    """A video with a tone in it."""
    os.makedirs(os.path.dirname(f"{e.dir}/{path}"), exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"color={color}:size=640x360:rate=30:duration={seconds}", "-f", "lavfi", "-i", f"sine=440:duration={seconds}", "-pix_fmt", "yuv420p", f"{e.dir}/{path}"], check=True)


def preview(e): return e.state()["preview"]
def middle(e): return pixel(e.shot(), 1740, 500)
def open_library(e, label):
    if not shows(e, "New asset"): e.poke("key", "l", "cmd")
    wait_for(lambda: shows(e, label))


def test_replace_pending(e):
    """Library reserves the existing block. Cancellation and undo detach it from late delivery."""
    movie(e, "media/old.mp4")
    e.do("add", "media/old.mp4", "--at", 0, "--length", 2, "--track", "front")
    e.do("select", "old")
    task = e.task("start", "Still", "--output", "new.png")
    src = task["versions"][0]["src"]
    before = e.state()["project"]
    open_library(e, "Replace")
    click_button(e, "Replace")
    assert e.clip("old")["next"] == src and "still shows" in e.do("check")
    assert alike(pixel(e.still(1), 300, 180), (0, 0, 255))
    e.do("undo")
    assert e.state()["project"] == before
    e.do("redo")
    click_button(e, "Cancel replacement")
    assert e.state()["project"] == before
    paint(e, task)
    wait_for(lambda: json.loads(e.do("library", "--json"))[0]["status"] == "ready")
    time.sleep(0.7)
    assert e.state()["project"] == before


def test_replace_pending_mcp(e):
    """Use the project server. A stale or invalid batch never reserves a block. Delivery respects later edits."""
    movie(e, "media/old.mp4", seconds=6)
    e.do("add", "media/old.mp4", "--at", 1, "--from", 2, "--length", 2, "--track", "front")
    e.do("set", "old", "speed=1.5", "muted=yes", "x=12", "y=-8", "scale=1.2", "turn=4", "volume=-4")
    e.do("fx", "old", "add", "blur", "radius=2")
    task = e.task("start", "New shot", "--output", "new.mp4")
    with subprocess.Popen([sys.executable, ROOT + "/native/quick.py", "serve", e.dir], env=e.env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        def call(name, fail=False, **arguments):
            msg = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(name=name, arguments=arguments))
            print(json.dumps(msg), file=proc.stdin, flush=True)
            result = json.loads(proc.stdout.readline())["result"]
            assert result["isError"] == fail, result
            return result["content"][0]["text"]
        def read(): return json.loads(call("timeline"))
        state = read()
        row, = state["library"]
        assert row["status"] == "loading"
        src = row["src"]
        edit = dict(ids=["old"], field="src", value=src)
        e.do("set", "title", "opacity=0.7")
        before = e.state()["project"]
        assert "changed" in call("apply", True, token=state["token"], edits=[edit])
        token = read()["token"]
        for bad in (dict(edit, value="library/missing.mp4"), dict(edit, ids=["title"]), dict(edit, value="library/.global/x/v1/test.mp4")):
            call("apply", True, token=token, edits=[edit, bad])
        assert e.state()["project"] == before
        call("apply", token=token, edits=[edit])
        assert e.clip("old")["next"] == src
        call("apply", token=read()["token"], edits=[dict(edit, field="cancel_replace", value="yes")])
        assert e.state()["project"] == before
        call("apply", token=read()["token"], edits=[edit])
        e.do("trim", "old", "--length", 1.5)
        e.do("set", "title", "opacity=0.3")
        e.do("set", "old", "y=18")
        pending = read()
        original = pending["project"]
        shot = next(c for c in original["clips"] if c["id"] == "old")
        assert shot.pop("next") == src
        paint(e, task, seconds=3)
        wait_for(lambda: e.clip("old")["src"] == src)
        call("apply", True, token=pending["token"], edits=[edit])
        delivered = e.state()["project"]
        new = next(c for c in delivered["clips"] if c["id"] == "old")
        assert new.get("from", 0) == 0 and "next" not in new
        new.update(src=shot["src"], **{"from": shot["from"]})
        assert delivered == original
        e.do("undo")
        time.sleep(0.8)
        assert e.state()["project"] == original
        e.do("redo")
        assert e.clip("old")["src"] == src


def test_replace_pending_group(e):
    """Delivery of one asset respects later edits to individual cuts and never resurrects a removed block."""
    movie(e, "media/old.mp4", seconds=5)
    movie(e, "media/other.mp4", "yellow")
    for i in range(4):
        e.do("add", "media/old.mp4", "--at", 3 * i, "--length", 1, "--id", f"cut{i}", "--track", "front")
    task = e.task("start", "Shared take", "--output", "take.mp4")
    src = task["versions"][0]["src"]
    edits = [word for i in range(4) for word in (f"cut{i}", "src", src)]
    e.do("task-apply", json.loads(e.do("task-state"))["token"], *edits)
    e.do("trim", "cut1", "--length", 3)
    e.do("remove", "cut2")
    e.do("set", "cut3", "src=media/other.mp4")
    expected = e.state()["project"]
    for c in expected["clips"]: c.pop("next", None)
    paint(e, task, seconds=2)
    wait_for(lambda: e.clip("cut0")["src"] == src)
    delivered = e.state()["project"]
    next(c for c in delivered["clips"] if c["id"] == "cut0")["src"] = "media/old.mp4"
    assert delivered == expected
    e.do("undo")
    assert e.state()["project"] == expected


def test_replace_pending_failure(e):
    """Failure and stop retain the original. A retry can deliver but a short file cannot break the cut."""
    movie(e, "media/old.mp4")
    e.do("add", "media/old.mp4", "--at", 0, "--length", 2, "--track", "front")
    before = e.state()["project"]
    for status in ("failed", "stop", "short"):
        task = e.task("start", "Shot", "--output", status + ".mp4")
        v = task["versions"][0]
        e.do("task-apply", json.loads(e.do("task-state"))["token"], "old", "src", v["src"])
        if status == "short":
            paint(e, task, seconds=1)
            wait_for(lambda: "next" not in e.clip("old"))
        else:
            if status == "stop": e.do("task", "stop", task["id"])
            else: e.write(v["runId"], "failed")
            wait_for(lambda: "UPDATE FAILED" in e.do("state"))
            assert e.clip("old")["src"] == "media/old.mp4"
            if status == "failed":
                e.do("task", "retry", task["id"])
                wait_for(lambda: e.state()["placeholders"][0]["status"] == "running")
                paint(e, json.loads(e.do("task", "show", task["id"], "--json")), seconds=3)
                wait_for(lambda: e.clip("old")["src"] == v["src"])
                e.do("undo")
            else: e.do("set", "old", "next=")
        assert e.state()["project"] == before


def test_replace_media(e):
    """Replace a non-Library shot, preserve the entire cut, then choose an exact source frame."""
    movie(e, "media/stomp.mp4", "green", 7)
    movie(e, "library/lego-wide.mp4")
    e.sound("media/voice.wav", 6)
    e.do("add", "media/voice.wav", "--at", 0)
    e.do("add", "media/stomp.mp4", "--at", 1, "--length", 2, "--from", 4, "--track", "front")
    e.do("set", "stomp", "speed=2", "scale=1.2", "x=20", "volume=-8", "fade_out=0.2")
    e.do("fx", "stomp", "add", "blur", "radius=2")
    x, _, y = e.place("stomp")
    e.poke("down", x + 30, y); e.poke("up", x + 30, y)
    assert e.state()["selected"] == "stomp"
    before = e.state()["project"]
    open_library(e, "Replace")
    click_button(e, "Replace")
    expected = json.loads(json.dumps(before))
    shot = next(c for c in expected["clips"] if c["id"] == "stomp")
    shot["src"] = "library/lego-wide.mp4"; shot.pop("from")
    assert e.state()["project"] == expected, e.clip("stomp")
    wait_for(lambda: alike(middle(e), (0, 0, 255)))
    click_button(e, "+")
    is_near("framing", e.clip("stomp")["scale"], 1.25)
    e.poke("key", "z", "cmd"); e.poke("key", "z", "cmd")
    assert e.state()["project"] == before
    e.do("select", "stomp")
    click_button(e, "Play library/lego-wide.mp4")
    wait_for(lambda: preview(e) and preview(e)["at"] > 0)
    e.poke("key", "space"); e.poke("key", "end")
    click_button(e, "Replace at 3s")
    assert preview(e) and e.state()["project"] == before
    e.poke("key", "home"); e.poke("key", "right", "shift")
    click_button(e, "Replace at 1s")
    shot["from"] = 1
    assert preview(e) is None and e.state()["project"] == expected
    click_button(e, "Play library/lego-wide.mp4")
    wait_for(lambda: preview(e) and preview(e)["at"] > 0)
    e.poke("key", "space"); e.poke("key", "home")
    click_button(e, "Set in at 0s")
    assert preview(e) is None and e.clip("stomp").get("from", 0) == 0
    e.do("undo"); assert e.state()["project"] == expected
    e.do("undo"); assert e.state()["project"] == before
    e.do("set", "stomp", "from=0.5")
    click_button(e, "Replace")
    shot["from"] = 0.5
    assert e.state()["project"] == expected
    e.do("check")


def test_replace_short(e):
    movie(e, "media/stomp.mp4")
    movie(e, "library/short.mp4", seconds=1)
    e.do("add", "media/stomp.mp4", "--at", 1, "--length", 2); e.do("select", "stomp")
    before = e.state()["project"]
    open_library(e, "Replace")
    click_button(e, "Replace")
    assert e.state()["project"] == before
    e.do("undo"); assert e.clip("stomp") is None


def test_preview(e):
    """An asset plays where the video is, with controls of its own. The timeline, its playhead and undo don't notice."""
    movie(e, "library/walk.mp4")
    e.do("seek", 1); e.do("select", "title"); before = e.state()
    open_library(e, "Play library/walk.mp4")
    red = middle(e); assert alike(red, (255, 0, 0)), red
    click_button(e, "Play library/walk.mp4")
    wait_for(lambda: preview(e)["at"] > 0.2)
    q = preview(e); assert q["src"] == "library/walk.mp4" and q["playing"] and q["ready"] and q["error"] == "", q
    is_near("length", q["length"], 3, 0.05); assert alike(middle(e), (0, 0, 255)), "the asset isn't in the picture"
    # The button in its row, the one below the picture and Space are the same.
    for press in (lambda: e.poke("key", "space"), lambda: click_button(e, "Play preview"), lambda: click_button(e, "Pause library/walk.mp4")):
        was = preview(e)["playing"]; press(); wait_for(lambda: preview(e)["playing"] != was)
    at = preview(e)["at"]; time.sleep(0.2); assert preview(e)["at"] == at, "it goes on"
    # To the middle by mouse, on by one frame, and to the end, where Space begins again.
    x, y, _, h = e.where("Play preview"); x += 196 + 280 / 2; e.poke("down", x, y + h / 2); e.poke("up", x, y + h / 2)
    wait_for(lambda: near(preview(e)["at"], 1.5, 0.05)); at = preview(e)["at"]
    e.poke("key", "right"); wait_for(lambda: near(preview(e)["at"], at + 1 / 30, 0.002))
    e.poke("key", "end"); wait_for(lambda: near(preview(e)["at"], 3, 0.05)); assert alike(middle(e), (0, 0, 255)), "the last frame is missing"
    e.poke("key", "space"); wait_for(lambda: 0 < preview(e)["at"] < 1.5)
    # Dragging in its picture would move the chosen block if the video were there.
    e.drag(870, 300, 60, 40)
    now = e.state()
    for key in ("project", "playhead", "playing", "selected"): assert now[key] == before[key], f"{key} changed: {now[key]}"
    click_button(e, "Close preview")
    wait_for(lambda: preview(e) is None); wait_for(lambda: alike(middle(e), red))
    # Escape closes it too, and leaves the choice alone. It also stops by itself.
    click_button(e, "Play library/walk.mp4"); wait_for(lambda: preview(e)["at"] > 0); e.poke("key", "escape")
    wait_for(lambda: preview(e) is None); assert e.state()["selected"] == "title"
    click_button(e, "Play library/walk.mp4"); wait_for(lambda: preview(e)["at"] > 0); e.poke("key", "end"); e.poke("key", "left", "shift"); e.poke("key", "space")
    wait_for(lambda: not preview(e)["playing"] and preview(e)["at"] == preview(e)["length"])
    # Playing the video shows the video, and watching an asset stops that.
    click_button(e, "Play"); wait_for(lambda: e.state()["playing"] and preview(e) is None)
    click_button(e, "Play library/walk.mp4"); wait_for(lambda: preview(e) and preview(e)["at"] > 0); at = e.state()["playhead"]; time.sleep(0.2)
    now = e.state(); assert not now["playing"] and now["playhead"] == at and now["project"] == before["project"], now
    # The playhead is still good for placing it, also while it's shown.
    click_button(e, "Add at playhead"); wait_for(lambda: len(e.state()["project"]["clips"]) == 2)
    assert preview(e) and near(e.state()["project"]["clips"][-1]["start"], at)
    e.poke("key", "escape"); wait_for(lambda: alike(middle(e), (0, 0, 255))); e.do("undo"); wait_for(lambda: alike(middle(e), red)); e.do("check")


def test_preview_kinds(e):
    """Scripts, pictures and sounds too. One takes the place of the other."""
    e.write("clips/green.blood", SCRIPT.replace("0xff0000", "0x00ff00")); e.do("library", "import", "clips/green.blood")
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=cyan:size=640x360", "-frames:v", "1", e.dir + "/library/card.png"], check=True)
    e.sound("library/bell.wav", 2)
    before = e.state()["project"]
    open_library(e, "Play library/green.blood")
    click_button(e, "Play library/green.blood"); wait_for(lambda: preview(e)["at"] > 0); assert alike(middle(e), (0, 255, 0)) and preview(e)["length"] == 4
    click_button(e, "View library/card.png"); wait_for(lambda: preview(e)["src"] == "library/card.png" and preview(e)["ready"]); wait_for(lambda: alike(middle(e), (0, 255, 255)))
    # There's nothing to play in a picture.
    assert not shows(e, "Play preview") and not preview(e)["playing"]
    e.poke("key", "space"); assert not preview(e)["playing"] and not e.state()["playing"]
    click_button(e, "Play library/bell.wav"); wait_for(lambda: preview(e)["at"] > 0.1); is_near("length", preview(e)["length"], 2, 0.05)
    # What an agent draws for itself is the video, whatever is being watched.
    assert alike(pixel(e.still(1), 320, 180), (255, 0, 0))
    # A command that goes somewhere in the video shows it.
    e.do("seek", 2); wait_for(lambda: preview(e) is None and alike(middle(e), (255, 0, 0)))
    click_button(e, "View library/card.png"); wait_for(lambda: preview(e)); click_button(e, "View library/card.png"); wait_for(lambda: preview(e) is None)
    assert e.state()["project"] == before; e.do("check")


def test_preview_errors(e):
    """What can't be played says why, and neither the timeline nor the next preview suffers from it."""
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "nullsrc=size=640x360,geq=random(1)*255:128:128", "-frames:v", "1", e.dir + "/noise.png"], check=True)
    os.makedirs(e.dir + "/library", exist_ok=True)
    e.write("library/a.mp4", "not a video"); e.write("library/b.wav", "not a sound"); e.write("library/c.png", "not a picture")
    e.write("library/d.blood", SCRIPT.replace("p.box", "p.bax"))
    open_library(e, "Play library/d.blood")
    for button, why in (("Play library/a.mp4", "can't be played"), ("Play library/b.wav", "no sound"), ("View library/c.png", "isn't a picture"), ("Play library/d.blood", "line 5")):
        click_button(e, button); wait_for(lambda: preview(e)["src"] in button and why in preview(e)["error"])
        assert not preview(e)["playing"] and not shows(e, "Play preview") and shows(e, "Close preview") and e.dir not in preview(e)["error"], preview(e)
    assert "All is well" in e.do("check")
    # Mended while it's open, it goes on by itself.
    e.write("library/d.blood", SCRIPT.replace("0xff0000", "0x00ff00")); wait_for(lambda: preview(e)["error"] == "" and alike(middle(e), (0, 255, 0)))
    # It begins like a picture and breaks off. What comes after it still has to work.
    with open(e.dir + "/noise.png", "rb") as f: half = f.read()
    with open(e.dir + "/library/c.png", "wb") as f: f.write(half[:len(half) // 3])
    click_button(e, "View library/c.png"); wait_for(lambda: preview(e)["src"] == "library/c.png" and (preview(e)["ready"] or preview(e)["error"]))
    e.poke("key", "escape"); wait_for(lambda: alike(middle(e), (255, 0, 0)))
    movie(e, "library/a.mp4", seconds=1); click_button(e, "Play library/a.mp4"); wait_for(lambda: preview(e)["at"] > 0); assert alike(middle(e), (0, 0, 255))
    # Gone while it's shown.
    os.remove(e.dir + "/library/a.mp4"); wait_for(lambda: "There's no file" in preview(e)["error"])
    e.poke("key", "escape"); wait_for(lambda: alike(middle(e), (255, 0, 0))); assert "All is well" in e.do("check")


def test_preview_loading(e):
    """A long sound takes a moment to read. Until then it waits at the beginning, and it can be closed."""
    os.makedirs(e.dir + "/library", exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=440:duration=1200", "-b:a", "64k", e.dir + "/library/talk.mp3"], check=True)
    open_library(e, "Play library/talk.mp3")
    click_button(e, "Play library/talk.mp3"); q = preview(e); assert not q["ready"] and q["at"] == 0 and q["error"] == "", q
    e.poke("key", "escape"); wait_for(lambda: preview(e) is None)
    click_button(e, "Play library/talk.mp3"); wait_for(lambda: preview(e)["at"] > 0, 20); assert preview(e)["ready"]


def test_preview_task(e):
    """There's nothing to play while an agent makes it. Then there is, without a place on the timeline."""
    t = e.task("start", "A clip", "--output", "clip.mp4"); src = t["versions"][0]["src"]
    open_library(e, "Add at playhead"); assert not shows(e, f"Play {src}")
    movie(e, f"library/{t['id']}/.v1/clip.mp4", seconds=2); e.write(t["versions"][0]["runId"], "completed"); wait_for(lambda: shows(e, f"Play {src}"))
    click_button(e, f"Play {src}"); wait_for(lambda: preview(e)["at"] > 0); assert alike(middle(e), (0, 0, 255))
    assert len(e.state()["project"]["clips"]) == 1


def test_new_asset_kinds(e):
    """Each kind of asset gets the file it needs, and its agent hears what the words don't say."""
    for words, kind, name, hint in [("A streamer gasps and grins", "Video", "streamer-gasps-grins.mp4", "640x360"),
                                    ("Say: don't blink", "Sound", "say-dont-blink.mp3", None),
                                    ("Title card", "Script", "title-card.blood", "skills/bloodline/scripts.md"),
                                    ("日本", "Picture", "asset.png", "640x360")]:
        before = {t["id"] for t in tasks(e)}
        ask_for(e, words, kind)
        click_button(e, "Create asset")
        wait_for(lambda: len(tasks(e)) > len(before))
        t = next(t for t in tasks(e) if t["id"] not in before)
        prompt = t["versions"][0]["prompt"]
        assert t["name"] == name and prompt.startswith(words) and (hint in prompt if hint else prompt == words), t


def test_new_asset_failed(e):
    """An empty request starts nothing, a closed form keeps its words, and a failed task can be tried again in its row."""
    ask_for(e, "")
    click_button(e, "Create asset")
    time.sleep(0.3)
    assert tasks(e) == [] and shows(e, "What should it be?")
    ask_for(e, "Blue sky")
    e.poke("key", "escape")
    assert not shows(e, "What should it be?")
    click_button(e, "New asset")
    e.write("t3-down", "")
    click_button(e, "Create asset")
    wait_for(lambda: shows(e, "Retry task"))
    assert "isn't running" in json.loads(e.do("library", "--json"))[0]["error"]
    os.unlink(e.dir + "/t3-down")
    click_button(e, "Retry task")
    wait_for(lambda: tasks(e)[0]["versions"][0]["status"] == "running")
    t = tasks(e)[0]
    assert t["name"] == "blue-sky.png" and len(t["versions"]) == 1
    e.write(t["versions"][0]["runId"], "completed")
    wait_for(lambda: shows(e, "Retry task"))
    assert "Finished without" in json.loads(e.do("library", "--json"))[0]["error"]


def test_new_asset_slow(e):
    """While T3 is slow to say how one task is, another one still shows at once. The newest comes first."""
    e.task("start", "First", "--output", "first.png")
    e.poke("key", "l", "cmd")
    wait_for(lambda: shows(e, "Add at playhead"))
    e.write("t3-slow-show", "")
    time.sleep(3.5)
    ask_for(e, "Second")
    click_button(e, "Create asset")
    began = time.monotonic()
    def first():
        click_button(e, "Add at playhead")
        c = e.state()["project"]["clips"][-1]
        e.do("undo") if len(e.state()["project"]["clips"]) > 1 else None
        return c["src"].endswith("/second.png")
    wait_for(first, 4)
    assert time.monotonic() - began < 2.5, f"it took {time.monotonic() - began:.1f} s"
    os.unlink(e.dir + "/t3-slow-show")


def test_launch_interrupted(e):
    """If whoever starts a task dies on the way, the block says so and can be tried again."""
    e.write("t3-slow", "")
    task = json.loads(e.do("task", "start", "Draw", "--output", "card.png", "--at", 1, "--track", "front", "--json"))
    subprocess.run(["pkill", "-9", "-f", f"task launch {task['id']}"], check=True)
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "failed")
    assert "interrupted" in e.refuse("check")


def test_short_file(e):
    """Short deliveries retain the reserved cut and report the overrun in check and state."""
    task = e.task("start", "Say it", "--output", "voice.wav", "--at", 1, "--length", 4)
    e.sound("voice.wav", 2.5)
    shutil.copy(e.dir + "/voice.wav", e.sent(task["threadId"], "path"))
    e.write(task["versions"][0]["runId"], "completed")
    wait_for(lambda: not e.state()["placeholders"])
    assert "source ends 1.5 s early" in e.refuse("check")
    assert "ends 1.5 s before" in e.do("state"), e.do("state")
    assert "4 s long and its file 2.5 s" in e.do("task", "wait", task["id"])


def configured(e):
    """Settings for the tasks of all videos, but only of this test."""
    e.env = {**e.env, "BLOODLINE_CONFIG": tempfile.mkdtemp(prefix="bl-config-", dir=CACHES)}
    return os.path.realpath(e.env["BLOODLINE_CONFIG"])


def test_task_shared(e):
    """Tasks of all videos are in one T3 project, and the files stay with their video."""
    config = configured(e); other = Editor("other", opened=False, env=e.env); own = tempfile.mkdtemp(prefix="bl-home-", dir=CACHES)
    try:
        one, two = e.task("start", "Draw", "--output", "a.png"), other.task("start", "Draw", "--output", "a.png")
        assert os.path.realpath(e.sent(one["threadId"], "home")) == os.path.realpath(other.sent(two["threadId"], "home")) == config + "/t3"
        for x, t in ((e, one), (other, two)):
            assert x.sent(t["threadId"], "path").startswith(f"{x.dir}/library/{t['id']}/")
            paint(x, t); wait_for(lambda: "ready" in x.do("library"))
            assert os.path.exists(f"{x.dir}/{t['versions'][0]['src']}") and os.path.basename(x.dir) in t["title"]
        assert len(json.loads(e.do("library", "--json"))) == len(json.loads(other.do("library", "--json"))) == 1
        # A folder of the person's own, for both. Threads that exist stay where they are.
        assert own in other.do("task", "project", own) and json.loads(e.do("task", "project", "--json"))["folder"] == os.path.realpath(own)
        t = e.task("start", "Draw", "--output", "b.png")
        assert e.sent(t["threadId"], "home") == os.path.realpath(own)
        assert e.task("iterate", one["id"], "Again")["threadId"] == one["threadId"]
        e.refuse("task", "project", own + "/missing")
        os.rmdir(own); t = e.task("start", "Draw", "--output", "c.png")
        assert "task project" in t["versions"][0]["error"]
        assert "/t3" in e.do("task", "project", "default")
        e.do("task", "retry", t["id"])
        wait_for(lambda: "running" in e.do("task", "show", t["id"]))
    finally: other.close()


def test_task_model(e):
    """Without a model the block says what to do. One command chooses it for all videos, and a retry fills the block."""
    configured(e); e.write("t3-no-model", ""); e.write("t3-used", "claudeAgent claude-sonnet-5-5\ncodex gpt-6-luna\nclaudeAgent claude-sonnet-5-5")
    task = e.task("start", "Draw", "--output", "card.png", "--at", 1, "--length", 2, "--track", "front")
    v = task["versions"][0]
    assert v["status"] == "failed" and v["error"].startswith("No model is chosen. Pick one with Change model, or see: bloodline task model") and "threadId" not in task, v
    wait_for(lambda: "bloodline task model" in e.refuse("check"))
    said = json.loads(e.do("task", "model", "--json"))
    assert said == {"used": [{"provider": "claudeAgent", "model": "claude-sonnet-5-5"}, {"provider": "codex", "model": "gpt-6-luna"}],
                    "offers": [{"provider": "claudeAgent", "models": ["claude-opus-5-5", "claude-sonnet-5-5"], "more": 0}, {"provider": "codex", "models": ["gpt-6-luna", "gpt-6-sol"], "more": 3}]}, said
    assert "bloodline task model codex gpt-6-luna" in e.do("task", "model")
    for wrong in (("codex",), ("a", "b", "c"), ("two words", "x"), ("codex", "--json")): e.refuse("task", "model", *wrong)
    # A name that T3 doesn't know: the answer lists those that it does.
    e.do("task", "model", "claudeAgent", "wrong"); e.do("task", "retry", task["id"])
    wait_for(lambda: "Advertised models: claude-opus-5-5" in e.do("task", "show", task["id"]))
    assert "claude-sonnet-5-5" in e.do("task", "model", "claudeAgent", "claude-sonnet-5-5")
    e.do("task", "retry", task["id"])
    wait_for(lambda: "running" in e.do("task", "show", task["id"]))
    task = json.loads(e.do("task", "show", task["id"], "--json"))
    assert e.sent(task["threadId"], "model") == task["versions"][0]["model"] == "claudeAgent claude-sonnet-5-5" and "model" not in task
    # The agent fails. Another model needs another thread, and the version and the block stay the same.
    e.write(task["versions"][0]["runId"], "failed")
    wait_for(lambda: e.state()["placeholders"][0]["status"] == "failed")
    e.refuse("task", "retry", task["id"], "--model", "gpt-6-luna"); e.refuse("task", "show", task["id"], "--provider", "codex", "--model", "gpt-6-luna")
    again = e.task("retry", task["id"], "--provider", "codex", "--model", "gpt-6-luna")
    assert again["threadId"] != task["threadId"] and len(again["versions"]) == 1 and again["versions"][0]["src"] == v["src"]
    assert e.sent(again["threadId"], "model") == "codex gpt-6-luna" and "fresh" not in again
    paint(e, again); wait_for(lambda: not e.state()["placeholders"]); e.do("check")
    assert alike(pixel(e.still(2), 300, 200), (0, 255, 255))
    # That model stays with the task. A revision in a new thread gets the first request along.
    assert e.task("iterate", task["id"], "Brighter")["threadId"] == again["threadId"]
    paint(e, json.loads(e.do("task", "show", task["id"], "--json"))); wait_for(lambda: "running" not in e.do("task", "show", task["id"]))
    third = e.task("iterate", task["id"], "Darker", "--provider", "claudeAgent", "--model", "claude-opus-5-5")
    assert third["threadId"] != again["threadId"] and "The first request was: Draw" in e.sent(third["threadId"], "message")
    e.do("task", "model", "default"); assert "provider" not in json.loads(e.do("task", "model", "--json"))


def test_task_question(e):
    """An agent's question shows up here and is answered here, and the same version goes on."""
    e.do("seek", 2)
    task = e.task("start", "Draw", "--output", "card.png", "--at", 1, "--length", 3, "--track", "front")
    key, thread, v = task["id"], task["threadId"], task["versions"][0]
    assert "BLOODLINE QUESTION:" in e.sent(thread, "message") and e.sent(thread, "message").endswith("Draw")
    assert "isn't asking" in e.refuse("task", "answer", key, "Blue")
    e.write(v["runId"], "question")
    done = json.loads(e.do("task", "wait", key, "--json"))["tasks"][0]["versions"][0]
    assert done["status"] == "waiting" and done["question"] == "Red or blue?\nBlue fits \"the sea\".", done
    wait_for(lambda: e.state()["placeholders"][0].get("question", "").startswith("Red or blue?"))
    assert "Red or blue?" in e.do("state") and "task answer" in e.refuse("check") and "Red or blue?" in e.do("task", "show", key)
    assert json.loads(e.do("library", "--json"))[0]["question"].startswith("Red")
    assert "Answer it first" in e.refuse("task", "iterate", key, "Bigger")
    assert "Give an answer" in e.refuse("task", "answer", key, " ")
    # A failed connection keeps the question.
    e.write("t3-down", ""); assert "isn't running" in e.refuse("task", "answer", key, "Blue"); os.unlink(e.dir + "/t3-down")
    e.do("task", "answer", key, 'Blue, like "$HOME"')
    assert 'Blue, like "$HOME"' in e.sent(thread, "message")
    now = json.loads(e.do("task", "show", key, "--json"))
    assert now["threadId"] == thread and len(now["versions"]) == 1 and now["versions"][0]["status"] == "running" and "question" not in now["versions"][0]
    assert e.sent(thread, "path") == f"{e.dir}/library/{key}/.v1/card.png"
    # The next one is answered in a terminal. The command shows the question and waits for the words.
    e.write(now["versions"][0]["runId"], "question")
    wait_for(lambda: shows(e, "Answer"))
    e.poke("key", "j", "cmd"); time.sleep(1.5); e.poke("text", f"bloodline task answer {key}"); e.poke("key", "enter")
    time.sleep(1.5); e.poke("text", "Red then"); e.poke("key", "enter")
    wait_for(lambda: "Red then" in e.sent(thread, "message"), 8)
    now = json.loads(e.do("task", "show", key, "--json"))
    assert [a["answer"] for a in now["versions"][0]["answers"]] == ['Blue, like "$HOME"', "Red then"]
    # Somebody answers the third one in T3 Code. That counts too.
    e.write(now["versions"][0]["runId"], "question"); wait_for(lambda: "Red or" in e.do("task", "show", key))
    e.write(now["versions"][0]["runId"], "answered"); wait_for(lambda: "running" in e.do("task", "show", key))
    now = json.loads(e.do("task", "show", key, "--json"))
    assert now["versions"][0]["runId"] == f"{thread}:4"
    # A run that waits for a tool is still running, and what only T3 Code can answer says so.
    e.write(now["versions"][0]["runId"], "render"); assert "running" in e.do("task", "show", key)
    e.write(now["versions"][0]["runId"], "waiting"); assert "only its window" in e.do("task", "show", key)
    assert "https://" in e.refuse("task", "answer", key, "Yes")
    paint(e, now); wait_for(lambda: not e.state()["placeholders"]); e.do("check")
    assert alike(pixel(e.still(2), 300, 200), (0, 255, 255))
    # Words in the middle of a sentence are no question. Neither is one after the file is there.
    text = e.task("start", "Write"); e.write(text["versions"][0]["runId"], "mentions")
    wait_for(lambda: "completed" in e.do("task", "show", text["id"]))


def fill(e, label, words):
    """Writes in a field, as a person does."""
    wait_for(lambda: shows(e, label))
    click_button(e, label); e.poke("text", words)


def asked(e): return tasks(e)[0]["versions"][-1]


def test_panel_answer(e):
    """A question is read and answered in the window, from the block or from its row, and nobody needs a terminal."""
    e.do("seek", 2)
    task = e.task("start", "Draw a boat", "--output", "card.png", "--at", 0, "--length", 4, "--track", "front")
    e.write(task["versions"][0]["runId"], "question")
    wait_for(lambda: shows(e, "Answer"))
    click_button(e, "Answer")
    # The field has the keyboard at once.
    wait_for(lambda: shows(e, "Your answer")); time.sleep(0.3)
    e.poke("text", " --blue, like the sea"); time.sleep(0.1)
    # A failed connection keeps the question and the words.
    e.write("t3-down", ""); click_button(e, "Send answer")
    wait_for(lambda: not shows(e, "Send answer")); wait_for(lambda: shows(e, "Send answer"))
    assert asked(e)["status"] == "waiting"
    os.unlink(e.dir + "/t3-down"); click_button(e, "Your answer"); e.poke("key", "enter")
    wait_for(lambda: asked(e)["status"] == "running")
    assert "--blue, like the sea" in e.sent(task["threadId"], "message") and len(asked(e)["answers"]) == 1
    wait_for(lambda: not shows(e, "Your answer"))
    # The second one comes while the panel is open.
    e.write(asked(e)["runId"], "question"); wait_for(lambda: shows(e, "Your answer")); time.sleep(0.3)
    click_button(e, "Send answer"); time.sleep(0.2); assert asked(e)["status"] == "waiting"
    e.poke("text", "Red"); click_button(e, "Send answer")
    wait_for(lambda: asked(e)["status"] == "running")
    assert [a["answer"] for a in asked(e)["answers"]] == ["--blue, like the sea", "Red"]
    # What only T3 Code can answer has a way there, and the task can be stopped instead.
    e.write(asked(e)["runId"], "waiting"); wait_for(lambda: shows(e, "Open in T3 Code") and shows(e, "Stop this task"))
    e.write(asked(e)["runId"], "running"); wait_for(lambda: not shows(e, "Open in T3 Code"))
    paint(e, tasks(e)[0]); wait_for(lambda: shows(e, "Place at playhead"))
    assert not shows(e, "Terminal input") and alike(pixel(e.still(2), 300, 200), (0, 255, 255))


def test_panel_model(e):
    """Without a model the window offers those that T3 Code has. The chosen one is for this try, or for everything from now on."""
    config = configured(e); e.do("close"); e.window.wait(10); e.window.stdout.close(); e.open()
    e.write("t3-no-model", ""); e.do("seek", 0)
    ask_for(e, "A boat"); click_button(e, "Only in the library for now"); click_button(e, "Create asset")
    wait_for(lambda: tasks(e) and asked(e)["status"] == "failed")
    assert len(e.state()["project"]["clips"]) == 2
    wait_for(lambda: shows(e, "Details")); click_button(e, "Details")
    wait_for(lambda: shows(e, "Change model")); click_button(e, "Change model")
    wait_for(lambda: shows(e, "gpt-6-sol") and shows(e, "claude-opus-5-5"))
    click_button(e, "gpt-6-sol"); click_button(e, "Try again")
    wait_for(lambda: asked(e)["status"] == "running")
    first = tasks(e)[0]
    assert e.sent(first["threadId"], "model") == "codex gpt-6-sol" and len(first["versions"]) == 1 and not os.path.exists(config + "/task-model")
    # Another one for the next try, and for all new assets.
    e.write(asked(e)["runId"], "failed"); wait_for(lambda: shows(e, "Try again"))
    click_button(e, "Change model"); wait_for(lambda: shows(e, "claude-opus-5-5")); click_button(e, "claude-opus-5-5")
    click_button(e, "Use it for all new assets too"); time.sleep(0.2); click_button(e, "Try again")
    wait_for(lambda: asked(e)["status"] == "running")
    assert e.sent(tasks(e)[0]["threadId"], "model") == "claudeAgent claude-opus-5-5" and tasks(e)[0]["threadId"] != first["threadId"]
    click_button(e, "‹ Library"); before = tasks(e)[0]["id"]
    ask_for(e, "A lake"); click_button(e, "Create asset")
    wait_for(lambda: len(tasks(e)) == 2 and all(t["versions"][0]["status"] == "running" for t in tasks(e)))
    lake = next(t for t in tasks(e) if t["id"] != before)
    assert e.sent(lake["threadId"], "model") == "claudeAgent claude-opus-5-5"
    # One that isn't in the list can be written. A wrong one says which there are, in the panel.
    ask_for(e, "A hill"); click_button(e, "Change model"); fill(e, "Provider and model", "codex wrong"); e.poke("key", "enter")
    time.sleep(0.3); click_button(e, "Create asset")
    wait_for(lambda: any("gpt-6-sol and 3 more." in t["versions"][0].get("error", "") for t in tasks(e)))
    assert "orchestrator" not in json.dumps(tasks(e))
    # Nothing answers: the window says why.
    e.write("t3-down", ""); ask_for(e, "A sea"); assert shows(e, "Change model")


def test_panel_stop(e):
    """A task that's stuck can be stopped and begun again. What the first agent still writes arrives nowhere."""
    e.do("seek", 1); task = e.task("start", "Draw", "--output", "card.png", "--at", 0, "--length", 3, "--track", "front")
    old = e.sent(task["threadId"], "path")
    e.poke("key", "l", "cmd"); wait_for(lambda: shows(e, "Details")); click_button(e, "Details")
    wait_for(lambda: shows(e, "Stop this task")); click_button(e, "Stop this task")
    wait_for(lambda: shows(e, "Try again")); assert asked(e)["status"] == "failed" and "Stopped here" in asked(e)["error"]
    paint(e, task, "red"); time.sleep(1.2); assert asked(e)["status"] == "failed"
    click_button(e, "Try again"); wait_for(lambda: asked(e)["status"] == "running")
    now = tasks(e)[0]
    assert now["threadId"] != task["threadId"] and len(now["versions"]) == 1 and e.sent(now["threadId"], "path") != old
    paint(e, now); wait_for(lambda: not e.state()["placeholders"])
    assert alike(pixel(e.still(1), 300, 200), (0, 255, 255)) and sorted(os.listdir(f"{e.dir}/library/{now['id']}/v1")) == ["card.png"]
    assert "isn't running" in e.refuse("task", "stop", now["id"])
    # The command does the same.
    e.task("iterate", now["id"], "Bigger"); e.do("task", "stop", now["id"]); assert asked(e)["status"] == "failed"


def test_panel_change(e):
    """An asset gets another version from the window, its blocks change over if somebody wants that, and old ones stay."""
    e.do("seek", 1); task = e.task("start", "Draw", "--output", "card.png", "--at", 0, "--length", 3, "--track", "front")
    paint(e, task); wait_for(lambda: not e.state()["placeholders"])
    e.poke("key", "l", "cmd"); wait_for(lambda: shows(e, "Details")); click_button(e, "Details")
    fill(e, "What should be different?", "Make it yellow"); click_button(e, "Make version 2")
    wait_for(lambda: len(tasks(e)[0]["versions"]) == 2 and asked(e)["status"] == "running")
    assert e.clip("card")["next"].endswith("/v2/card.png") and e.sent(task["threadId"], "message").endswith("Make it yellow")
    paint(e, tasks(e)[0], "yellow"); wait_for(lambda: "/v2/" in e.clip("card")["src"])
    # The third is for the library alone.
    wait_for(lambda: shows(e, "✓ Blocks that show it change over")); click_button(e, "✓ Blocks that show it change over")
    fill(e, "What should be different?", "Make it blue"); click_button(e, "Make version 3")
    wait_for(lambda: len(tasks(e)[0]["versions"]) == 3 and asked(e)["status"] == "running")
    paint(e, tasks(e)[0], "blue"); wait_for(lambda: asked(e)["status"] == "completed"); time.sleep(0.8)
    assert "/v2/" in e.clip("card")["src"] and "next" not in e.clip("card")
    # Any version can be looked at and placed.
    click_button(e, "v1"); wait_for(lambda: shows(e, "Look at it")); click_button(e, "Look at it"); wait_for(lambda: (preview(e) or {}).get("ready"))
    assert "/v1/" in preview(e)["src"]
    click_button(e, "Place at playhead"); wait_for(lambda: len(e.state()["project"]["clips"]) == 3)
    assert "/v1/" in e.state()["project"]["clips"][-1]["src"]


def test_panel_text(e):
    """A written answer can be read in the library, and a file comes in without Finder."""
    text = e.task("start", "Write"); e.write(text["versions"][0]["runId"], "completed")
    wait_for(lambda: "Done." in open(f"{e.dir}/{text['versions'][0]['src']}").read() if os.path.exists(f"{e.dir}/{text['versions'][0]['src']}") else False)
    outside = tempfile.mkdtemp(prefix="bl-in-", dir=CACHES)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=cyan:size=64x36", "-frames:v", "1", outside + "/my card.png"], check=True)
    e.poke("key", "l", "cmd"); make_folder(e, "Stills"); click_button(e, "▸  Stills")
    e.poke("pick", outside + "/my card.png")
    wait_for(lambda: any(a["src"] == "library/my card.png" for a in json.loads(e.do("library", "--json"))))
    wait_for(lambda: next(a for a in json.loads(e.do("library", "--json")) if a["src"] == "library/my card.png").get("folder") == "Stills")
    e.poke("pick", outside + "/missing.png"); time.sleep(0.8)
    assert len(json.loads(e.do("library", "--json"))) == 2
    click_button(e, "Library / Stills"); wait_for(lambda: shows(e, "Details")); click_button(e, "Details"); wait_for(lambda: shows(e, "‹ Library"))


def test_inspector(e):
    """Everything about a block, a track and the video can be changed without a command, and undone."""
    e.poke("key", "i", "cmd"); wait_for(lambda: shows(e, "Portrait 1080 × 1920"))
    click_button(e, "Square 1080 × 1080"); p = e.state()["project"]; assert (p["width"], p["height"]) == (1080, 1080)
    click_button(e, "60"); assert e.state()["project"]["fps"] == 60
    fill_over(e, "Width", "640"); fill_over(e, "Height", "360"); e.poke("key", "enter")
    p = e.state()["project"]; assert (p["width"], p["height"]) == (640, 360), p
    e.do("undo"); assert e.state()["project"]["height"] == 1080; e.do("redo")
    # A block: typed, one step more, and what's typed counts when somebody goes elsewhere.
    e.do("select", "title"); wait_for(lambda: shows(e, "Opacity"))
    scroll_to(e, "Opacity"); fill_over(e, "Opacity", "0.5"); e.poke("key", "enter"); assert e.clip("title")["opacity"] == 0.5
    click_button(e, "Opacity up"); assert e.clip("title")["opacity"] == 0.6
    fill_over(e, "Scale", "0.5"); click_button(e, "X up"); c = e.clip("title"); assert c["scale"] == 0.5 and c["x"] == 10, c
    fill_over(e, "Scale", "0.9"); e.poke("key", "escape"); assert e.clip("title")["scale"] == 0.5
    fill_over(e, "Scale", "lots"); e.poke("key", "enter"); assert e.clip("title")["scale"] == 0.5
    # An effect with its knobs.
    scroll_to(e, "Add an effect"); click_button(e, "Add an effect"); scroll_to(e, "Add Blur"); click_button(e, "Add Blur")
    assert e.clip("title")["effects"][0]["kind"] == "blur"
    scroll_to(e, "radius", up=True); fill_over(e, "radius", "4"); e.poke("key", "enter"); assert e.clip("title")["effects"][0]["set"]["radius"] == 4
    scroll_to(e, "Remove Blur", up=True); click_button(e, "Remove Blur"); assert "effects" not in e.clip("title") or not e.clip("title")["effects"]
    # A track.
    e.do("select", "T1"); wait_for(lambda: shows(e, "Mute this track")); click_button(e, "Mute this track")
    assert e.state()["project"]["tracks"][0]["muted"]
    fill_over(e, "Name", "Titles"); e.poke("key", "enter"); wait_for(lambda: e.state()["selected"] == "Titles")


def test_inspector_controls(e):
    """The controls of a script are fields and buttons, and a mistake can be read as a whole."""
    e.write("clips/title.blood", """namespace title
pub fn draw(mut p: bl.Pen) {
    let words = p.words("Words", "Hello")
    let size = p.number("Size", 40.0, 20.0, 200.0)
    let on = p.toggle("Blue", false)
    p.fill(if on { bl.rgb(0x0000ff) } else { p.color("Accent", 0xff0000) })
    p.text(words, x: 20.0, y: 20.0, size: size)
}
""")
    e.do("check"); e.do("select", "title"); e.poke("key", "i", "cmd")
    wait_for(lambda: shows(e, "Accent green"))
    click_button(e, "Accent green"); e.do("check"); assert alike(pixel(e.still(1), 600, 300), (0x33, 0xdd, 0x88))
    fill_over(e, "Words", "Hi = there"); e.poke("key", "enter"); fill_over(e, "Size", "60"); e.poke("key", "enter"); click_button(e, "Blue: off")
    c = e.clip("title"); assert c["controls"] == {"Accent": "#33dd88", "Words": "Hi = there", "Size": "60", "Blue": "1"}, c
    wait_for(lambda: shows(e, "Blue: on")); assert alike(pixel(e.still(1), 600, 300), (0, 0, 255))


def test_inspector_change(e):
    """Any block can be handed to an agent. It changes over when that's done, and undo takes it back."""
    e.do("select", "title"); e.poke("key", "i", "cmd"); wait_for(lambda: shows(e, "How should this block change?"))
    scroll_to(e, "Ask an agent"); click_button(e, "How should this block change?"); e.poke("text", "Make it green"); click_button(e, "Ask an agent")
    wait_for(lambda: tasks(e) and asked(e)["status"] == "running")
    t = tasks(e)[0]; said = e.sent(t["threadId"], "message")
    assert f"Begin with {e.dir}/clips/title.blood" in said and "Make it green" in said and "scripts.md" in said
    assert e.clip("title")["src"] == "clips/title.blood" and e.clip("title")["next"] == t["versions"][0]["src"]
    with open(e.sent(t["threadId"], "path"), "w") as f: f.write(SCRIPT.replace("0xff0000", "0x00ff00").replace("namespace title", "namespace title"))
    e.write(t["versions"][0]["runId"], "completed")
    wait_for(lambda: "next" not in e.clip("title") and e.clip("title")["src"].startswith("library/")); e.do("check")
    assert alike(pixel(e.still(1), 600, 300), (0, 255, 0)), pixel(e.still(1), 600, 300)
    e.do("undo"); assert e.clip("title")["src"] == "clips/title.blood"


def test_export_button(e):
    """The bar exports, shows how far it is, stops it, and plays the movie afterwards."""
    e.do("trim", "title", "--length", 2); click_button(e, "Export the movie")
    wait_for(lambda: shows(e, "Stop the export")); click_button(e, "Stop the export"); wait_for(lambda: shows(e, "Export the movie"))
    assert not shows(e, "Watch the exported movie")
    click_button(e, "Export the movie"); wait_for(lambda: shows(e, "Watch the exported movie"), 60)
    click_button(e, "Watch the exported movie"); wait_for(lambda: (preview(e) or {}).get("ready")); is_near("the movie", preview(e)["length"], 2, 0.1)


def scroll_to(e, label, up=False):
    """Turns the wheel over the inspector until something is in sight."""
    x, y = 1440 - 132, 300
    for _ in range(60):
        if shows(e, label):
            top = e.where(label)[1]
            if 130 < top < 500: return
            up = top < 130
        e.poke("wheel", x, y, 0, -90 if up else 90); time.sleep(0.03)
    raise AssertionError(f"{label} can't be scrolled to")


def fill_over(e, label, words):
    """Puts other words into a field."""
    click_button(e, label); e.poke("key", "a", "cmd"); e.poke("text", words)


def test_task_question_copied(e):
    """Only the project that asked for an asset can answer its question. A copy just waits for the file."""
    task = e.task("start", "Draw", "--output", "card.png", "--at", 1, "--length", 2, "--track", "front"); key = task["id"]
    e.write(task["versions"][0]["runId"], "question"); wait_for(lambda: "Red or blue?" in e.do("task", "show", key))
    copy = e.dir + "-copy"
    try:
        e.do("create", copy, "--from", e.dir)
        assert "running" in e.do("task", "show", key, "--project", copy) and "isn't asking" in e.refuse("task", "answer", key, "Blue", "--project", copy)
        e.do("task", "answer", key, "Blue"); paint(e, json.loads(e.do("task", "show", key, "--json")))
        wait_for(lambda: "completed" in e.do("task", "show", key, "--project", copy)); assert os.path.exists(f"{copy}/{task['versions'][0]['src']}")
    finally: shutil.rmtree(copy, ignore_errors=True)


def test_task_settlement(e):
    """Only a published success settles. Retry, reopen and iterate keep the thread and its history."""
    import t3_server
    def stop():
        e.do("close"); e.window.wait(10); e.window.stdout.close()
    stop()
    server = t3_server.start(e)
    try:
        job = e.task("start", "Draw", "--output", "card.png")
        thread, key = job["threadId"], job["id"]
        def show(): return json.loads(e.do("task", "show", key, "--json"))["versions"][-1]
        run = job["versions"][0]["runId"]
        for state in ("running", "render", "unknown-wait", "background", "active", "request", "decision", "completed-request", "stale", "failed"):
            e.write(run, state)
            expected = "failed" if state == "failed" else "waiting" if "request" in state or state == "decision" else "running"
            assert show()["status"] == expected and not server.calls, state
        job = e.task("retry", key)
        assert job["threadId"] == thread
        e.write(job["versions"][-1]["runId"], "completed")
        assert show()["status"] == "failed" and not server.calls  # Missing primary output.
        job = e.task("retry", key)
        run = job["versions"][-1]["runId"]
        paint(e, job)
        e.write(run, "render")
        assert show()["status"] == "running" and not server.calls  # File exists, tool still busy.
        server.fail = True
        e.write(run, "completed")
        assert show()["status"] == "completed" and server.calls == [thread]
        server.fail = False
        e.open()
        wait_for(lambda: len(server.calls) == 2, 10)
        assert show()["status"] == "completed"
        stop()
        job = e.task("iterate", key, "Make it blue")
        assert job["threadId"] == thread and len(job["versions"]) == 2
        assert job["versions"][0]["status"] == "completed" and server.calls == [thread]*2
        paint(e, job, "blue")
        e.open()  # Finished while closed. The background collector alone should settle it.
        wait_for(lambda: len(server.calls) == 3, 10)
        assert show()["status"] == "completed" and server.calls == [thread]*3
        stop()
        job = e.task("start", "Write a summary")
        key = job["id"]
        e.write(job["versions"][0]["runId"], "settled")
        assert show()["status"] == "completed" and server.calls == [thread]*3
        # A delayed retry must leave a newer conversation alone.
        server.fail = True
        job = e.task("iterate", key, "Shorter")
        run = job["versions"][-1]["runId"]
        e.write(run, "completed")
        assert show()["status"] == "completed" and server.calls[-1] == job["threadId"]
        server.fail = False
        e.write(run, "other-request")
        assert show()["status"] == "completed" and len(server.calls) == 4
        job = e.task("start", "Write a second summary")
        key = job["id"]
        run = job["versions"][0]["runId"]
        e.write(run, "decision")
        assert show()["status"] == "waiting" and len(server.calls) == 4
        e.write(run, "answered")
        answer = show()
        assert answer["status"] == "running" and answer["runId"] != run and len(server.calls) == 4
        e.write(answer["runId"], "completed")
        assert show()["status"] == "completed" and server.calls[4:] == [job["threadId"]]
        e.open()
    finally:
        server.shutdown(); server.server_close()


def test_task_input(e):
    """A tool wait needs no answer. Only requests on this run stop task wait."""
    job = e.task("start", "Render a wide shot", "--output", "wide.mp4", "--at", 1, "--length", 2)
    run = job["versions"][0]["runId"]
    for flag, expected in [("render", "running"), ("unknown-wait", "running"),
                           ("other-request", "running"), ("request", "waiting"),
                           ("render", "running"), ("waiting", "waiting")]:
        e.write(run, flag)
        # The window can already be polling the previous state when the flag changes.
        wait_for(lambda: json.loads(e.do("task", "show", job["id"], "--json"))["versions"][0]["status"] == expected)
        row = json.loads(e.do("library", "--json"))[0]
        assert row["status"] == "loading" and row["state"] == expected, row
        wait_for(lambda: any(g["status"] == expected for g in e.state()["placeholders"]))
    assert "waiting" in e.do("task", "wait", job["id"])


def test_task_results(e):
    """Independent tasks, waiting, a transient error, arbitrary text and a missing output."""
    text = e.task("start", "Write a summary")
    job = e.task("start", "Draw a square", "--output", "square.png")
    v = job["versions"][0]
    e.write(v["runId"], "waiting")
    assert "waiting" in e.do("task", "show", job["id"])
    e.write(v["runId"], "offline")
    assert "unavailable" in e.do("task", "list")
    e.do("add", v["src"])
    e.write(v["runId"], "completed")
    result = text["versions"][0]
    e.write(result["runId"], "completed")
    tasks = json.loads(e.do("task", "list", "--json"))
    assert len(tasks) == 2
    assert e.read(result["src"]) == "Done."
    assert "Finished without" in e.do("task", "show", job["id"])
    assert "failed" in e.do("library")
    wait_for(lambda: not e.state()["loading"])
    assert "square.png" in e.refuse("check")
    e.do("remove", "square")
    e.do("check")
    other = Editor("copy", opened=False)
    try:
        other.refuse("task", "iterate", text["id"], "cross-project")
        shutil.copytree(e.dir + "/library", other.dir + "/library", dirs_exist_ok=True)
        other.refuse("task", "iterate", text["id"], "copied")
    finally: other.close()


# ── Background tasks of the whole video ──────────────────────────────────────────────────────

def jobs(e): return json.loads(e.do("job", "list", "--json"))
def job(e, *words):
    """Starts a background task, and waits until T3 has it: its row, its thread and its run."""
    j = json.loads(e.do("job", "start", *words, "--json"))
    assert j["status"] == "starting" and j["mine"], j
    return on_it(e, j["id"])
def on_it(e, key):
    wait_for(lambda: job_now(e, key)["status"] != "starting")
    t = json.loads(e.read(f".jobs/{key}/.task.json"))
    return key, t.get("threadId"), t["versions"][-1]["runId"]
def job_now(e, key): return json.loads(e.do("job", "show", key, "--json"))
def agent(e, *words, bad=False):
    """What the agent of a background task does: it works in another folder and names the project."""
    r = subprocess.run([BLOODLINE, "--project", e.dir, *map(str, words)], cwd=CACHES, capture_output=True, text=True, timeout=60, env=e.env)
    said = (r.stdout + r.stderr).strip()
    assert (r.returncode != 0) == bad, f"{words}: {said}"
    return said


def test_jobs_agent(e):
    """A background task is no asset. Its agent edits the open project by commands, and whoever watches keeps their place."""
    began = time.monotonic()
    key, thread, run = job(e, "Find three xQc clips and file them in a folder.\nKeep them short.", "--provider", "claudeAgent", "--model", "claude-opus-5-5")
    assert time.monotonic() - began < 6 and not tasks(e) and json.loads(e.do("library", "--json")) == []
    sent = e.sent(thread, "message")
    for part in (e.dir, ROOT + "/target/bloodline", ROOT + "/skills/bloodline/SKILL.md", "one task start for each", "--if", "BLOODLINE QUESTION:", "BLOODLINE FAILED:"): assert part in sent, part
    assert sent.endswith("Request:\nFind three xQc clips and file them in a folder.\nKeep them short.") and e.sent(thread, "model") == "claudeAgent claude-opus-5-5"
    assert job_now(e, key)["label"] == "Find three xQc clips and file them in a folder."
    # Somebody is watching, and has chosen something.
    e.do("seek", 1); e.do("select", "title")
    was = e.state()
    now = json.loads(agent(e, "state", "--json")); assert now["token"] == was["token"]
    agent(e, "do", "track add front --id Cards", "move title --at 2 --track Cards", "set title opacity=0.5", "--if", now["token"])
    after = e.state()
    assert after["project"] != was["project"] and (after["playhead"], after["selected"], after["front"]) == (was["playhead"], was["selected"], True)
    assert "changed since" in agent(e, "move", "title", "--at", 3, "--if", now["token"], bad=True) and e.state()["project"] == after["project"]
    # A new block of the agent's doesn't take the place of what somebody has chosen, not even if that's nothing.
    agent(e, "copy", "title", "--at", 20); agent(e, "add", "clips/title.blood", "--at", 30, "--id", "theirs"); assert e.state()["selected"] == "title"
    e.do("select", ""); agent(e, "do", "add clips/title.blood --at 40"); assert e.state()["selected"] == ""
    e.do("undo", 3); e.do("select", "title")
    # All of it is one step.
    e.do("undo"); assert e.state()["project"] == was["project"]; e.do("redo"); assert e.state()["project"] == after["project"]
    # It waits for something in the background, and then its thread goes on with another run.
    e.write(run, "background"); assert job_now(e, key)["status"] == "running"
    e.write(run, "answered"); wait_for(lambda: json.loads(e.read(f".jobs/{key}/.task.json"))["versions"][0]["runId"] == f"{thread}:2")
    assert job_now(e, key)["status"] == "running" and "question" not in job_now(e, key)
    report = "Three clips are in Clips/xQc.\nNone of them is on the timeline yet."
    e.write(thread + ".said", report); e.write(f"{thread}:2", "completed")
    wait_for(lambda: job_now(e, key)["status"] == "completed")
    assert job_now(e, key)["report"] == report and report.split("\n")[1] in e.do("job", "show", key)
    assert e.read(f".jobs/{key}/v1/report.md") == report and json.loads(e.do("library", "--json")) == []
    assert "still at work" not in e.do("job", "list")


def test_jobs_go_on(e):
    """More for the same agent, a failure with its reason, another try, and out of the list."""
    e.refuse("job", "start", "   ")
    key, thread, run = job(e, "Make a first cut", "--label", "First cut")
    assert "still at work" in e.refuse("job", "continue", key, "Shorter") and "still at work" in e.refuse("job", "remove", key)
    assert "Only one that failed" not in e.refuse("job", "retry", key)
    e.write(thread + ".said", "It's cut."); e.write(run, "completed"); wait_for(lambda: job_now(e, key)["status"] == "completed")
    assert "Only one that failed" in e.refuse("job", "retry", key)
    e.do("job", "continue", key, "Shorter, please"); _, again, run = on_it(e, key)
    assert again == thread and run == f"{thread}:2" and e.sent(thread, "message").endswith("Shorter, please") and "v1/report.md" in e.sent(thread, "message")
    # T3 may show the run before for a moment. Its reply isn't this one's.
    e.write(run, "lag")
    for _ in range(3): assert job_now(e, key)["status"] == "running"
    e.write(thread + ".said", "I looked everywhere.\n\n**BLOODLINE FAILED:** The footage has no sound."); e.write(run, "completed")
    wait_for(lambda: job_now(e, key)["status"] == "failed")
    assert job_now(e, key)["error"] == "The footage has no sound." and "job retry" in e.do("job", "show", key)
    e.do("job", "retry", key); _, again, run = on_it(e, key)
    assert again == thread and "The footage has no sound." in e.sent(thread, "message") and e.sent(thread, "message").endswith("Shorter, please")
    e.write(run, "failed"); wait_for(lambda: job_now(e, key)["status"] == "failed"); assert "stopped in T3 Code" in job_now(e, key)["error"]
    # Another model needs another thread, which hasn't heard anything yet.
    e.do("job", "retry", key, "--provider", "codex", "--model", "gpt-6-sol"); _, other, run = on_it(e, key)
    assert other != thread and "Make a first cut" in e.sent(other, "message") and e.sent(other, "model") == "codex gpt-6-sol"
    e.write(other + ".said", "Done now."); e.write(run, "completed"); wait_for(lambda: job_now(e, key)["status"] == "completed")
    assert [x["answer"] for x in job_now(e, key)["earlier"]] == ["It's cut."]
    # T3 isn't there: the task says so and can be tried again.
    e.write("t3-down", ""); late = json.loads(e.do("job", "start", "Add titles", "--json"))["id"]
    wait_for(lambda: job_now(e, late)["status"] == "failed"); assert "isn't running" in job_now(e, late)["error"]
    os.unlink(e.dir + "/t3-down"); e.do("job", "retry", late); on_it(e, late); assert job_now(e, late)["status"] == "running"
    e.do("job", "remove", key); assert [j["id"] for j in jobs(e)] == [late] and not os.path.exists(f"{e.dir}/.jobs/{key}")
    assert "No such background task" in e.refuse("job", "show", key) and "No such background task" in e.refuse("job", "answer", "../library", "x")


def test_jobs_effort(e):
    """How hard a model thinks is chosen with it, for a background task and for an asset, and stays until another model is."""
    opus = ("--provider", "claudeAgent", "--model", "claude-opus-5-5")
    for words in (("job", "start", "Cut it"), ("task", "start", "Write it")):
        assert "goes with --provider and --model" in e.refuse(*words, "--effort", "xhigh")
        for wrong in ("", "very high", "effort=max", "--json"): e.refuse(*words, *opus, "--effort", wrong)
    assert not jobs(e) and not tasks(e)
    key, thread, run = job(e, "Cut it", *opus, "--effort", "xhigh")
    assert e.sent(thread, "option") == "effort=xhigh" and e.sent(thread, "model") == "claudeAgent claude-opus-5-5" and job_now(e, key)["effort"] == "xhigh"
    assert "Only" in e.refuse("job", "show", key, "--effort", "high")
    # The same after a failure that needs no new thread. Codex calls it something else, and without one it's the model's own again.
    e.write(run, "failed"); wait_for(lambda: job_now(e, key)["status"] == "failed")
    e.do("job", "retry", key); _, again, run = on_it(e, key); assert again == thread and job_now(e, key)["effort"] == "xhigh"
    e.write(thread + ".said", "Cut."); e.write(run, "completed"); wait_for(lambda: job_now(e, key)["status"] == "completed")
    e.do("job", "continue", key, "Shorter", "--provider", "codex", "--model", "gpt-6-sol", "--effort", "high"); _, other, run = on_it(e, key)
    assert other != thread and e.sent(other, "option") == "reasoningEffort=high" and job_now(e, key)["effort"] == "high"
    e.write(run, "failed"); wait_for(lambda: job_now(e, key)["status"] == "failed")
    e.do("job", "retry", key, *opus); _, third, run = on_it(e, key); assert e.sent(third, "option") == "" and "effort" not in job_now(e, key)
    # An asset does the same. A level that the model doesn't have fails with what T3 says, and another try can name a better one.
    task = e.task("start", "Write a line", *opus, "--effort", "extreme")
    assert task["versions"][0]["status"] == "failed" and "has no effort extreme" in task["versions"][0]["error"] and "threadId" not in task
    task = e.task("retry", task["id"], *opus, "--effort", "xhigh")
    assert e.sent(task["threadId"], "option") == "effort=xhigh" and task["effort"] == "xhigh"


def test_jobs_stop(e):
    """Stop ends the agent in T3 as well, because it could change the video. It says so if T3 doesn't confirm it."""
    import t3_server
    e.do("close"); e.window.wait(10); e.window.stdout.close()
    server = t3_server.start(e)
    try:
        key, thread, run = job(e, "Cut it down")
        assert "Stopped." in e.do("job", "stop", key) and server.stops == [thread] and job_now(e, key)["status"] == "failed"
        assert "isn't running" in e.refuse("job", "stop", key)
        # It goes on in its own thread, which knows what it did.
        e.do("job", "retry", key); _, again, run = on_it(e, key)
        assert again == thread and "Don't make anything twice" in e.sent(thread, "message")
        server.fail = True; e.do("job", "stop", key)
        assert server.stops == [thread] * 2 and "didn't confirm" in job_now(e, key)["error"]
        server.fail = False
        # The same from the window, which doesn't wait for T3.
        e.open(); e.do("job", "retry", key); on_it(e, key)
        e.poke("key", "k", "cmd")
        wait_for(lambda: shows(e, "Cut it down, Working")); click_button(e, "Cut it down, Working")
        wait_for(lambda: shows(e, "Stop this task")); click_button(e, "Stop this task")
        wait_for(lambda: len(server.stops) == 3); wait_for(lambda: shows(e, "Try again")); assert job_now(e, key)["error"].startswith("Stopped.")
        # Done: its thread settles like that of an asset.
        click_button(e, "Try again"); wait_for(lambda: job_now(e, key)["status"] == "running"); _, _, run = on_it(e, key)
        assert not server.calls; e.write(run, "completed"); wait_for(lambda: server.calls == [thread], 12)
    finally: server.shutdown(); server.server_close()


def test_jobs_panel(e):
    """All of it in the window: start, see it work, answer, read the report, ask for more. The library has none of it."""
    assert shows(e, "Background tasks"); click_button(e, "Background tasks")
    wait_for(lambda: shows(e, "Start background task")); click_button(e, "Start background task")
    assert not jobs(e), "an empty request started something"
    fill(e, "What should be done in this video?", "Find rain sounds"); e.poke("key", "enter")
    wait_for(lambda: shows(e, "Background tasks, 1 working"), 12); wait_for(lambda: shows(e, "Find rain sounds, Working"))
    key, thread, run = on_it(e, jobs(e)[0]["id"])
    e.write(run, "question"); wait_for(lambda: shows(e, "Background tasks, 1 question"), 12)
    click_button(e, "Find rain sounds, Has a question"); wait_for(lambda: shows(e, "Your answer")); time.sleep(0.3)
    e.poke("text", " --blue"); click_button(e, "Send answer")
    wait_for(lambda: job_now(e, key)["status"] == "running"); assert "--blue" in e.sent(thread, "message")
    _, _, run = on_it(e, key); assert job_now(e, key)["answers"][0]["answer"] == "--blue"
    # Somebody closes the panel. The bar says when it's done, until they look.
    e.poke("key", "k", "cmd"); wait_for(lambda: not shows(e, "‹ Tasks"))
    e.write(thread + ".said", "Four sounds are in Rain."); e.write(run, "completed")
    wait_for(lambda: shows(e, "Background tasks, 1 done"), 12); assert shows(e, "text:Find rain sounds is done. Tasks has its report.")
    e.poke("key", "k", "cmd"); wait_for(lambda: shows(e, "text:Four sounds are in Rain.")); wait_for(lambda: shows(e, "Background tasks"))
    e.do("close"); e.window.wait(10); e.window.stdout.close(); e.open()
    time.sleep(1.5); assert shows(e, "Background tasks"), "a report that somebody has read is news again"
    e.poke("key", "k", "cmd"); wait_for(lambda: shows(e, "Find rain sounds, Done")); click_button(e, "Find rain sounds, Done")
    fill(e, "What should it do next?", "Longer ones"); click_button(e, "Go on with this")
    wait_for(lambda: e.sent(thread, "message").endswith("Longer ones"))
    # The Inspector takes its place, and the library beside it knows nothing about tasks.
    e.poke("key", "i", "cmd"); wait_for(lambda: not shows(e, "‹ Tasks")); e.poke("key", "l", "cmd")
    wait_for(lambda: shows(e, "New asset")); assert not shows(e, "Find rain sounds, Working") and not tasks(e)
    # It fails, and that's plain to see.
    _, _, run = on_it(e, key); e.write(run, "failed"); wait_for(lambda: shows(e, "Background tasks, 1 failed"), 12)


# ── What agents need for larger jobs ─────────────────────────────────────────────────────────

def test_library_commands(e):
    """Folders without the window. Several agents file things at the same moment, and nothing gets lost."""
    for i in range(6): e.sound(f"sounds/bell{i}.wav", 0.2)
    e.do("library", "import", "sounds/bell0.wav", "--folder", "Audio/Bells")
    e.do("library", "folder", "audio/BELLS"); e.do("library", "folder", "Clips")
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        list(pool.map(lambda i: e.do("library", "import", f"sounds/bell{i}.wav", "--folder", f"Audio/Set {i}"), range(1, 6)))
    rows = lambda: {a["src"]: a.get("folder", "") for a in json.loads(e.do("library", "--json"))}
    assert rows() == {"library/bell0.wav": "Audio/Bells", **{f"library/bell{i}.wav": f"Audio/Set {i}" for i in range(1, 6)}}
    t = e.task("start", "A clip", "--output", "clip.png", "--folder", "Clips")
    src = t["versions"][0]["src"]; assert rows()[src] == "Clips"
    e.do("library", "move", src, "Clips/Later"); assert rows()[src] == "Clips/Later"
    e.do("library", "move", t["id"], "/"); assert rows()[src] == ""
    e.do("library", "move", "bell0.wav", "Clips"); assert rows()["library/bell0.wav"] == "Clips"
    assert "no asset" in e.refuse("library", "move", "library/none.png", "Clips")
    e.do("library", "remove-folder", "Audio/Bells"); e.refuse("library", "remove-folder", "Clips"); e.refuse("library", "folder", "../out")
    # The window shows the same.
    click_button(e, "Project library"); wait_for(lambda: shows(e, "▸  Clips")); assert shows(e, "▸  Audio")
    assert "--folder" in e.refuse("library", "list", "--folder", "Clips")


def test_do_edits(e):
    """Several edits are one step, or none of them happens. Edits of a closed project wait for each other."""
    before = e.state()
    said = e.do("do", "copy title --at 5", 'set title "Color=#0000ff" x=20', "track add back --id Under")
    assert "title-2" in said and e.clip("title")["controls"]["Color"] == "#0000ff"
    e.do("undo"); assert e.state()["project"] == before["project"]
    for bad in ("move nobody --at 1", "undo", "move title --at 1 --if x", 'set title "x=1', "add nothing.mp4"):
        assert "stays as it was" in e.refuse("do", "set title opacity=0.2", bad), bad
        assert e.state()["project"] == before["project"] and e.state()["token"] == before["token"], bad
    e.do("redo"); assert e.clip("title-2"), "a refused edit took the redo steps away"
    e.do("undo"); e.do("close"); e.window.wait(10); e.window.stdout.close()
    # The file has the same word for the same timeline.
    assert json.loads(e.do("state", "--json"))["token"] == before["token"]
    with concurrent.futures.ThreadPoolExecutor(5) as pool: list(pool.map(lambda i: e.do("copy", "title", "--at", 10 + 5 * i), range(5)))
    assert sorted(c["start"] for c in e.file()["clips"]) == [0, 10, 15, 20, 25, 30]
    e.refuse("copy", "title", "--at", 60, "--if", before["token"]); assert len(e.file()["clips"]) == 6
    e.open()


def test_replace_command(e):
    """What Replace does in the library: the cut stays, too little media is refused, and a loading asset is reserved."""
    movie(e, "media/old.mp4", seconds=6); movie(e, "media/new.mp4", "green", seconds=6); movie(e, "media/short.mp4", seconds=1)
    e.do("add", "media/old.mp4", "--at", 1, "--from", 2, "--length", 2, "--track", "front"); e.do("set", "old", "x=12", "volume=-4")
    e.do("seek", 3); was = e.clip("old")
    e.do("replace", "old", "media/new.mp4"); assert e.clip("old") == {**was, "src": "media/new.mp4"}
    is_near("the playhead", e.state()["playhead"], 3)
    e.do("replace", "old", "media/new.mp4", "--from", 3.5); assert e.clip("old")["from"] == 3.5
    e.refuse("replace", "old", "media/new.mp4", "--from", 5); e.refuse("replace", "old", "media/short.mp4"); e.refuse("replace", "title", "media/new.mp4")
    task = e.task("start", "Another", "--output", "other.mp4")
    assert "when that's ready" in e.do("replace", "old", task["versions"][0]["src"]) and e.clip("old")["next"] == task["versions"][0]["src"]
    paint(e, task, seconds=5); wait_for(lambda: e.clip("old")["src"] == task["versions"][0]["src"])
    # A placement that's too late for its timeline starts nothing.
    token = e.state()["token"]; e.do("set", "title", "opacity=0.9"); n = len(tasks(e))
    assert "changed since" in e.refuse("task", "start", "Late", "--output", "late.png", "--at", 5, "--if", token) and len(tasks(e)) == n


# ── Tabs ─────────────────────────────────────────────────────────────────────────────────────

def test_tabs_new_task(w):
    """New Task pins the front tab. Its server rejects stale and partial edits, and one undo restores all shots."""
    from pathlib import Path
    launcher = Path(w.caches) / "launcher"
    launcher.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
if args[:2] == ["mcp", "add"]:
    assert args[2:5] == ["--scope", "local", "bloodline"]
    Path("server").write_text(json.dumps(args[args.index("--")+1:]))
elif args[:2] == ["thread", "start"]:
    assert args[args.index("--provider")+1] == "claudeAgent"
    assert args[args.index("--model")+1] == "claude-haiku-5-5"
    assert Path(args[-2]).resolve() == Path.cwd()
    if args[-1].endswith("unavailable"): sys.exit("Model is not advertised")
    Path("sent").write_text(args[-1])
    print(json.dumps(dict(threadId="quick")))
else: assert args[:2] == ["project", "add"]
""")
    launcher.chmod(0o755)
    w.env.update(BLOODLINE_CONFIG=w.caches, BLOODLINE_CLAUDE=str(launcher), BLOODLINE_T3=str(launcher))
    a, b = w.project("first"), w.project("second")
    w.open(a); w.open(b); w.shows(b)
    movie(b, "media/old.mp4"); movie(b, "library/new.mp4", "green")
    for i in range(20):
        b.do("add", "media/old.mp4", "--length", 1, "--at", i, "--id", f"shot{i}")
    assert json.loads(a.do("new-task", "replace shots", "--json"))["threadId"] == "quick"
    home, = (Path(w.caches) / "edits").iterdir()
    server = json.loads((home / "server").read_text())
    assert server[-1] == b.dir
    assert "not advertised" in a.refuse("new-task", "unavailable")
    b.poke("key", "l", "cmd"); click_button(b, "New Task")
    wait_for(lambda: shows(b, "Start task"))
    time.sleep(0.2); b.poke("text", "mute the shots"); b.poke("key", "enter")
    wait_for(lambda: "mute the shots" in (home / "sent").read_text())
    assert not tasks(b)
    w.open(a); w.shows(a)
    with subprocess.Popen(server, env=w.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        def rpc(method, **params):
            print(json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)), file=proc.stdin, flush=True)
            return json.loads(proc.stdout.readline())["result"]
        def read():
            return json.loads(rpc("tools/call", name="timeline", arguments={})["content"][0]["text"])
        def apply(token, edits):
            return rpc("tools/call", name="apply", arguments=dict(token=token, edits=edits))
        assert rpc("initialize")["serverInfo"]["name"] == "bloodline"
        assert [t["name"] for t in rpc("tools/list")["tools"]] == ["timeline", "apply", "check", "levels"]
        def report(name, bad=False):
            result = rpc("tools/call", name=name, arguments={})
            assert result["isError"] == bad, result
            return result["content"][0]["text"]
        assert "All is well" in report("check")
        assert "LUFS" in report("levels") == b.do("levels")
        assert rpc("tools/call", name="levels", arguments={"project": a.dir})["isError"]
        movie(b, "media/short.mp4", seconds=0.5)
        os.replace(b.dir + "/media/short.mp4", b.dir + "/media/old.mp4")
        wait_for(lambda: b.ask("check")[0] != 0)
        assert "shot19 (media/old.mp4): source ends 0.5 s early" in report("check", True)
        b.write("clips/title.blood", "namespace title\npub fn")
        assert "clips/title.blood" in report("check", True)
        b.write("clips/title.blood", SCRIPT)
        os.remove(b.dir + "/media/old.mp4")
        wait_for(lambda: "There's no file media/old.mp4" in b.ask("check")[1])
        assert "There's no file media/old.mp4" in report("check", True)
        movie(b, "media/old.mp4")
        wait_for(lambda: b.ask("check")[0] == 0)
        token = read()["token"]
        edits = [dict(ids=[f"shot{i}" for i in range(20)], field="src", value="library/new.mp4")]
        b.do("set", "shot1", "volume=-5")
        before = b.state()["project"]
        assert apply(token, edits)["isError"]
        token = read()["token"]
        assert apply(token, edits + [dict(ids=["shot0"], field="opacity", value="2")])["isError"]
        assert apply(token, [dict(ids=["shot0"], field="src", value="media/../outside.mp4")])["isError"]
        assert b.state()["project"] == before
        edits.append(dict(ids=["shot2"], field="opacity", value="0.5"))
        assert apply(token, edits + [dict(ids=["shot3"], field="pitch", value="25")])["isError"]
        edits.append(dict(ids=["shot3"], field="pitch", value="0.5"))
        result = apply(token, edits)
        assert not result["isError"], result
        assert sum(c["src"] == "library/new.mp4" for c in b.state()["project"]["clips"]) == 20
        assert b.clip("shot3")["effects"][0]["set"]["semitones"] == 0.5
        assert b.clip("shot1")["volume"] == -5 and b.clip("shot2")["opacity"] == 0.5
        b.do("undo"); assert b.state()["project"] == before
        assert w.front() == a.dir and len(a.state()["project"]["clips"]) == 1
        b.do("close"); wait_for(lambda: b.dir not in w.order())
        assert apply(token, edits)["isError"]
        for name in ("check", "levels"):
            assert "Keep the project open" in report(name, True)
        proc.stdin.close()


def test_tabs_apart(w):
    """Each tab is a video of its own. Agents work in one while somebody looks at another."""
    a, b = w.project("a"), w.project("b", "0x00ff00")
    w.open(a); a.do("seek", 1); a.do("move", "title", "--at", 1)
    assert "new tab" in w.open(b)
    w.shows(b)
    assert w.order() == [a.dir, b.dir] and b.state()["front"] and not a.state()["front"]
    assert "in a tab behind" in a.do("state")
    a.do("move", "title", "--at", 2); b.do("trim", "title", "--length", 3); b.do("seek", 0.5)
    is_near("a", a.clip("title")["start"], 2); is_near("b", b.clip("title")["start"], 0); is_near("b", b.clip("title")["length"], 3)
    is_near("playhead of a", a.state()["playhead"], 1); is_near("playhead of b", b.state()["playhead"], 0.5)
    wait_for(lambda: a.file()["clips"][0]["start"] == 2)
    a.do("undo"); is_near("undone", a.clip("title")["start"], 1); is_near("b's change", b.clip("title")["length"], 3)
    # What needs its scripts.
    assert alike(pixel(a.still(2), 300, 200), (255, 0, 0)) and alike(pixel(b.still(2), 300, 200), (0, 255, 0))
    a.do("set", "title", "Color=#0000ff"); assert alike(pixel(a.still(2), 300, 200), (0, 0, 255))
    a.write("clips/title.blood", "namespace title\npub fn draw(mut p: bl.Pen) { p.bax() }\n")
    assert "title.blood" in a.refuse("check"); b.do("check")
    for words in (["play"], ["shot"]): assert "in a tab behind" in a.refuse(*words)
    assert w.front() == b.dir and not a.state()["playing"]

def test_tabs_switch(w):
    """By click and by key, and the picture is that of the tab. The window closes with the last one."""
    a, b, c = w.project("a"), w.project("b", "0x00ff00"), w.project("c", "0x0000ff")
    for e in (a, b, c): w.open(e)
    w.shows(c)
    name = lambda e: os.path.basename(e.dir)
    def looks(e, color):
        w.shows(e)
        wait_for(lambda: alike(pixel(e.shot(), 1440, 654), color))
    looks(c, (0, 0, 255))
    monitor(c, 100, 25)
    w.click(c, "Tab " + name(a)); looks(a, (255, 0, 0))
    a.where("Playback volume 25%")
    a.poke("key", "tab", "ctrl"); looks(b, (0, 255, 0))
    b.poke("key", "3", "cmd"); looks(c, (0, 0, 255))
    c.poke("key", "tab", "ctrl"); w.shows(a)
    a.poke("key", "[", "cmd", "shift"); w.shows(c)
    c.poke("key", "]", "cmd", "shift"); w.shows(a)
    # Somebody who plays one tab doesn't hear it in the next.
    a.do("play"); a.poke("key", "2", "cmd"); w.shows(b); assert not a.state()["playing"] and not b.state()["playing"]
    b.do("move", "title", "--at", 0.5)
    w.click(b, "Close " + name(a)); wait_for(lambda: w.order() == [b.dir, c.dir]); assert w.front() == b.dir
    assert "isn't open" in a.refuse("seek", 1)
    b.poke("key", "w", "cmd"); w.shows(c); assert w.order() == [c.dir]
    assert b.file()["clips"][0]["start"] == 0.5
    c.do("close"); w.window.wait(10); assert w.window.returncode == 0
    assert w.tabs() == []

def test_tabs_preview(w):
    """What's watched in one tab ends when somebody goes to another."""
    a, b = w.project("a"), w.project("b", "0x00ff00"); movie(a, "library/walk.mp4")
    w.open(b); w.open(a); w.shows(a)
    open_library(a, "Play library/walk.mp4"); click_button(a, "Play library/walk.mp4"); wait_for(lambda: preview(a)["at"] > 0)
    w.click(a, "Tab " + os.path.basename(b.dir)); w.shows(b); wait_for(lambda: alike(middle(b), (0, 255, 0))); assert preview(a) is None and preview(b) is None
    b.poke("key", "tab", "ctrl"); w.shows(a); wait_for(lambda: alike(middle(a), (255, 0, 0)))


def test_tabs_open(w):
    """A project is in one tab at most. Agents open theirs behind."""
    a, b, c = w.project("a"), w.project("b"), w.project("c")
    assert "No window" in a.do("open", b.dir, "--background")
    w.open(a)
    assert w.order() == [b.dir, a.dir] and w.front() == a.dir, "a tab from before is missing"
    assert "behind" in w.open(c, "--background"); assert w.front() == a.dir and len(w.tabs()) == 3
    assert "open in its tab" in w.open(b); w.shows(b); assert len(w.tabs()) == 3
    b.refuse("open", "/nowhere")
    b.do("close"); w.shows(a) if w.front() == a.dir else w.shows(c)
    # A window of its own is still possible, and then the project isn't in a tab as well.
    b.open()
    try: assert "open already" in a.refuse("open", b.dir); assert len(w.tabs()) == 2
    finally: b.do("close"); b.window.wait(10); b.window.stdout.close()

def test_tabs_return(w):
    """The tabs are there again after a crash, in their order."""
    a, b, c, d = (w.project(x) for x in "abcd")
    for e in (a, b, c, d): w.open(e)
    b.do("move", "title", "--at", 1); wait_for(lambda: b.file()["clips"][0]["start"] == 1)
    w.window.kill(); w.window.wait(); w.window.stdout.close()
    shutil.rmtree(d.dir)
    w.open(b)
    assert w.order() == [a.dir, b.dir, c.dir] and w.front() == b.dir
    assert len(w.hosts()) == 1, "tabs that nobody needs are awake"
    is_near("start", b.clip("title")["start"], 1); a.do("check")

def test_tabs_terminal(w):
    """Each tab has a shell of its own, which goes on while others are in front."""
    a, b = w.project("a"), w.project("b")
    w.open(a); w.open(b); w.shows(b)
    b.poke("key", "j", "cmd"); b.where("Terminal input")
    b.poke("text", "pwd > here; echo $$ > shell"); b.poke("key", "enter"); b.wait_for("here", b.dir)
    b.poke("text", "sleep 0.7; yes 0123456789 | head -20000; pwd > later"); b.poke("key", "enter")
    # The keys for tabs work in there too.
    b.poke("key", "1", "cmd"); w.shows(a)
    a.refuse("where", "Terminal input")
    a.poke("key", "right"); is_near("a key for the timeline", a.state()["playhead"], 1 / 30, 0.001)
    a.poke("key", "j", "cmd"); a.poke("text", "pwd > here"); a.poke("key", "enter"); a.wait_for("here", a.dir)
    b.wait_for("later", b.dir)
    a.poke("key", "tab", "ctrl"); w.shows(b)
    b.poke("text", "pwd > again"); b.poke("key", "enter"); b.wait_for("again", b.dir)
    b.do("close"); w.shows(a)
    def gone():
        try: os.kill(int(b.read("shell")), 0)
        except ProcessLookupError: return True
    wait_for(gone)
    a.poke("text", "pwd > still"); a.poke("key", "enter"); a.wait_for("still", a.dir)

def test_tabs_shots(w):
    """Edited media, in queue order, with one undo and no change in the source tab."""
    a, b = w.project("cuts"), w.project("assembly")
    w.open(a)
    os.makedirs(a.dir + "/media", exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=640x360:d=4", "-f", "lavfi", "-i", "sine=d=4", "-c:v", "libx264", "-c:a", "aac", a.dir+"/media/game.mp4"], check=True)
    a.do("add", "media/game.mp4", "--id", "game", "--at", 0, "--length", 1, "--from", 1, "--track", "front")
    a.do("set", "game", "volume=-6", "scale=0.6", "x=12", "speed=1.2")
    a.do("add", "media/game.mp4", "--id", "end", "--at", 2, "--length", 1, "--from", 2)
    a.do("set", "end", "muted=yes")
    before=a.state()["project"]
    a.poke("key", "l", "cmd")
    for name in ["end", "game"]:
        a.do("select", name)
        w.click(a, "Queue shot")
    w.open(b); w.shows(b)
    b.do("seek", 1)
    b.poke("key", "l", "cmd")
    w.click(b, "Paste 2 in a row")
    wait_for(lambda: b.clip("game"))
    for i, name in enumerate(["end", "game"]):
        c=b.clip(name)
        assert c["start"]==1+i and c["track"]==b.clip("end")["track"]
        for key, value in a.clip(name).items():
            if key not in ("src", "start", "track"): assert c[key]==value, (key, c)
    assert b.clip("end")["src"]==b.clip("game")["src"]
    b.do("check")
    b.do("undo"); assert not b.clip("game") and not b.clip("end")
    b.do("redo"); assert b.clip("game") and b.clip("end")
    assert a.state()["project"]==before

def test_tabs_global_ready(w):
    """A loose script shares by explicit opt-in, pins locally and survives owner changes."""
    w.env["BLOODLINE_CONFIG"] = w.caches
    a, b = w.project("original"), w.project("another")
    a.write("library/card.blood", SCRIPT.replace("0xff0000", "0x0000ff"))
    b.write("library/card.blood", SCRIPT)
    w.open(a)
    a.poke("key", "l", "cmd")
    wait_for(lambda: a.ask("where", "Make global")[0] == 0)
    w.click(a, "Make global")
    wait_for(lambda: a.ask("where", "Make global")[0] != 0)
    w.open(b); w.shows(b)
    a.do("close")
    b.poke("key", "l", "cmd")
    w.click(b, "Global")
    wait_for(lambda: b.ask("where", "Add at playhead")[0] == 0)
    assert b.ask("where", "Move")[0] and b.ask("where", "Edit asset")[0]
    w.click(b, "Play global card.blood")
    wait_for(lambda: preview(b) and preview(b)["ready"])
    assert not b.clip("card")
    b.poke("key", "escape")
    w.click(b, "Add at playhead")
    wait_for(lambda: b.clip("card"))
    assert b.clip("card")["src"].startswith("library/.global/")
    assert b.read("library/card.blood") == SCRIPT
    a.write("library/card.blood", SCRIPT)
    b.do("check")
    assert alike(pixel(b.still(1), 300, 200), (0, 0, 255))

def test_tabs_global(w):
    """Share a running task, switch tabs, place, undo and resume after a restart."""
    w.env["BLOODLINE_CONFIG"] = w.caches
    a, b = w.project("owner"), w.project("receiver")
    w.open(a)
    t = a.task("start", "Blue reaction", "--output", "reaction.mp4", "--at", 0, "--length", 2)
    before = a.state()["project"]
    a.poke("key", "l", "cmd")
    wait_for(lambda: a.ask("where", "Make global")[0] == 0)
    w.click(a, "Make global")
    wait_for(lambda: a.ask("where", "Make global")[0] != 0)
    w.open(b); w.shows(b)
    b.poke("key", "l", "cmd")
    w.click(b, "Global")
    wait_for(lambda: b.ask("where", "Add at playhead")[0] == 0)
    w.click(b, "Add at playhead")
    wait_for(lambda: b.clip("reaction"))
    src = b.clip("reaction")["src"]
    assert src.startswith("library/.global/") and b.state()["loading"] == [src]
    b.do("undo"); assert not b.clip("reaction")
    b.do("redo"); assert b.clip("reaction")["src"] == src
    b.do("save")
    w.window.kill(); w.window.wait(); w.window.stdout.close()
    w.open(b); w.shows(b)
    assert b.state()["loading"] == [src]
    b.poke("key", "l", "cmd")
    w.click(b, "Global")
    paint(a, t, "blue", "640x360", 5)
    wait_for(lambda: not b.state()["loading"], 12)
    assert alike(pixel(b.still(1), 300, 200), (0, 0, 255))
    assert a.state()["project"] == before and not tasks(b)
    assert tasks(a)[0]["id"] == t["id"]
    w.click(b, "Add at playhead")
    wait_for(lambda: b.clip("reaction-2"))
    assert b.clip("reaction-2")["src"] == src

def test_tabs_global_question(w):
    """What an asset of another project asks can be read here, and one press leads to where it's answered."""
    w.env["BLOODLINE_CONFIG"] = w.caches
    a, b = w.project("asks"), w.project("waits")
    w.open(a); t = a.task("start", "Draw a boat", "--output", "card.png")
    a.poke("key", "l", "cmd"); wait_for(lambda: shows(a, "Make global")); w.click(a, "Make global"); wait_for(lambda: not shows(a, "Make global"))
    w.open(b); w.shows(b); b.do("seek", 0); b.poke("key", "l", "cmd"); w.click(b, "Global")
    wait_for(lambda: shows(b, "Add at playhead")); w.click(b, "Add at playhead"); wait_for(lambda: b.clip("card"))
    b.do("set", "card", "length=4"); a.write(t["versions"][0]["runId"], "question")
    wait_for(lambda: shows(b, "Answer"), 12); w.click(b, "Answer")
    there = "Open it in " + os.path.basename(a.dir); wait_for(lambda: shows(b, there))
    # Nothing here pretends that it could be done here.
    for x in ("Send answer", "Your answer", "Stop this task", "What should be different?"): assert not shows(b, x), x
    w.click(b, there); w.shows(a); wait_for(lambda: shows(a, "Your answer")); time.sleep(0.3)
    a.poke("text", "Blue"); w.click(a, "Send answer")
    wait_for(lambda: tasks(a)[0]["versions"][0]["status"] == "running"); assert "Blue" in a.sent(t["threadId"], "message")
    # It fails. The block has no retry of its own, and the way there is the same.
    a.write(tasks(a)[0]["versions"][0]["runId"], "failed"); w.open(b); w.shows(b)
    wait_for(lambda: "original project" in b.do("state"), 12); wait_for(lambda: shows(b, there)); assert not shows(b, "Retry") and not shows(b, "Try again")
    w.click(b, there); w.shows(a); wait_for(lambda: shows(a, "Try again")); w.click(a, "Try again")
    wait_for(lambda: tasks(a)[0]["versions"][0]["status"] == "running")
    paint(a, tasks(a)[0]); w.open(b); w.shows(b); wait_for(lambda: not b.state()["loading"], 12)
    assert alike(pixel(b.still(1), 300, 200), (0, 255, 255))


def test_tabs_loading(w):
    """Whoever works in one tab sees how the assets of the others are doing."""
    a, b = w.project("a"), w.project("b")
    w.open(a); w.open(b); w.shows(b)
    one = json.loads(a.do("task", "start", "A gasp", "--output", "gasp.mp4", "--at", 1, "--length", 2, "--track", "front", "--id", "gasp", "--json"))
    two = json.loads(a.do("task", "start", "Rain", "--output", "rain.mp4", "--json"))
    wait_for(lambda: w.tab(a)["loading"] == 2, 8)
    assert w.tab(b)["loading"] == 0
    b.where("Tab " + os.path.basename(a.dir) + ", 2 loading")
    for t in (one, two): wait_for(lambda: json.loads(a.do("task", "show", t["id"], "--json"))["versions"][0]["status"] == "running", 8)
    for t in (one, two): paint(a, json.loads(a.do("task", "show", t["id"], "--json")), "yellow", "640x360", 3)
    wait_for(lambda: w.tab(a)["ready"], 10)
    b.where("Tab " + os.path.basename(a.dir) + ", ready")
    assert alike(pixel(a.still(2), 300, 200), (255, 255, 0))
    # A new version takes its place there while nobody looks.
    v = json.loads(a.do("task", "iterate", one["id"], "Bluer", "--swap", "--json"))["versions"][-1]
    wait_for(lambda: json.loads(a.do("task", "show", one["id"], "--json"))["versions"][-1]["status"] == "running", 8)
    paint(a, json.loads(a.do("task", "show", one["id"], "--json")), "blue", "640x360", 3)
    wait_for(lambda: a.clip("gasp")["src"] == v["src"], 10)
    wait_for(lambda: w.tab(a)["ready"], 10)
    w.open(a); w.shows(a); wait_for(lambda: not w.tab(a)["ready"])
    a.write("t3-down", "")
    b.do("open", b.dir); w.shows(b)
    a.do("task", "start", "Thunder", "--output", "thunder.mp4", "--at", 5, "--id", "thunder")
    wait_for(lambda: w.tab(a)["failed"] == 1, 8)

def test_tabs_duplicate(w):
    """A copy of a project goes its own way, and gets what was still being made for the first one."""
    a = w.project("a"); w.open(a)
    done = a.task("start", "A cat", "--output", "cat.mp4"); paint(a, done, "yellow", "640x360", 2)
    wait_for(lambda: json.loads(a.do("task", "show", done["id"], "--json"))["versions"][0]["status"] == "completed")
    a.do("add", done["versions"][0]["src"], "--at", 5, "--id", "cat")
    late = json.loads(a.do("task", "start", "A gasp", "--output", "gasp.mp4", "--at", 8, "--length", 1, "--id", "gasp", "--json"))
    lost = json.loads(a.do("task", "start", "A dog", "--output", "dog.mp4", "--json"))
    os.makedirs(a.dir + "/.git"); a.write(os.path.basename(a.dir) + ".mp4", "")
    began = time.monotonic()
    w.click(a, "Duplicate this project into a new tab"); wait_for(lambda: len(w.tabs()) == 2)
    assert time.monotonic() - began < 2
    b = Editor("x", opened=False, env=w.env); shutil.rmtree(b.dir); b.dir = a.dir + "-2"; w.all.append(b)
    w.shows(b)
    assert not os.path.exists(b.dir + "/.git") and not os.path.exists(f"{b.dir}/{os.path.basename(a.dir)}.mp4")
    a.do("remove", "title"); b.do("move", "title", "--at", 0.5)
    assert b.clip("title") and not a.clip("title")
    assert alike(pixel(b.still(6), 300, 200), (255, 255, 0))
    assert b.state()["placeholders"][0]["src"] == late["versions"][0]["src"], b.state()["placeholders"]
    for t in (late, lost): wait_for(lambda: json.loads(a.do("task", "show", t["id"], "--json"))["versions"][0]["status"] == "running", 8)
    paint(a, json.loads(a.do("task", "show", late["id"], "--json")), "blue", "640x360", 2)
    wait_for(lambda: not b.state()["placeholders"], 10); assert alike(pixel(b.still(8.5), 300, 200), (0, 0, 255))
    # One that fails there fails here too, and can be tried again.
    a.write(json.loads(a.do("task", "show", lost["id"], "--json"))["versions"][0]["runId"], "completed")
    wait_for(lambda: json.loads(b.do("task", "show", lost["id"], "--json"))["versions"][0]["status"] == "failed", 8)
    # Another version of what was copied doesn't touch the first project.
    b.do("task", "iterate", done["id"], "Two cats")
    wait_for(lambda: json.loads(b.do("task", "show", done["id"], "--json"))["versions"][-1]["status"] == "running", 8)
    mine, theirs = (json.loads(e.do("task", "show", done["id"], "--json")) for e in (b, a))
    assert len(mine["versions"]) == 2 and len(theirs["versions"]) == 1 and mine["threadId"] != theirs["threadId"]
    # And for agents.
    c = a.dir + "-third"
    try:
        assert "Copied" in a.do("create", c, "--from", a.dir); assert json.loads(a.do("state", "--json", "--project", c))["project"]["clips"]
        # The tasks know their folder by its real name, however it was given.
        shutil.rmtree(c); c = a.dir + "-fourth"; link = w.caches + "/link"; os.symlink(os.path.dirname(a.dir), link)
        a.do("create", f"{link}/{os.path.basename(c)}/", "--from", a.dir)
        assert json.loads(a.do("task", "show", late["id"], "--json", "--project", c))["versions"][0]["status"] == "completed"
        a.do("task", "iterate", done["id"], "Three cats", "--project", c)
        a.refuse("create", c, "--from", a.dir); a.refuse("create", a.dir + "/inside", "--from", a.dir); a.refuse("create", c + "x", "--from", "/tmp")
    finally: shutil.rmtree(c, ignore_errors=True)

def test_tabs_many_videos(w):
    """Tabs share the room for open videos. Each has 19 of its own, and all of them can be checked, seen, played and exported."""
    all = [w.project(name) for name in ("one", "two", "three")]
    for e in all: w.open(e); footage(e, 19)
    for e in all: assert "All is well" in e.do("check")
    a, b, c = all
    # From behind, while the one in front plays.
    c.do("seek", 0); c.do("play")
    for i in (0, 18, 9): assert alike(pixel(a.still(i * 0.5 + 0.2), 300, 180), shade(i)) and alike(pixel(b.still(i * 0.5 + 0.2), 300, 180), shade(i)), i
    c.do("pause"); a.do("export", "a.mp4"); is_near("the movie", float(probe(a.dir + "/a.mp4")["format"]["duration"]), 9.5, 0.1)
    for e in all * 2: w.open(e); w.shows(e); e.do("seek", 8.7); assert alike(pixel(e.still(8.7), 300, 180), shade(17)); assert "All is well" in e.do("check")
    # One picture that needs all the room there is, while others have some of it.
    d = w.project("four"); w.open(d); footage(d, 32, stacked=True); w.open(a); a.do("seek", 1); assert "All is well" in d.do("check")
    path = d.still(0.2); assert alike(pixel(path, int(320 + 3.5 * 70), int(180 + 45)), shade(31)); a.do("seek", 4.2)
    assert alike(pixel(a.still(4.2), 300, 180), shade(8)) and "All is well" in a.do("check")


def test_tabs_rest(w):
    """Many tabs don't need many compilers. One that rested is there again at once."""
    all = [w.project(f"p{i}", c) for i, c in enumerate(("0xff0000", "0x00ff00", "0x0000ff", "0xffff00", "0x00ffff", "0xff00ff", "0xffffff"))]
    for e in all: w.open(e); e.do("check")
    wait_for(lambda: len(w.hosts()) <= 4, 10)
    slow = 0
    for e, color in zip(all, ((255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255), (255, 255, 255))):
        began = time.monotonic(); w.open(e); w.shows(e); slow = max(slow, time.monotonic() - began)
        assert alike(pixel(e.still(1), 300, 200), color)
        e.do("move", "title", "--at", 1); e.do("undo"); is_near("undone", e.clip("title")["start"], 0)
    assert slow < 1.5, f"switching took {slow:.2f} s"
    wait_for(lambda: len(w.hosts()) <= 4, 10)
    w.reload = slow * 1000


def test_tabs_jobs(w):
    """Tasks belong to one project. Its tab says how they are, wherever somebody is, and a duplicate has none of them."""
    a, b = w.project("a"), w.project("b")
    w.open(a); w.open(b); w.shows(b)
    name = os.path.basename(a.dir)
    key, thread, run = job(a, "Tidy the library")
    wait_for(lambda: w.tab(a)["tasks"] == 1); b.where(f"Tab {name}, 1 task"); assert w.tab(b)["tasks"] == 0 and not jobs(b) and shows(b, "Background tasks")
    assert "1 background task working" in b.do("tabs") and "No such background task" in b.refuse("job", "show", key)
    a.write(run, "question"); wait_for(lambda: w.tab(a)["tasks_asking"] == 1, 12); b.where(f"Tab {name}, 1 question")
    a.do("job", "answer", key, "Red"); _, _, run = on_it(a, key); a.write(run, "completed")
    wait_for(lambda: w.tab(a)["tasks_done"] == 1, 12); b.where(f"Tab {name}, task done"); assert w.front() == b.dir
    w.click(b, f"Tab {name}, task done"); w.shows(a); assert shows(a, "Background tasks, 1 done")
    a.poke("key", "k", "cmd"); wait_for(lambda: w.tab(a)["tasks_done"] == 0)
    copy = a.dir + "-copy"; a.do("create", copy, "--from", a.dir)
    try: assert not os.path.exists(copy + "/.jobs") and "No background tasks" in a.do("--project", copy, "job", "list")
    finally: shutil.rmtree(copy)


def test_tabs_job_clips(w):
    """The whole of a larger job: a folder with three clips, each an asset of its own, then a new video with them in a row."""
    a = w.project("game"); w.open(a); w.shows(a)
    key, thread, run = job(a, "Find three xQc clips, put them in a folder, and spread them out in a new video")
    before = a.state()
    agent(a, "library", "folder", "Clips/xQc")
    clips = [json.loads(agent(a, "task", "start", f"xQc clip {i}", "--output", f"xqc-{i}.mp4", "--label", f"xQc {i}", "--folder", "Clips/xQc", "--json")) for i in range(3)]
    assert len({c["id"] for c in clips}) == 3
    # One of them gets its place while somebody watches.
    agent(a, "add", clips[0]["versions"][0]["src"], "--at", 5, "--length", 2, "--id", "first", "--if", json.loads(agent(a, "state", "--json"))["token"])
    assert a.state()["loading"] == [clips[0]["versions"][0]["src"]] and a.state()["playhead"] == before["playhead"]
    for i, c in enumerate(clips):
        wait_for(lambda: json.loads(agent(a, "task", "show", c["id"], "--json"))["versions"][0]["status"] == "running")
        paint(a, json.loads(agent(a, "task", "show", c["id"], "--json")), "blue", "640x360", 2 + i)
    agent(a, "task", "wait", *(c["id"] for c in clips))
    rows = json.loads(agent(a, "library", "--json")); assert [r["folder"] for r in rows] == ["Clips/xQc"] * 3 and {r["status"] for r in rows} == {"ready"}
    new = Editor("reel", opened=False, env=w.env); w.all.append(new)
    agent(new, "open", new.dir, "--background"); wait_for(lambda: len(w.tabs()) == 2)
    assert w.front() == a.dir
    edits, at = ["remove title"], 0
    for i, c in enumerate(clips): edits.append(f'add "{a.dir}/{c["versions"][0]["src"]}" --at {at} --id clip{i}'); at += 2 + i
    agent(new, "do", *edits)
    made = new.state()["project"]["clips"]
    assert [c["id"] for c in made] == ["clip0", "clip1", "clip2"] and len({c["src"] for c in made}) == 3 and [round(c["start"]) for c in made] == [0, 2, 5]
    new.do("check"); assert w.front() == a.dir and a.state()["selected"] == before["selected"]
    # One step back for all of it.
    new.do("undo"); assert [c["id"] for c in new.state()["project"]["clips"]] == ["title"]
    a.write(thread + ".said", "Three clips are in Clips/xQc, and reel has them in a row."); a.write(run, "completed")
    wait_for(lambda: job_now(a, key)["status"] == "completed")


def test_tabs_copy_to(w):
    """Cuts go to another project in one step, with their files, whether it's open or not."""
    a, b = w.project("cuts"), w.project("reel")
    movie(a, "media/game.mp4", seconds=4)
    a.do("add", "media/game.mp4", "--id", "game", "--at", 5, "--length", 1, "--from", 1); a.do("set", "game", "volume=-6", "scale=0.6")
    a.do("add", "media/game.mp4", "--id", "end", "--at", 7, "--length", 1, "--from", 2)
    w.open(a); w.open(b, "--background"); before = a.state()["project"]; there = b.state()
    assert "new track" in a.do("copy", "end", "game", "--to", b.dir, "--at", 6)
    assert [round(b.clip(x)["start"]) for x in ("end", "game")] == [6, 7] and b.clip("game")["volume"] == -6 and b.clip("end")["track"] == b.clip("game")["track"]
    assert b.clip("end")["src"] == b.clip("game")["src"] and b.clip("game")["src"].startswith("media/") and a.state()["project"] == before and w.front() == a.dir
    b.do("check"); b.do("undo"); assert b.state()["project"] == there["project"]
    b.do("close"); wait_for(lambda: len(w.tabs()) == 1)
    a.do("copy", "title", "game", "--to", b.dir, "--at", 10); assert len(b.file()["clips"]) == 3
    assert "no clip called" in a.refuse("copy", "nobody", "--to", b.dir) and "Leave out --to" in a.refuse("copy", "game", "--to", a.dir)


def check_workers():
    """Keep this path free of editor, app and window launches."""
    with tempfile.TemporaryDirectory(prefix="workers-", dir="/tmp") as work:
        target = work + "/workers"
        frameworks = ["IOSurface", "AppKit", "AVFoundation", "CoreMedia", "CoreGraphics", "ImageIO"]
        subprocess.run(["clang", "-fobjc-arc", "-fblocks", ROOT + "/tests/check_workers.m",
                        *(arg for name in frameworks for arg in ("-framework", name)), "-o", target], check=True)
        sound = work + "/tone.m4a"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=440:duration=1", "-c:a", "aac", sound], check=True)
        subprocess.run([target, sound, work + "/socket"], check=True, timeout=35)


def run(name, test):
    began = time.time(); e = None
    try:
        e = Tabs(name) if name.startswith("test_tabs") else Editor(name[5:], size=(960, 540) if name == "slow_film" else (640, 360)); test(e); said = None
    except Exception as x: said = "".join(traceback.format_exception(type(x), x, x.__traceback__)[-3:]) if not isinstance(x, AssertionError) else f"{x}  (line {traceback.extract_tb(x.__traceback__)[-1].lineno})"
    try:
        if e: e.close()
    except Exception as x: said = said or str(x)
    return name[5:], said, time.time() - began, getattr(e, "reload", None)

if __name__ == "__main__":
    if sys.argv[1:] == ["check_workers"]:
        check_workers()
        sys.exit(0)
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and (len(sys.argv) < 2 or any(w in n for w in sys.argv[1:]))]
    if "slow_meter" in sys.argv[1:]: tests = [("slow_meter", slow_meter)]
    if "slow_film" in sys.argv[1:]: tests = [("slow_film", slow_film)]
    # Those with a stopwatch go first and alone, so that nothing else is in their way.
    first = [t for t in tests if t[0] in ("test_reload", "test_reload_each")]
    bad = 0; began = time.time()
    def tell(r):
        global bad
        name, said, took, reload = r
        print(f"{'FAIL' if said else 'ok  '} {name}  {took:.1f} s{f', {reload:.0f} ms' if reload else ''}{chr(10) + '     ' + said if said else ''}", flush=True); bad += bool(said)
    for t in first: tell(run(*t))
    with concurrent.futures.ThreadPoolExecutor(5) as pool:
        for r in concurrent.futures.as_completed([pool.submit(run, *t) for t in tests if t not in first]): tell(r.result())
    print(f"{len(tests) - bad} of {len(tests)} passed in {time.time() - began:.0f} s"); sys.exit(bad > 0)
