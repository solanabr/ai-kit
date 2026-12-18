# The decision record

## In short

A decision you make in conversation reaches a subagent only if someone copies it into that agent's brief, so agents re-ask what you settled, or quietly decide it the other way. The decision record fixes that:

1. **You decide** in chat, or on a [`/decide` page](agents-and-commands.md#report-and-decision-pages).
2. **Your main session records it**, in your own words, with `.claude/bin/decisions.sh`.
3. **Every agent is handed the decisions in force**: your session at start, every subagent when it spawns, and any agent again at its next tool call whenever the list changes.

The agent-workflow commands do steps 2 and 3 for you. The record is private to your clone and never committed.

## Where it lives, and who can see it

**Under the clone's git directory:** `$(git rev-parse --git-common-dir)/decisions/`, which is `.git/decisions/` in a plain checkout. Every linked worktree of the clone shares it, so a decision recorded in one worktree is live in all of them at once: parallel agents in their own worktrees, or several panes on one repository. A second clone keeps its own record.

**Private by construction.** Nothing under `.git/` is cloned, committed or pushed, so no clone, fork or pull request can carry an entry in or out. The helper creates the directory `0700` and its files `0600`.

**Teammates don't see it.** `decisions.sh export --handoff` prints a readable digest to hand over, and a decision your team has to review belongs in the pull request or a design document as well.

**Never secrets.** A field that looks like a credential is refused, nothing is written, and no message prints it: a PEM block, a keypair's bytes as a JSON array or any list of 64 numbers from 0 to 255, a base58 secret key of 80 to 90 characters, an API token in a common format, or a URL carrying a password. The check reads shapes, so a Solana transaction signature is refused too (shorten one you cite), while a seed phrase and a key written in hex usually pass. Keep keys out: whatever the list holds is shown to every agent.

## Who writes it

**Your main session, through `.claude/bin/decisions.sh`.** Subagents propose instead: they list what they decided and what they need from you in their reports ([below](#the-report-check)), and the main session records what you confirm. Entries go through the helper because Claude Code treats a `Write` or `Edit` into `.git/` as a sensitive-file write and asks before any allow rule applies. [The write guard](#the-write-guard) refuses a subagent's write to the record.

The helper enforces:

- **Authority comes only from you.** An entry you decided (`decided-by: you`, the default) can be superseded only by another of yours, in force. A panel's, an agent's or a provisional call cannot replace it.
- **Your words are quoted, never paraphrased,** in `--words`, with the day in `--date`.
- **A decision needs its question** (`--question`). **A standing order needs `--covers` and `--expires`:** what it covers, and when it lapses.
- **`enforced-by` defaults to `none yet`,** marking a decision no test or hook proves yet.
- **Every field is checked before anything is written:** at most 4,000 bytes, no control characters, nothing credential-shaped.

Change your mind with `supersede`, not by editing: the old entry stays, marked superseded with a pointer to its replacement. You can still edit or delete an entry file by hand; `decisions.sh in-force` then regenerates the list the hooks read.

## Entries

One markdown file per entry, named `<D|P|S>-<date>-<slug>.md` for a decision, a principle or a standing order, with every front-matter key present, in this order:

```yaml
---
id: D-2026-10-20-test-cluster
kind: decision
status: in-force
decided-by: you
date: 2026-10-20
question: "Which cluster do the integration tests run against?"
decision: "A Surfpool mainnet fork, never devnet"
your-words: "run them on the fork, devnet is too flaky"
premises: "surfpool is pinned in CI [verified]"
enforced-by: "tests/integration.sh"
supersedes: —
covers: —
requires: —
expires: —
---
```

| Field | Values |
|-------|--------|
| `kind` | `decision`, `principle`, `standing-order` |
| `status` | `in-force`; `provisional`, a call taken without you that waits for your confirmation; `proposed`; `superseded`. Only `in-force` reaches agents |
| `decided-by` | `you`, `panel`, `agent` |
| `premises` | What the decision rests on, each marked `[verified]` or `[assumed]` |
| `covers`, `requires`, `expires` | A standing order's bounds: what it covers, what it needs first (such as CI green on the head SHA), and when it lapses |

**In force** means `status: in-force` and not superseded by another entry in force. `in-force.md` holds one line per such entry, oldest first, marked `[panel]` or `[agent]` when you did not decide it yourself:

```text
- P-2026-10-20-devnet-first-mainnet-only-explicit-go [panel]: Devnet first; mainnet only on an explicit go-ahead — "never touch mainnet without asking me" (2026-10-20)
- S-2026-10-20-merge-two-dependency-prs-once-ci: Merge the two dependency PRs once CI is green — "merge both bumps when green" (2026-10-20) [covers: PRs #12 and #13, nothing else; requires: CI green on the head SHA; expires: when both are merged]
- D-2026-10-21-test-cluster: Surfpool's mainnet fork locally; devnet in the nightly job — "keep the fork for local runs, but the nightly can hit devnet" (2026-10-21)
```

**Size.** The helper keeps the list near 1.5K tokens: it cuts the decision, the words and a standing order's bounds at 200, 240 and 80 bytes (tighter past 6,000 bytes), marked `…`, and adds a closing line saying `decisions.sh export` has the full entries. `add`, `supersede` and `in-force` warn on stderr past 6,000 bytes, and more sharply past 9,000, near the cap where a hook's context collapses.

**Versions.** `in-force.sha` holds the list's git blob id, the version the hooks compare. After a hand edit or deletion, run `decisions.sh in-force` so agents already at work see the change; until then the list is handed to each agent once, under a single fixed version.

## The helper: decisions.sh

Run it from the project root (`.agents/bin/decisions.sh` in an `--agents` install).

| Command | What it does |
|---------|--------------|
| `add --kind K --decision D --words W [--question Q] [options]` | Records an entry and prints its id |
| `supersede <id> --decision D --words W [options]` | Marks `<id>` superseded, records its replacement and prints the new id. `--kind`, `--question` and the slug default to the old entry's |
| `in-force` | Regenerates `in-force.md` and prints it |
| `hash` | Prints the list's version from `in-force.sha`, regenerating first when an entry changed since |
| `export [--handoff]` | Prints every entry, oldest first; `--handoff` prints a digest grouped *In force*, *Provisional*, *Proposed* and *Superseded* |
| `path` | Prints the record directory |

Other options for `add` and `supersede`: `--premises`, `--enforced-by`, `--covers`, `--requires`, `--expires`, `--by you|panel|agent` (default `you`), `--status in-force|provisional|proposed` (default `in-force`), `--slug`, `--date YYYY-MM-DD` (default `$DECISIONS_DATE`, else today) and `--stdin`; `decisions.sh help` lists them all. `--your-words` is an alias of `--words`. Exit status: 0 done, 1 refused or failed, 2 bad usage. Outside a git repository, or before the first entry, `in-force`, `hash` and `export` print nothing and exit 0; `path` exits 1 outside a repository, and before the first entry prints the directory the record will use.

**`--stdin` reads the fields as `name: value` lines**, an indented line continuing the value above. Use it through a quoted heredoc for words that span lines or carry quotes, and for any text naming a credential path, which a guard could otherwise read on the command line as a file the call opens. Values are taken as written, so leave them unquoted. A field given both on the command line and on stdin is refused.

```bash
bash .claude/bin/decisions.sh supersede D-2026-10-20-test-cluster --stdin <<'DECISION_END'
decision: Surfpool's mainnet fork locally; devnet in the nightly job
words: keep the fork for local runs, but the nightly can hit devnet
DECISION_END
```

## How it reaches agents

Two hooks read `in-force.md` straight from the record:

| Event | Hook | Fires | What the agent gets |
|-------|------|-------|---------------------|
| `SessionStart` | `decisions-inject.sh` | At start, resume, `/clear`, compaction and a fork | Your main session gets the list |
| `SubagentStart` | `decisions-inject.sh` | At every spawn, resume and teammate message | The subagent gets the list: workflow agents too, and Explore and Plan, which load no `CLAUDE.md` |
| `PreToolUse`, every tool | `decisions-push.sh` | Before each tool call | The list again, once, when it changed since that agent last saw it |

Every copy opens with the same line:

> The user's decisions in force, from this clone's decision record: never contradict one; report a conflict instead

It does not outrank you: your newest explicit instruction beats any entry, and `CLAUDE-solana.md` tells the session to follow it and supersede the entry it overrides.

**The tool-call push keeps the list live.** A decision made while an agent works, in this session or another worktree, reaches it at its next tool call. The push is keyed on the agent's `agent_id` (the session's id for your main session) and the list's version, with an empty marker directory per pair under `<record>/seen/`. The marker is claimed before anything prints, so parallel tool calls push once between them; injection marks the agent too, and markers untouched for a week are removed.

Why the hooks are cheap and safe:

- **No record, no output.** In a repository without an `in-force.md`, neither hook prints anything.
- **They can't stop a tool call.** The two record hooks and the report check each run behind a wrapper that exits 0; the most any of them does is the report check's one extra turn. Only [the write guard](#the-write-guard) refuses a call.
- **No model call, and no git command** in a normal checkout or worktree: the record is found by reading `.git` directly. When nothing changed, the push checks one marker and exits.
- **Under the context cap.** Claude Code turns `additionalContext` past 10,000 characters into a file path and a short preview, so the hooks cut the list at a line under 9,000 bytes and name the file that holds the rest.
- **A linked record is refused.** A symlink in place of `decisions/` or `in-force.md` is ignored, so a tracked file can never speak as you.

## The report check

`decisions-report-check.sh` runs when a subagent stops. When the agent is one of the kit's own (bare, or as `solana-ai-kit:<name>`), the project's instructions ask for the labelled lines, and its report leaves any of them out, the hook sends it back once, naming what is missing:

```text
Verified: anchor test, 14 passing
Not verified: the transfer-hook path, which needs a Token-2022 mint on the fork
Decisions made: kept the existing PDA seeds
Decisions needed: none
Assumptions: the devnet program id is unchanged since the last deploy
Next owner: solana-qa-engineer, for the fuzz pass
```

- `none` is a fine answer. Decoration doesn't matter (bold, headings, bullets, numbering), and common variants count, such as "What I verified", "Open questions", "Premises" or "Next steps", as do up to eight words between a label and its colon ("Decisions needed from you:"). A heading or a line wholly in bold needs no colon. A sentence that merely opens with one of the words, such as "Verified the build works.", is not a label.
- **It applies only where the project asks for the labels.** No agent's own prompt carries them. The check looks for a line naming Verified, Decisions made, Decisions needed, Assumptions and Next owner in `CLAUDE.md`, `.claude/CLAUDE.md` or `CLAUDE.local.md` in the project directory, or in `AGENTS.md` where Claude Code reads it in their place; a line inside an HTML comment doesn't count. The hook runs outside the sandbox, so it follows a link only to a file beside it (as `ln -s AGENTS.md CLAUDE.md` makes).
- **Not verified is asked for only where the contract names it.** It says what the agent did not check, and why, which is where Assumptions (what it relied on) stops. A `CLAUDE.md` or a brief written before the label names five, and there the hook asks for those five, so updating the hooks alone sends no agent back.
- **The brief is the fallback.** With no such line in those files, the hook reads the agent's brief, the first user message in its transcript, and holds the agent to the labels only when the brief named them, as `/implement`, `/parallel`, `/research` and `/decide` write them. A later message never counts, so a report cannot teach its own check. This keeps the check working in a plugin install, or one whose `CLAUDE.md` predates the line.
- **What it ignores:** every agent that isn't the kit's (general-purpose, Explore, Plan, your own, Claude Code's internal ones), a report that is JSON (a workflow agent's structured output) or empty, and any stop after the first send-back. It reads a report handed back through the `SubagentHandback` tool too. It checks that the labels are there, not that what follows them is true, and it reads English labels only.

## The write guard

Whatever the record holds reaches every agent as your decision, so only your main session writes it. `decisions-guard.sh` runs before Bash, `Write`, `Edit`, `MultiEdit`, `NotebookEdit` and context-mode's tools, and refuses the call (exit 2) when it comes from a subagent and either:

- **runs `decisions.sh add` or `supersede`**, from any path and however wrapped: behind `env` or `timeout`, inside `sh -c` or `eval`, or in a heredoc a shell or interpreter runs; or
- **points a file tool inside the record directory** (an entry, `in-force.md` or the `seen/` markers), after resolving `..`, links and letter case.

Claude Code adds an `agent_id` to the payload of a hook that fires inside a subagent, a workflow agent or an in-process teammate, and never to your main session's, so your session passes before anything else is read. Every agent can still read the record and run `in-force`, `hash`, `export` and `path`, and a command that only names the helper (a grep, an echo, a commit message) is not a call. The refusal tells the agent to list the decision in its report instead. It runs at every firewall tier, Off included.

## Firewall tiers

| Tier | The helper writes the record | The hooks read it |
|------|------------------------------|-------------------|
| Off, Relaxed, Medium | Yes, without a prompt: the allow list carries `Bash(bash .claude/bin/decisions.sh *)` from rule set 10 | Yes |
| High | **Not yet.** High's sandbox fences reads under your home directory, and the helper isn't supported inside that fence yet; record decisions from a session at a lower tier | Yes: hooks run outside the sandbox |

The write guard refuses a subagent's write at every tier.

## Which installs get what

| Install | The helper | The pushes, the report check and the write guard |
|---------|------------|--------------------------------------------------|
| Full install | `.claude/bin/decisions.sh` | All four hooks, registered in `.claude/settings.json` |
| Existing install, after `/update` | Copied in | Registered by `/update`'s hook migration, which appends a kit hook a project lacks and never rewrites one you edited. Until your `CLAUDE.md` carries the subagent line (offered in `CLAUDE.md.upstream`), the report check holds only agents whose brief named the labels |
| Plugin | None: a plugin carries no `bin/` | All four, from the plugin's `hooks/hooks.json`. With no project `CLAUDE.md`, the report check holds only agents a kit command briefed with the labels, unless your own instruction files carry the line. Next to a full install, the plugin's copies of the three context hooks step aside |
| `--agents` (Codex, opencode and other tools) | `.agents/bin/decisions.sh` | None: an `--agents` install writes no settings file, so the scripts sit unregistered in `.agents/hooks/` |

`/doctor` reports whether the hooks are wired and whether the project teaches the report contract (check 12), and whether the record is readable (check 13).

## Limits

- **The write guard covers the expected routes, not every route.** It reads the helper's two write commands and the file tools' targets. It is not a sandbox.
- **It knows a subagent by its `agent_id`.** An agent whose payload carries none passes as a main session: another pane, a headless `claude -p` run, or an agent under a harness that names no agent. The guard reads Claude Code's `agent_id` and Grok's `agentId`. Workflow agents carry one according to Claude Code 2.1.304's source and their transcripts, but no live payload has been captured yet.
- **Recording is a choice the session makes.** An answer you give in chat reaches the record only when the session records it.
- **A subagent's compaction drops the list it was handed.** The push stays quiet until the list changes, since that agent already saw this version, so it works from whatever its summary kept. Your main session is unaffected: compaction fires `SessionStart`, which hands it the list again.
- **In a session started as `claude --agent <kit agent>`,** Claude Code's internal agents carry that agent's name, so the report check can send one back once.
- **The report check reads only the project's instruction files and the agent's brief.** A line that reaches the agent only through an `@` import, a `CLAUDE.md` above the project, `.claude/rules/` or your `~/.claude/CLAUDE.md` is not seen. It reads those files as they sit under `CLAUDE_PROJECT_DIR`, without Claude Code's skip rules (`claudeMdExcludes`, the 4 MiB cap), so a file Claude Code skips still counts. In a session that entered a worktree, the main checkout's files decide.
