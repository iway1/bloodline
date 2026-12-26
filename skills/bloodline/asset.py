#!/usr/bin/env python3
"""Produce one Bloodline task output. Only reaction and narrate use paid fal credits."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from urllib.parse import urlsplit
from urllib.request import Request, build_opener, HTTPRedirectHandler, urlopen

QUEUE = "https://queue.fal.run/"
VIDEO = "bytedance/seedance-2.5/text-to-video"
VOICE = "fal-ai/elevenlabs/tts/turbo-v2.5"


def capture(args, dest):
    game = Path(os.environ.get("BLOODLINE_GAME", Path.home() / ".t3/projects/slappy-hand-game")).expanduser().resolve()
    if not (game / "tools/capture.ts").is_file():
        raise ValueError("Set BLOODLINE_GAME to a Vibe Party checkout with ./slop capture.")
    if not args.game.replace("-", "_").isidentifier() or args.game == "stop":
        raise ValueError("Supply one game name.")
    if not args.moment[:1].isdigit():
        raise ValueError("Use a tick or range such as 300 or 300..600.")
    cmd = ["./slop", "capture", args.game, args.moment, "--seed", str(args.seed)]
    for option in ("size", "seat"):
        value = getattr(args, option)
        if value is not None:
            cmd.extend(["--" + option, str(value)])
    for option in ("clean", "phone", "final"):
        if getattr(args, option):
            cmd.append("--" + option)
    result = subprocess.run(cmd, cwd=game, check=True, stdout=subprocess.PIPE, text=True)
    for line in result.stdout.splitlines():
        source = Path(line)
        if (source.parent == game / "build/captures" and source.suffix == args.output.suffix
                and source.is_file() and not source.is_symlink()):
            with source.open("rb") as stream:
                shutil.copyfileobj(stream, dest)
            return
    raise ValueError("Capture did not report the expected file in build/captures.")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def fal_key():
    key = os.environ.get("FAL_KEY", "").strip()
    if not key:
        folder = Path(os.environ.get("BLOODLINE_CONFIG", Path.home() / ".bloodline"))
        helper = folder / "fal-key"
        if helper.is_absolute() and helper.is_file():
            key = subprocess.check_output([str(helper)], text=True).strip()
    if not key or any(c.isspace() for c in key):
        raise ValueError("Set FAL_KEY or install a private ~/.bloodline/fal-key executable.")
    return key


def generate(args, dest):
    if args.command == "reaction":
        model, field = VIDEO, "video"
        payload = dict(prompt=args.prompt, duration=str(args.seconds), aspect_ratio=args.aspect,
                       draft=True, generate_audio=args.audio)
    else:
        model, field = VOICE, "audio"
        payload = dict(text=args.text, voice=args.voice)
    client = build_opener(NoRedirect())
    key = fal_key()

    def call(url, data=None):
        if not url.startswith(QUEUE):
            raise ValueError("Unexpected fal queue URL.")
        request = Request(url, data, {"Authorization": "Key " + key, "Content-Type": "application/json"})
        with client.open(request, timeout=60) as response:
            return json.load(response)

    job = call(QUEUE + model, json.dumps(payload).encode())
    print("fal request", job["request_id"], flush=True)
    deadline = time.monotonic() + 1800
    while True:
        status = call(job["status_url"])["status"]
        if status == "COMPLETED":
            break
        if status not in ("IN_QUEUE", "IN_PROGRESS") or time.monotonic() >= deadline:
            raise ValueError("Check the existing fal request before retrying. Status: " + status)
        time.sleep(2)
    result = call(job["response_url"])
    if result.get("draft_id"):
        print("Seedance draft", result["draft_id"])
    url = result[field]["url"]
    if urlsplit(url).scheme != "https":
        raise ValueError("Expected an HTTPS media URL.")
    # No queue credentials on file downloads.
    with urlopen(url, timeout=180) as media:
        shutil.copyfileobj(media, dest)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    game = commands.add_parser("capture", help="Vibe Party PNG or MP4 with game audio")
    game.add_argument("game")
    game.add_argument("moment", help="tick or range at 60 Hz, e.g. 300, 300..600 or 300..")
    game.add_argument("--seed", type=int, default=1)
    game.add_argument("--seat", type=int, choices=range(4))
    size = game.add_mutually_exclusive_group()
    size.add_argument("--size", help="e.g. 1080x1920")
    size.add_argument("--phone", action="store_true", help="landscape phone viewport")
    game.add_argument("--clean", action="store_true", help="hide overlays")
    game.add_argument("--final", action="store_true", help="release build for delivery")
    reaction = commands.add_parser("reaction", help="Seedance 2.5 draft MP4 via fal")
    reaction.add_argument("prompt")
    reaction.add_argument("--seconds", type=int, choices=range(4, 31), default=5)
    reaction.add_argument("--aspect", choices=["16:9", "9:16", "1:1", "4:3", "3:4", "21:9"], default="16:9")
    reaction.add_argument("--audio", action="store_true", help="generate synchronized sound")
    voice = commands.add_parser("narrate", help="ElevenLabs Turbo v2.5 MP3 via fal")
    voice.add_argument("text")
    voice.add_argument("--voice", default="Rachel", help="preset or voice ID")
    for command in (game, reaction, voice):
        command.add_argument("--output", required=True, type=Path)
    args = parser.parse_args(argv)
    suffix = ".mp3" if args.command == "narrate" else ".mp4"
    if args.command == "capture" and ".." not in args.moment:
        suffix = ".png"
    if args.output.suffix != suffix or not args.output.parent.is_dir() or os.path.lexists(args.output):
        parser.error(f"Supply an unused {suffix} path in an existing directory.")
    with tempfile.NamedTemporaryFile(dir=args.output.parent) as dest:
        (capture if args.command == "capture" else generate)(args, dest)
        if not dest.tell():
            raise ValueError("No media received.")
        dest.flush()
        os.link(dest.name, args.output)
    print(args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Asset failed: {error}")
