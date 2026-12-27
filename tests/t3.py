#!/usr/bin/env python3
"""Test double for the installed T3 CLI. Files in the test project control completion.

A thread is a few text files that begin with its ID: `.n`, `.path`, `.message`, `.run`, `.home`, `.model` and `.option`. A file with
the ID of a run holds that run's status. A background task of the whole video has no output, so its thread has no `.path`, and
`.said` is what its agent replies."""
import json, os, sys, time, uuid
from pathlib import Path

args = sys.argv[1:]
project = Path.cwd()
def option(name, usual=""): return args[args.index(name) + 1] if name in args else usual
if args[:2] == ["project", "add"]:
    known = project / "t3-projects"
    was = known.read_text().split("\n") if known.exists() else []
    assert os.path.isdir(args[-1])
    if args[-1] in was: sys.exit("ProjectAlreadyExistsError")
    known.write_text("\n".join(was + [args[-1]]))
    sys.exit(0)
if args[:2] == ["auth", "session"]:
    if args[2] == "issue": print(json.dumps(dict(token="fixture", sessionId="test")))
    else: assert args[2:] == ["revoke", "test"]
    sys.exit(0)
assert args[0] == "thread" and "--json" in args and "--wait" not in args
def thread_file(thread, name): return Path(f"{thread}.{name}")
if args[1] == "list":
    if (project / "t3-used").exists():
        print(json.dumps([dict(threadId=str(i), providerInstanceId=x.split()[0], model=x.split()[1]) for i, x in enumerate((project / "t3-used").read_text().split("\n"))]))
    else: sys.exit("No T3 Code project matches.")
elif args[1] in ("start", "send"):
    if (project / "t3-slow").exists(): time.sleep(2)
    if (project / "t3-down").exists(): sys.exit("T3 isn't running.")
    message = args[-1]
    if args[1] == "start":
        home, model = args[-2], option("--model")
        assert home in (project / "t3-projects").read_text().split("\n")
        assert bool(model) == bool(option("--provider"))
        # What T3 Code says, word for word.
        if not model and (project / "t3-no-model").exists():
            sys.exit("Pass modelSelection: the project has no default model. orchestrator_capabilities lists providers and models.")
        if model in ("wrong", "?"):
            if option("--provider") == "codex": sys.exit(f"Model {model} is not advertised by provider codex. Advertised models: gpt-6-luna, gpt-6-sol and 3 more; orchestrator_capabilities with search finds them.")
            sys.exit(f"Model {model} is not advertised by provider {option('--provider')}. Advertised models: claude-opus-5-5, claude-sonnet-5-5.")
        choice = option("--option")
        if choice:
            assert model
            name, level = choice.split("=")
            assert name == ("reasoningEffort" if option("--provider") == "codex" else "effort")
            if level not in ("low", "medium", "high", "xhigh", "max"): sys.exit(f"Model {model} has no {name} {level}.")
        thread = "mcp:" + str(uuid.uuid4())
        n = 1
        thread_file(thread, "home").write_text(home)
        thread_file(thread, "model").write_text(f"{option('--provider', 'usual')} {model or 'usual'}")
        thread_file(thread, "option").write_text(choice)
        whole = message.startswith("Bloodline background task for the whole video")
    else:
        thread = args[-2]
        n = int(thread_file(thread, "n").read_text()) + 1
        whole = not thread_file(thread, "path").exists()
    run = f"{thread}:{n}"
    if whole: assert "Primary output: " not in message
    else:
        path = message.split("Primary output: ")[1].split(". ")[0]
        assert Path(path).parent.is_dir() and project / "library" in Path(path).parents
        thread_file(thread, "path").write_text(path)
    for name, text in dict(n=n, message=message, run=run).items(): thread_file(thread, name).write_text(str(text))
    print(json.dumps(dict(threadId=thread, runId=run)))
else:
    assert args[1] == "show"
    if (project / "t3-slow-show").exists(): time.sleep(5)
    thread = args[-1]
    run = thread_file(thread, "run").read_text()
    flag = Path(run)
    status = flag.read_text() if flag.exists() else "running"
    if status == "offline": sys.exit("T3 unavailable")
    provider, model = thread_file(thread, "model").read_text().split()
    info = dict(threadId=thread, latestRunId=run, status=status, link="https://app.t3.codes/threads/test/" + thread, providerInstanceId=provider, model=model)
    if (project / "t3").is_dir(): info.update(pendingRequestCount=0, settled=False)
    said = thread_file(thread, "said").read_text() if thread_file(thread, "said").exists() else "Done."
    if status == "decision": info.update(status="completed"); said = "**BLOODLINE QUESTION:** Red or blue?"
    if status == "active": info.update(status="completed", activeRunId=run)
    if status == "settled": info.update(status="completed", settled=True)
    if status == "completed-request": info.update(status="completed", pendingRequestCount=1)
    if status == "background": info.update(status="completed", pendingBackgroundTasks=[dict(kind="command")])
    # T3 says `waiting` for tools and renders too. Only a number above 0 means that somebody has to do something.
    if status == "waiting": info["pendingRequestCount"] = 1
    if status == "render": info.update(status="waiting", pendingRequestCount=0)
    if status == "unknown-wait": info.update(status="waiting")
    if status == "other-request": info.update(status="waiting", pendingRequestCount=1, latestRunId="other")
    if status == "request": info.update(status="running", pendingRequestCount=1)
    if status == "stale": info.update(status="completed", latestRunId="earlier")
    # A run was just asked for, and T3 still shows the one before.
    if status == "lag": info.update(status="completed", latestRunId=f"{thread}:{int(thread_file(thread, 'n').read_text()) - 1}")
    # The agent asks as it was told to. `answered` is when somebody replied in T3 Code itself, so there's a newer run.
    if status in ("question", "answered"):
        said = "I can draw it.\n\n**BLOODLINE QUESTION:** Red or blue?\nBlue fits \"the sea\"."
        info["status"] = "completed"
    if status == "mentions": said = "No BLOODLINE QUESTION: was needed."; info["status"] = "completed"
    messages = [dict(role="assistant", runId=info["latestRunId"], text=said)]
    if status == "answered":
        n = int(thread_file(thread, "n").read_text()) + 1
        info.update(latestRunId=f"{thread}:{n}", status="running")
        thread_file(thread, "n").write_text(str(n)); thread_file(thread, "run").write_text(f"{thread}:{n}")
    print(json.dumps(dict(thread=info, messages=messages)))
