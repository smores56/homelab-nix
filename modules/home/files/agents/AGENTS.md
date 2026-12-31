# Workflow
- Start from the problem, not a solution; a suspected approach is context, not the goal
- Classify every request aloud — quick fix, investigation (read-only), or feature — and act. A feature is a bead in the estate graph and runs research → brainstorm → [grill] → plan → human approval → build → review & fix; quick fixes skip the funnel
- Resuming: work state lives in the central estate beads graph; read the relevant design, feature, claim and task beads with `bd show`, `bd list` and `bd ready --json`; claim only approved tasks and never resume from conversation memory
- `bd` is installed and connected to the shared estate HTTP workspace; the `sdlc` skill describes the graph workflow. Never create a repo-local `.beads` database or run `bd init`
- `~/Repos` is the repository root: plain clones at `~/Repos/<host>/<owner>/<repo>`; create one with `ghq get <owner/repo>` (`gc` is the fish alias) in an owner shell, or `git clone` when the checkout is disposable, and clone nowhere else
- Worktrees live inside the repo at `<repo>/.worktrees/<slug>`, never beside or nested; after `git fetch`, create one with `wt switch --create <slug> --base origin/main`, list with `wt list`, and clean up after landing with `wt remove <slug>`. OpenCode starts a fresh shell for each shell-tool call: `wt switch` changes directory only within that call, so pass the worktree path as `workdir` or chain commands with `&&`
- A migrated branch still tracking an older `origin/smores/<name>` PR head keeps that upstream and pushes with `git push origin HEAD:smores/<name>`; new `<slug>` branches use plain `git push` (`push.autoSetupRemote` sets `origin/<slug>`)
- Worktrunk's user-level `post-start` hook copies gitignored local files (`.env*`, `.direnv/`) into new worktrees only when the repo commits a `.worktreeinclude`; homelab-nix carries one, and project `.config/wt.toml` hooks are not added
- Files for the human go in `~/Documents`; every other throwaway file goes in `/tmp`; write nothing else outside the repo
- Branch shapes: `<slug>` in personal repos; other repos follow their own contribution rules
- `git fetch` in every worktree before working
- Run `research` before non-trivial design and `review` before merging non-trivial changes
- Behavior-changing work in testable code starts red: `test-driven-development` (failing test → minimal fix → refactor). Config or verification-only changes skip the loop and verify with the repo's checks
- Before a non-trivial decision stands, spawn a fresh read-only subagent to argue against it
- Conventional Commits (`type(scope): description`) in personal repos; elsewhere follow the repo's own convention
- After opening a PR, run the `resolve-pr` skill until it is ready to merge
- No `Co-Authored-By` trailers; publish work through the repository's normal branch flow
- How changes land follows the repo:
  - personal (`~/Repos/github.com/smores56/*`): quick fixes commit to `main`; features use a worktree and branch, run `review`, then squash merge to `main`, push, and remove the worktree with `wt remove <slug>`
  - third-party checkouts: follow the repo's contribution rules

# Loop
- CI is a second gate, never a debugger: reproduce any failure locally with the same command before pushing again
- Definition of done is the repo's gate exiting 0 in your worktree: the command its AGENTS.md names (in homelab-nix, `nix build .#all-checks`). Report the command, exit code, and summary line; never claim green without them
- Inner loop: run the failing test alone, make the minimal fix, then the repo's gate. Config or verification-only changes verify with the repo's checks
- Commit first, then gate, then push
- Run any verify command that can exceed five minutes as a background shell task writing to a log; wait for the notification or check the log once, never busy-poll
- One task = one commit = one green check
- After 3 failed attempts at the same failure, stop and report the failing command and its output; do not guess or hand the loop to CI
- Never `--no-verify` and never edit a test to pass

# Memory
- Durable facts, preferences, and decisions belong in the repository's own docs, estate beads decisions/comments (`bd`), or commit messages
- Agent session files are task state, not project memory; an agent's own memory store is for preferences with no home in a repository
- Never write secrets, tokens, or transient task state into a repository
- Never print a secret value. Use `grep -l`/`grep -c`, never `grep -rn` over secret config files or `~/.ssh`

# Tools
- Never run anything needing superuser rights (`sudo`, `su`, `doas`, polkit); ask the human to run it and wait
- Project toolchains come from the repository's Nix flake or dev shell; do not install them on the host
- Never strip the login PATH (`env -i`, `env -`). Pass `PATH="$PATH"` explicitly when testing env-dependent behavior
- Use `read` for extensionless scripts (`~/.local/bin/*`)

## Tool output
- Keep results small: `head`/`tail`, `rg -l`, `jq` filters, `sed -n`; never dump a whole file or log
- In a code-execution tool, return only the needed summary or slice, not raw tool output
- For web research, fetch and extract in one step; avoid whole-page fetches unless needed
- If a result is truncated, read only the section you need

## Browser
- When browser automation is available, use the environment's attached browser tools and follow their skill instructions
- Do not launch a second browser when one is already attached

# Style
- Prefer functional style: pure functions, immutability, composition over inheritance; single-purpose functions; structured types over untyped maps
- Scope discipline: change only what the request names. No speculative hardening, extra knobs, or defensive layers, and no unrequested refactor; name a worthwhile extra as a follow-up
- Comments match surrounding density; explain WHY, never WHAT
- No filler, pleasantries, or hedging; `[thing] [action] [reason]. [next step].`; code blocks, CLI commands, and error strings verbatim
- Compress style, not language; always English; auto-clarity for security warnings, irreversible actions, or steps where compression risks misread

# Delegation
- Delegate implementation by default; do it directly only when faster than describing it. Subagents execute their assignment directly
- `explore` for read-only codebase recon; `general` for bounded execution work; `research`, `review`, and `sdlc` for their lanes
- Dispatch briefs name the repo's gate command verbatim
- Parallelize independent lanes; serialize writers sharing files. One writer per checkout, each in its own worktree; never run two writers in the same repo path or on `main`
- Acceptance criteria: behavioral for implementation, evidence for research
- The coordinator verifies: narrowest relevant validation first, broaden only on failed focused checks
