---
name: yeet-it
description: Open a pull request for the requested Bloodline work and get it merged as soon as possible. Use when the user says “yeet it” as an instruction or explicitly asks to open and merge a PR. Quoting the phrase, configuring this skill, asking for a dry run or requesting only a PR does not authorize a merge.
---

# Yeet it

“Yeet it” authorizes committing, pushing, opening a ready-for-review PR and merging the requested work. Proceed without asking again. Honor any narrower instructions. The goal is a verified merge, and the merged version in the person's Applications folder.

1. Identify the intended changes from the conversation, branch, commits, staged and unstaged diffs, and untracked files. Preserve unrelated work, including staged changes. Check the full diff against the intended base, normally the remote default branch. If on the base or a branch with unrelated commits, put only the requested work on a dedicated branch.
2. Follow the repository's `AGENTS.md`. Reuse passing results for the same revision. Run any missing relevant checks and fix failures in scope. Commit only the intended changes and push the branch. Never push directly to the base or force-push over someone else's work.
3. Reuse a matching open PR or create one with a concise summary and test results. Use the host's PR tools and link the PR to this thread. Confirm the base, head SHA and complete diff before merging.
4. Merge immediately when allowed, using the repository's preferred method and the verified head SHA. If checks or approvals are pending, enable auto-merge on the dedicated branch or enter the required merge queue when available. Respect branch protections and required reviews. A queued or open PR is still pending.
5. Follow the PR through completion. In T3, use `watch_pull_request` with `until: "merged"` while waiting, then end the turn. On each wake, reread the PR, check for new commits, address actionable feedback, fix relevant CI failures or conflicts, retest and push as needed. Merge promptly if ready and still open. Keep the watch active while waiting. If a blocker needs the user, explain the specific decision or access needed.
6. Verify the host reports the PR merged into the intended base. End any remaining watch. If closed without merging, report that outcome and respect the closure.
7. Update the installed app, so that the person has what was merged. Skip this if the PR only changed docs, skills or tests, or if `/Applications/Bloodline.app` isn't there.
   - The app and the `bloodline` command belong to the main checkout, not to a worktree: `root=$(cat /Applications/Bloodline.app/Contents/Resources/root)`. Never run a plain `./build` in a worktree. It would tie the installed app to a folder that goes away. Use `./build --dev` there.
   - Do this even while Bloodline is open. Don't wait, don't ask, and don't close it. The build writes new files, so the open window goes on with the version it started with. If `pgrep -f "Bloodline.app/Contents/MacOS"` finds one, say in your report that it shows the new version once it's quit and opened again.
   - Run `git -C "$root" pull --ff-only && (cd "$root" && ./build)`. The build puts the new app into Applications. If the checkout is on another branch, or its local changes are in the way, leave it as it is and say so.
   - Check that `git -C "$root" log -1` has the merge and that `codesign --verify --strict /Applications/Bloodline.app` passes.
8. See to Skydive's custom instructions. They're in ChatGPT under Settings, Integrations, Skydive, where only the person can change them. The text is `docs/skydive.txt`.
   - Before you open the PR, read that file. Change it only if it's wrong now, or if Skydive would go astray without a new line. New commands and controls belong in the Bloodline skill and `HELP`, which it points to.
   - After the merge, if the PR changed that file, run `pbcopy < docs/skydive.txt`, show the text in your report, and ask the person to paste it there. Mention that it replaces the text from before, so anything they added themselves has to be kept. If the file didn't change, leave the clipboard alone and say nothing about it.
9. Report the PR link, merge result, tests, and whether the installed app is up to date.
