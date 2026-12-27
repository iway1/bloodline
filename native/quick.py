"""Launch a project-specific T3 edit thread or serve its stdio MCP tools."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

SCRIPT = Path(__file__).resolve()
BIN = SCRIPT.parents[1] / "target/bloodline"
MODEL = "claude-haiku-5-5"
FIELDS = ["src", "cancel_replace", "volume", "pitch", "muted", "opacity", "scale", "x", "y", "turn", "fade_in", "fade_out"]


def run(args, cwd, already=(), timeout=25):
    p = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    if p.returncode:
        detail = (p.stderr or p.stdout).strip()
        if not any(msg in detail for msg in already):
            raise ValueError(detail or f"{args[0]} failed")
    return p.stdout.strip()


def editor(project, *args):
    command = [BIN, *args, "--project", project]
    if args[0] == "task-check":
        try:
            return run(command, project, timeout=70)
        except subprocess.TimeoutExpired:
            raise ValueError("Project check timed out. Retry when the editor responds.") from None
    if args[0] == "task-levels":
        try:
            return run(command, project, timeout=180)
        except subprocess.TimeoutExpired:
            raise ValueError("Measurement exceeded three minutes. Check media and retry in the video Inspector.") from None
    return run(command, project)


def launch(project, as_json, prompt):
    editor(project, "task-state")  # No closed-project fallback.
    base = Path(os.getenv("BLOODLINE_CONFIG", Path.home() / ".bloodline"))
    # Claude local scope follows the working directory. Never switch the target
    # of an existing server when another tab or build starts a thread.
    key = hashlib.sha256(os.fsencode(project) + b"\0" + os.fsencode(SCRIPT)).hexdigest()[:24]
    home = base / "edits" / key
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    claude = os.getenv("BLOODLINE_CLAUDE") or shutil.which("claude") or Path.home() / ".local/bin/claude"
    t3 = os.getenv("BLOODLINE_T3", Path.home() / "bin/t3")
    env = [f"{k}={os.environ[k]}" for k in ("BLOODLINE_CACHES", "BLOODLINE_CONFIG") if k in os.environ]
    run([claude, "mcp", "add", "--scope", "local", "bloodline", "--",
         "/usr/bin/env", *env, "/usr/bin/python3", SCRIPT, "serve", project], home,
        ("already exists in local config",))
    run([t3, "project", "add", "--title", f"Bloodline edits · {project.name}", home],
        home, ("ProjectAlreadyExistsError", "already exists"))
    message = """Do a simple Bloodline timeline task. Use only the bloodline MCP tools.
For verification use check and levels. Report problems and measured LUFS and peaks, not volume settings.
For edits read timeline first, then apply all requested edits in one batch. Preserve unrelated work.
Never apply changes for a verification-only request.
If stale, read again and reconsider. Never use shell, files, other agents or asset generation.
If tools are unavailable or the request is unsupported, stop and explain. Report the result briefly.

Request: """ + prompt
    started = json.loads(run([t3, "thread", "start", "--json", "--title", "New Task · " + prompt[:65],
                              "--provider", "claudeAgent", "--model", MODEL, home, message], home))
    if not started.get("threadId"):
        raise ValueError("No T3 thread ID returned.")
    print(json.dumps(started) if as_json == "true" else "Haiku 5.5 started in T3 Code · " + started["threadId"])


def schema(**properties):
    return dict(type="object", properties=properties, required=list(properties), additionalProperties=False)


TOOLS = [
    dict(name="timeline", description="Read this video's current project, token and Library. Use exact clip ids and ready or loading src paths. A clip’s next is its reserved replacement.",
         inputSchema=schema()),
    dict(name="apply", description="One undoable batch. Group clip ids with the same change in ids. Set src to compatible ready local media/ or library/ media or the exact loading Library src. Loading reserves next on the existing clip until delivery. cancel_replace=yes clears next without stopping the task. "
         "Other values are strings: volume in dB, pitch in semitones (-24 to 24, first enabled pitch effect, absent means 0), muted yes/no, opacity 0–1, scale multiplier, x/y pixels, turn degrees, fades seconds.",
         inputSchema=schema(token=dict(type="string"), edits=dict(type="array", minItems=1, items=schema(
             ids=dict(type="array", items=dict(type="string"), minItems=1),
             field=dict(type="string", enum=FIELDS), value=dict(type="string"))))),
    dict(name="check", description="Check this open project for missing media, source overruns and script errors. Read diagnostics even on error.",
         inputSchema=schema()),
    dict(name="levels", description="Measure this open project's audio per track and overall. Returns integrated LUFS and sample peak dBFS or silence, independent of playback volume.",
         inputSchema=schema()),
]


def call(project, name, args):
    if name in ("check", "levels"):
        if args != {}:
            raise ValueError("Verification takes no arguments.")
        return editor(project, "task-" + name)
    if name == "timeline":
        state = json.loads(editor(project, "task-state"))
        state["library"] = json.loads(editor(project, "library", "--json"))
        return json.dumps(state, separators=(",", ":"))
    if name != "apply" or not args["edits"]:
        raise ValueError("Expected check, levels, timeline or a nonempty apply batch.")
    words = ["task-apply", args["token"]]
    for change in args["edits"]:
        if not isinstance(change["ids"], list) or not change["ids"]:
            raise ValueError("Give each change a list of clip ids.")
        for clip in change["ids"]:
            words.extend((clip, change["field"], change["value"]))
    if any(not isinstance(w, str) or not w or w.startswith("--") or any(ord(c) < 32 for c in w) for w in words):
        raise ValueError("Expected plain, nonempty string arguments.")
    if len(os.fsencode("\x1f".join(words + ["--project", str(project)]))) >= 65535:
        raise ValueError("Batch too large. Split it and read again between batches.")
    return editor(project, *words)


def serve(project):
    for line in sys.stdin:
        reply = dict(jsonrpc="2.0", id=None)
        try:
            request = json.loads(line)
            if "id" not in request:
                continue
            reply["id"] = request["id"]
            method = request["method"]
            params = request.get("params", {})
            if method == "initialize":
                reply["result"] = dict(protocolVersion="2025-06-18", capabilities=dict(tools={}),
                                       serverInfo=dict(name="bloodline", version="1"))
            elif method == "ping":
                reply["result"] = {}
            elif method == "tools/list":
                reply["result"] = dict(tools=TOOLS)
            elif method == "tools/call":
                try:
                    text = call(project, params["name"], params.get("arguments", {}))
                    bad = False
                except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired) as exc:
                    text, bad = str(exc), True
                reply["result"] = dict(content=[dict(type="text", text=text)], isError=bad)
            else:
                reply["error"] = dict(code=-32601, message="Unknown method")
        except (TypeError, KeyError, ValueError, AttributeError) as exc:
            reply["error"] = dict(code=-32600, message=str(exc))
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    project = Path(sys.argv[2]).resolve()
    if sys.argv[1] == "serve":
        serve(project)
    else:
        try:
            launch(project, *sys.argv[3:])
        except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
            sys.exit(f"New Task (Haiku 5.5): {exc}")
