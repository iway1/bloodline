---
name: yeet-it
description: Open a pull request for the requested Bloodline work and get it merged as soon as possible. Use when the user says “yeet it” as an instruction or explicitly asks to open and merge a PR. Quoting the phrase, configuring this skill, asking for a dry run or requesting only a PR does not authorize a merge.
---

# Yeet it

“Yeet it” authorizes committing, pushing, opening a ready-for-review PR and merging the requested work. Proceed without asking again. Honor any narrower instructions. The goal is a verified merge.

1. Identify the intended changes from the conversation, branch, commits, staged and unstaged diffs, and untracked files. Preserve unrelated work, including staged changes. Check the full diff against the intended base, normally the remote default branch. If on the base or a branch with unrelated commits, put only the requested work on a dedicated branch.
2. Follow the repository's `AGENTS.md`. Reuse passing results for the same revision. Run any missing relevant checks and fix failures in scope. Commit only the intended changes and push the branch. Never push directly to the base or force-push over someone else's work.
3. Reuse a matching open PR or create one with a concise summary and test results. Use the host's PR tools and link the PR to this thread. Confirm the base, head SHA and complete diff before merging.
4. Merge immediately when allowed, using the repository's preferred method and the verified head SHA. If checks or approvals are pending, enable auto-merge on the dedicated branch or enter the required merge queue when available. Respect branch protections and required reviews. A queued or open PR is still pending.
5. Follow the PR through completion. In T3, use `watch_pull_request` with `until: "merged"` while waiting, then end the turn. On each wake, reread the PR, check for new commits, address actionable feedback, fix relevant CI failures or conflicts, retest and push as needed. Merge promptly if ready and still open. Keep the watch active while waiting. If a blocker needs the user, explain the specific decision or access needed.
6. Verify the host reports the PR merged into the intended base. End any remaining watch and report the PR link, merge result and tests. If closed without merging, report that outcome and respect the closure.
