---
name: git-workflow
description: Commit, branch and summarise changes in the current Git repository.
license: MIT
metadata:
  ely: '{"version":"1.0.0","permissions":{"files":{"read":["$CWD"],"write":["$CWD"]},"programs":["git"],"network":false,"memory":{"read":["terminal"],"write":[]},"intents":{"read":true,"write":false}}}'
---

Work only inside the current Git repository using local `git` commands. Do not run network operations such as `push`, `fetch`, or `pull`.

## Steps

1. Run `git status` and `git diff` to inspect the current branch, staged changes, and unstaged changes.
2. If the user asks for a new branch, create and switch to it with `git switch -c <branch>` before committing.
3. Stage the intended files with `git add` and create a commit with a concise message describing what changed and why.
4. Summarise the branch, commit hash, and key changes clearly for the user.

## Safety rules

- Never rewrite commit history (such as `rebase`, `amend`, or `reset --hard`) unless the user explicitly asks.
- Never discard uncommitted changes unless the user explicitly asks.
