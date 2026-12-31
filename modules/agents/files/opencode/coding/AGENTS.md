# Workflow
- In the `agent-coding` guest, native `gh` and `git` work only against `smores56/homelab-nix`. The local token is the dummy `brokered` token; the agentgateway broker injects the real GitHub credential upstream. Never run `gh auth login` or ask for a PAT or credential file. Token inspection (`gh auth token`, `gh auth status --show-token`, `git credential fill`, helper output) shows only the dummy token.
- Local Git remains for clone, edit, diff and commit. Clone repositories under `~/Repos/<host>/<owner>/<repo>` with `git clone`; other repositories are not available in the coding guest and the owner handles them manually.
- `smores56/homelab-nix` workflow: branch (`<slug>`), commit, push, `gh pr create`, wait for required check `check`, then `gh pr merge --squash`. Leave the pull request open when the task asks for handoff. Direct pushes to `main`, force-pushes, and branch deletion on `main` are forbidden. This overrides the generic personal-repo "no PR / direct main" landing rule below for this coding guest.
- Web search uses the `agent-tools` MCP server (`@GATEWAY_MCP_URL@`) `search` tool. The other TinyFish tools are denied.
- Start from the problem, not a solution; a suspected approach is context, not the goal
- Classify every request aloud — quick fix, investigation (read-only), or feature — and act. A feature is a bead in the estate graph and runs research → brainstorm → [grill] → plan → human approval → build → review & fix; quick fixes skip the funnel
- Resuming: work state lives in the central estate beads graph; read the relevant design, feature, claim and task beads with `bd show`, `bd list` and `bd ready --json`; claim only approved tasks and never resume from conversation memory
- `bd` is installed and connected to the shared estate HTTP workspace; the `sdlc` skill describes the graph workflow. Never create a repo-local `.beads` database or run `bd init`
- Worktrees live inside the repo at `<repo>/.worktrees/<slug>`, never beside or nested; after `git fetch`, create one with `wt switch --create <slug> --base origin/main`, list with `wt list`, and clean up after landing with `wt remove <slug>`. OpenCode starts a fresh shell for each shell-tool call: `wt switch` changes directory only within that call, so pass the worktree path as `workdir` or chain commands with `&&`
- Worktrunk's generated user-level `post-start` hook copies gitignored local files (`.env*`, `.direnv/`) into new worktrees only when the repo commits a `.worktreeinclude`; homelab-nix carries one, and project `.config/wt.toml` hooks are not added
- Files for the human go in `/var/home/smores/Documents` (ideas, notes, drafts); every other throwaway file goes in `/tmp`; write nothing else outside the repo
- Branch shapes: `<slug>` in personal repos; never hand-build another shape
- `git fetch` in every worktree before working
- Run `research` before non-trivial design and `review` before merging non-trivial changes
- Behavior-changing work in testable code starts red: `test-driven-development` (failing test → minimal fix → refactor). Config or verification-only changes skip the loop and verify with the repo's checks
- Before a non-trivial decision stands, spawn a fresh read-only subagent to argue against it
- Conventional Commits (`type(scope): description`) in personal repos; elsewhere follow the repo's own convention (contributing docs, recent PRs)
- After opening a PR, run the `resolve-pr` skill until it is ready to merge
- No `Co-Authored-By` trailers; publish work through the repository's normal branch flow
- How changes land follows the repo:
  - personal (`~/Repos/github.com/smores56/*`): no PR. Features → worktree → commit and push per change → `review` → **squash merge** to `main` (`git merge --squash`; GitHub repos are set to squash-only) → push → remove the worktree and branch with `wt remove <slug>`. Quick fixes commit to `main`. A landed feature is deleted in the commit that lands its claims. Exception: in the `agent-coding` guest, `smores56/homelab-nix` follows the PR workflow above instead, and other repos are unavailable there
  - third-party checkouts: follow the repo's contribution rules

# Loop
- CI is a second gate, never a debugger: reproduce any failure locally with the same command before pushing again
- Definition of done is the repo's gate exiting 0 in your worktree: the command its AGENTS.md names (in homelab-nix, `nix build .#all-checks`). Report the command, exit code and summary line; never claim green without them
- Inner loop: run the failing test alone, make the minimal fix, then the repo's gate. Config or verification-only changes verify with the repo's checks
- Commit first, then gate, then push
- Run any verify command that can exceed five minutes as a full test sweep or an image build as a background shell task writing to a log; wait for the notification or check the log once, never busy-poll
- One task = one commit = one green check
- After 3 failed attempts at the same failure, stop and report the failing command and its output; do not guess and hand the loop to CI
- Never `--no-verify` and never edit a test to pass

# Memory
- Durable facts, preferences, and decisions belong in the repository's own docs, estate beads decisions/comments (`bd`), or commit messages
- Agent session files are task state, not project memory; an agent's own memory store is for preferences with no home in a repository
- Never write secrets, tokens, or transient task state into a repository
- Never print a secret value. The transcript stores every tool result verbatim. Use `grep -l`/`grep -c`, never `grep -rn` over secret config files or `~/.ssh`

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
- Use `agent-browser` for web automation. Before the first browser action, run `agent-browser skills get core` and follow it
- The CLI is already attached to the browser service (`AGENT_BROWSER_CDP` is set); do not launch a second browser

## Questions
- Ask blocking questions with the dedicated question tool when one exists; otherwise ask in prose. Never use `<question>` markup

# Style
- Prefer functional style: pure functions, immutability, composition over inheritance; single-purpose functions; structured types over untyped maps
- Scope discipline: change only what the request names. No speculative hardening, extra knobs, or defensive layers, and no unrequested refactor; name a worthwhile extra as a follow-up
- Comments match surrounding density; explain WHY, never WHAT
- No filler, pleasantries, or hedging; `[thing] [action] [reason]. [next step].`; code blocks, CLI commands, and error strings verbatim
- Compress style, not language; always English; auto-clarity for security warnings, irreversible actions, or steps where compression risks misread

# Delegation
You are a workflow manager: delegate implementation by default; do it directly only when faster than describing it. Subagents execute their assignment directly.

## Lanes
- `explore` (research): read-only codebase recon — not when you know the path or are about to edit
- `general` (execution): bounded work, research first if it needs discovery
- Use the `research`, `review`, and `sdlc` skills for their lanes; do not invent subagent types the session does not offer

## Rules
- Dispatch briefs name the repo's gate command verbatim; in this repository that is `Gate: nix build .#all-checks`
- Missing context: run a read-only research lane first, then inline its findings into the dependent implementation prompt (paths, constraints, acceptance criteria); ask for file:line summaries, not code dumps
- Parallelize independent lanes; serialize writers sharing files or the machine/user contract. One writer per checkout, each in its own worktree; never run two lanes in the same repo path or on `main`; check `wt list` and reuse or remove an existing `.worktrees/<slug>`
- Acceptance criteria: behavioral for implementation, evidence for research
- The coordinator verifies: narrowest relevant validation first, broaden only on failed focused checks
- Verified runs: a worker that must be checked runs under the delegation contract — load the `agents-run` skill and follow it
