#!/usr/bin/env python3
"""Test double for the installed T3 CLI. Files in the test project control completion."""
import json, sys, time, uuid
from pathlib import Path

args = sys.argv[1:]
project = Path.cwd()
if args[:2] == ["project", "add"]:
    assert args[2] == str(project)
    sys.exit(0)
if args[:2] == ["auth", "session"]:
    if args[2] == "issue": print(json.dumps(dict(token="fixture", sessionId="test")))
    else: assert args[2:] == ["revoke", "test"]
    sys.exit(0)
assert args[0] == "thread" and "--json" in args and "--wait" not in args
if args[1] in ("start", "send"):
    if (project / "t3-slow").exists(): time.sleep(2)
    if (project / "t3-down").exists(): sys.exit("T3 isn't running.")
    if args[1] == "start":
        assert args[-2] == str(project)
        thread = "mcp:" + str(uuid.uuid4())
        n = 1
    else:
        thread = args[-2]
        n = json.loads(Path(thread).read_text())["n"] + 1
    message = args[-1]
    path = Path(message.split("Primary output: ")[1].split(". ")[0])
    assert path.parent.is_dir() and project / "library" in path.parents
    run = f"{thread}:{n}"
    Path(thread).write_text(json.dumps(dict(n=n, path=str(path), message=message, run=run)))
    print(json.dumps(dict(threadId=thread, runId=run)))
else:
    assert args[1] == "show"
    if (project / "t3-slow-show").exists(): time.sleep(5)
    thread = args[-1]
    record = json.loads(Path(thread).read_text())
    run = record["run"]
    flag = Path(run)
    status = flag.read_text() if flag.exists() else "running"
    if status == "offline": sys.exit("T3 unavailable")
    info = dict(threadId=thread, latestRunId=run, status=status, link="https://app.t3.codes/threads/test/" + thread)
    if (project / "t3").is_dir(): info.update(pendingRequestCount=0, settled=False)
    reply = "Done."
    if status in ("decision", "answered"): info.update(status="completed"); reply = "**BLOODLINE QUESTION:** Red or blue?"
    if status == "active": info.update(status="completed", activeRunId=run)
    if status == "settled": info.update(status="completed", settled=True)
    if status == "completed-request": info.update(status="completed", pendingRequestCount=1)
    if status == "background": info.update(status="completed", pendingBackgroundTasks=[dict(kind="command")])
    if status == "waiting": info["pendingRequestCount"] = 1
    if status == "render": info.update(status="waiting", pendingRequestCount=0)
    if status == "unknown-wait": info.update(status="waiting")
    if status == "other-request": info.update(status="waiting", pendingRequestCount=1, latestRunId="other")
    if status == "request": info.update(status="running", pendingRequestCount=1)
    if status == "stale": info.update(status="completed", latestRunId="earlier")
    messages = [dict(role="assistant", runId=info["latestRunId"], text=reply)]
    if status == "answered":
        record["run"] = run + "-answer"
        info.update(status="running", latestRunId=record["run"])
        Path(thread).write_text(json.dumps(record))
    print(json.dumps(dict(thread=info, messages=messages)))
