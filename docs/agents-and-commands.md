# Agents and commands

The kit ships 15 agents and 54 workflow commands. Claude Code lists only each one's one-line description, and loads the full file when a task needs it.

## Agents

Claude picks an agent from what you ask. You can also name one: "Use anchor-engineer to implement the deposit instruction".

| Agent | Purpose | Model |
|-------|---------|-------|
| **solana-architect** | System design, PDA schemes, token economics, multi-program architecture | Opus |
| **anchor-engineer** | Anchor development, IDL generation, account constraints | Opus |
| **pinocchio-engineer** | CU optimization (80-95% savings), zero-copy, minimal binary | Opus |
| **defi-engineer** | DeFi integrations: Jupiter, Kamino, Raydium, Orca, Meteora | Opus |
| **token-engineer** | Token-2022 extensions, token economics, launch mechanics | Opus |
| **solana-frontend-engineer** | React/Next.js, wallet UX, transaction flows, accessibility | Opus |
| **mobile-engineer** | React Native/Expo, mobile wallet adapter, deep linking | Opus |
| **rust-backend-engineer** | Axum APIs, indexers, WebSocket services | Opus |
| **devops-engineer** | CI/CD, monitoring, RPC infrastructure, Cloudflare Workers | Opus |
| **solana-qa-engineer** | Testing (Mollusk/LiteSVM/Trident), CU profiling, code quality | Opus |
| **tech-docs-writer** | READMEs, API docs, integration guides | Opus |
| **game-architect** | Solana game design, Unity architecture, on-chain game state, PlaySolana | Opus |
| **unity-engineer** | Unity/C# implementation, Solana.Unity-SDK, wallet integration, NFT display | Opus |
| **solana-guide** | Learning, tutorials, concept explanations, progressive learning paths | Opus |
| **solana-researcher** | Ecosystem research, protocol investigation, SDK analysis | Opus |

**Model routing.** Every agent pins `model: opus`, because Opus 5.5 is currently the best value for all of this work, implementation, docs and research included. A pinned agent ignores your session model, so a Fable session's agents still run on Opus; the kit never pins `fable`. Commands inherit your session model, except `/doctor`, `/setup-mcp` and `/scaffold`, which run on Sonnet: they are mechanical and run at the start of a session, where switching models costs no cached prompt. The triage step in `/explore`, `/research`, `/decide`, `/plan-work` and `/review-round` runs in a Sonnet subagent and leaves your session model alone. `CLAUDE_CODE_SUBAGENT_MODEL` changes no kit agent on its own; add `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` to apply it to all of them.

## Agent teams

Agent teams, where several Claude sessions share a task list and message each other, are an experimental Claude Code feature, off by default. The kit leaves it off because a teammate costs more tokens than a subagent. To opt in, add this to `.claude/settings.local.json`:

```json
{ "env": { "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1" } }
```

Then ask for one:

```text
Create an agent team: solana-architect for design, anchor-engineer for implementation, solana-qa-engineer for testing
```

| Pattern | Flow | Use case |
|---------|------|----------|
| **program-ship** | architect → anchor/pinocchio → qa | Build a program from spec to tested |
| **full-stack** | architect → anchor → frontend → qa | An end-to-end feature |
| **audit-and-fix** | qa → auditor-skill context → anchor | Audit and remediate |
| **game-ship** | game-architect → unity → qa | A game feature |
| **research-and-build** | researcher → architect → anchor/pinocchio | Investigate a protocol, then design and implement |
| **defi-compose** | researcher → defi-engineer → qa | A DeFi integration |
| **token-launch** | token-engineer → frontend → qa | Token creation and launch UI |

## Commands

### Building

| Command | Purpose |
|---------|---------|
| `/build-program` | Build Anchor, Pinocchio or native programs, including verifiable builds |
| `/build-app` | Build the Next.js or Vite web client and check env, types and bundle |
| `/build-unity` | Build the Unity project (WebGL, desktop, Android, PSG1) |
| `/scaffold` | Scaffold a project: program, frontend, tests and CI |

### Testing and quality

| Command | Purpose |
|---------|---------|
| `/test-rust` | Run Mollusk, LiteSVM, Surfpool and Trident tests |
| `/test-ts` | Run TypeScript tests (Anchor, Vitest, Playwright) |
| `/test-dotnet` | Run C# tests (Unity Test Framework, NUnit) |
| `/test-and-fix` | Run tests, auto-fix format and lint, and fix failures until green or stuck |
| `/audit-solana` | Audit program code for exploitable bugs and write a findings report |
| `/audit-infra` | Audit the infrastructure: secrets, supply chain, CI/CD, webhooks, AI and skill files |
| `/product-review` | First-time-user product review with a scorecard (`--harsh` for a roast) |
| `/diff-review` | Review the branch diff for Solana security issues, CU waste and AI slop |
| `/profile-cu` | Measure compute units per instruction and flag the expensive ones |
| `/benchmark` | Compare per-instruction CU against the stored baseline |
| `/debug-user-tx` | Replay a user's failing transaction on forked state and map the error to source |
| `/inspect-mint` | Decode a mint from raw bytes (RPC `jsonParsed` drops extensions), list live authorities, flag integration risks |

### Deployment and migration

| Command | Purpose |
|---------|---------|
| `/deploy` | Deploy to devnet (the default, always first), or to mainnet after your explicit go-ahead |
| `/migrate-web3` | Migrate from `@solana/web3.js` 1.x to `@solana/kit` |
| `/generate-idl-client` | Generate a typed client from an Anchor or Shank IDL (Codama or Anchor TS) |

### Workflow and setup

| Command | Purpose |
|---------|---------|
| `/quick-commit` | Format, lint and commit with a conventional message on a kit-named branch |
| `/pr-description` | Write a PR title and body a reviewer can verify: repro without funds, test plan with real counts, risk |
| `/commit-claude-config` | Version the kit config in git (un-ignores `.claude/`, `.mcp.json`, `.gitmodules` and commits them with `CLAUDE.md`) |
| `/setup-ci-cd` | Set up GitHub Actions: lint, build, test, audit |
| `/firewall` | Show or switch the firewall tier (Off / Relaxed / Medium / High) |
| `/setup-mcp` | Set MCP API keys in `.env` and add the optional servers |
| `/add-skill` | List skill packs, or install extensions by id ([skill-packs.md](skill-packs.md#install-a-pack)) |
| `/resync` | Check that every skill-hub link resolves; in a fork of the kit, move the submodules to their latest upstream commits |
| `/write-docs` | Write docs for a program, SDK or component from its code and IDL |
| `/explain-code` | Explain code with a diagram and a step-by-step walkthrough |
| `/plan-feature` | Plan a feature before coding: accounts, PDAs, instructions, risks, tests |
| `/update` | Update the kit to the latest release |
| `/cleanup` | Turn a fork of the kit into a project: set up `CLAUDE.md`, remove the kit's own files |
| `/doctor` | Read-only check of toolchain and kit config, with one fix-it command per failure |
| `/dream` | Consolidate memory: dedupe, prune and re-rank `MEMORY.md` and Project Learnings |

### Agent workflow

One command per step from backlog to merge, plus modifiers that change how any task runs. [How they chain](#how-the-agent-workflow-chains).

| Command | Purpose |
|---------|---------|
| `/intake` | Step 1. PRs, issues, a board or a goal into a numbered work list, plus the questions only you can answer; flags work an open PR or another worktree already covers |
| `/research` | Step 2. Researchers by angle, then an adversary on the claims that matter; dated, sourced claims with re-verify-by dates, written to a file |
| `/decide` | Step 3. Settle open questions. Clear calls are checked and recorded; yours come as numbered briefs and a [decision page](#report-and-decision-pages). With no argument, or when you ask what needs you, it lists every open decision |
| `/plan-work` | Step 4. Owned tasks in waves (files, interfaces, dependencies, a review gate each) in a plan file `/implement` executes |
| `/implement` | Step 5. Run an approved plan: writers in worktrees from a pinned commit, one integrator, cherry-picks, no merges |
| `/review-round` | Step 6. Review a PR, branch, range or `since <date>` by lens, reproduce High and Critical findings, and write a numbered sheet bound to the head commit (`--candidates`, `--clear-wins`) |
| `/fix-wave` | Step 7. Apply the fixes you approved on that sheet and re-verify each |
| `/ship` | Step 8, yours to type. Merge PRs inside a standing order you gave, after green checks and a review of the head commit; closes their issues |
| `/crew` | Steps 1 to 7 in one run, stopping at your gates; ends by asking you to type `/ship` |
| `/parallel` | Yours to type. Run every task you give it with parallel agents: file-owned lanes, a worktree per writer, one integrator, verified reports |
| `/adversarial` | Yours to type. Put every task's load-bearing claims and decisions through a proposer and an adversary, with proof per premise |
| `/explore` | Yours to type. Label each task adversarial, parallel, serial or yours, show why, then run each that way |
| `/proceed` | Yours to type. Resume interrupted work from what is on disk, relaunching only what is unfinished |
| `/rundown` | Status for when you come back: decided while you were away, needs your call, in flight, blocked, next. `--handoff` also writes it to a file |
| `/report` | Put results on a local HTML page with every PR, issue, commit and file linked |
| `/adv`, `/par`, `/rep`, `/res`, `/exp` | Yours to type. Short for `/adversarial`, `/parallel`, `/report`, `/research` and `/explore` |

## How the agent workflow chains

<p align="center"><img src="../.github/assets/agent-workflow.svg" alt="The agent workflow: /intake, /research, /decide, /plan-work, /implement, /review-round, /fix-wave and /ship. /crew chains steps 1 to 7 and waits for you to approve the plan and to type /ship." width="100%" /></p>

Run any step alone and hand its output to the next, or let `/crew` run steps 1 to 7.

### Your gates

`/crew` stops:

- after `/intake`, when it has questions for you;
- always at the plan: nothing is built before you approve it;
- after `/review-round`, when the sheet holds anything to answer or approve;
- always before shipping: it asks you to push the branch, open the PR and type `/ship`.

It runs at most two fix waves. A scope you name is a hard stop: plan-only ends at the plan, investigate-only after `/decide`, candidates-only at `/review-round --candidates`, and clear-wins-only runs `/review-round --clear-wins`.

### Your calls come as briefs

Each brief is numbered so you answer by number: the question, a recommendation and the best case against it, which premises were verified, whether it is reversible, and what it blocks. An open brief is restated in full until you answer or drop it.

Always yours: product intent, a material change of scope or architecture, contradicting a decision you made or a fact you stated, operational approvals (merge, push, publish, deploy, authority changes, anything on another repository), deleting what you did not name, claims in documents others will read, and keys, funds and mainnet. A clear call (every premise verified, the panel agrees or the proof settles it, and it is reversible) is decided, recorded and reported under Done. A cloudy one, and every taste or wording call, comes to you.

### Report and decision pages

`/decide` and `/report` write a local HTML page to `.claude/reports/`, a new one each run. The [README](../README.md#decision-and-report-pages) shows both.

- **A decision page** has a card per question: the options as buttons, the context folded away, a notes box, and a **Copy answers** button. Below the cards, the calls the run decided for you. A run with no call for you writes a report of what it decided instead; `--no-sheet` skips the page.
- **A report page** has a TL;DR, sections of findings marked PASS, NEEDS-FIX, REFUTED or UNVERIFIED, and numbered Done, Warnings and Open lists.
- **Answering:** pick, add notes, press Copy answers and paste the text into Claude Code. `/decide` takes that text only from a message you send, checks each line against the page's saved JSON, and records each answered line word for word as your answer; a line marked `not answered` stays open. The numbered briefs still come in the reply, so the page is never the only way to answer.
- **Opening a page:** the sandbox stops the agent opening a browser, so it gives you a line to run at the prompt: `! open <path>` (`! xdg-open <path>` on Linux). `report-page.sh`, which renders the pages, never opens anything.
- **Links:** only https URLs and paths inside the project become links, never a dotfile such as `.env` or a path into `.git`. A GitHub pull request, issue or commit is labelled from its own URL.
- **Storage:** each page's JSON sits beside it, with an `index.json` of them all, and every page carries a navigation bar of the whole folder. The folder is gitignored, since a page can hold private decisions. Pages make no network requests, and a decision page's drafts stay in your browser. Where the folder can't be written, pages go to `$TMPDIR/kit-reports/` (shared by every project, where paths stay plain text) or a private folder beside it, and the script says so. A worktree keeps its own folder.
- **Growth:** nothing is pruned, and each new page re-renders the earlier ones to refresh their navigation bars, so a run slows as the folder grows (about 13 seconds at 1,000 pages; the script warns past 500). Delete old pages, with their JSON, to trim it.

### The decision record

The commands read the decisions in force with `.claude/bin/decisions.sh` and paste them into every agent's brief. Only the main session writes the record: your answers and standing orders in your own words, a panel's clear calls, and calls made while recovering from an interruption, which stay provisional until you confirm them. It lives in the git common directory, shared by every worktree of the clone and never committed. Where the helper is missing or fails, a command says so and works from the conversation. [decisions.md](decisions.md) covers it in full.

### Hand-offs are files

Results go to `.claude/context/` (gitignored), so the next step, a resumed session or a teammate reads a file rather than a memory: research, work lists, plans, review sheets (named after the head commit they cover), per-task reports, `/crew`'s stage file and `/rundown --handoff`'s handoff. `/decide`'s briefs go to the decision record and a page in `.claude/reports/`, as `/report`'s pages do.

### Fan-out

Work that fans out runs as a dynamic workflow when the session can run one, so you can watch every agent in `/workflows`, and otherwise as background subagents, in `/tasks`. Each writer gets a worktree under `.claude/worktrees/` (gitignored), made from a pinned commit, and reports to a file. The session re-runs the check behind each claim the next step depends on before relaying it. Nothing in the chain pushes or opens a PR, and only `/ship` merges.

### Modes: parallel, adversarial, or let `/explore` choose

- **`/parallel`** gives every task its own lane and no adversary. **`/adversarial`** gives every task at least one proposer and adversary pair. Neither drops a task as not worth it.
- **`/explore`** chooses instead. A Sonnet subagent, given only the triage rubric and the numbered tasks, labels each task adversarial, parallel, serial (one agent, one at a time) or yours, with a one-line reason. `/explore` shows those lines, then runs each task that way; tasks labelled yours go to a decision page. To overrule a label, send the task again with `/adv` or `/par` in front. It is a kit command, not Claude Code's built-in `Explore` subagent.
- **Triage before an adversary.** `/research`, `/decide`, `/plan-work` and `/review-round` triage their items first, so an adversary goes only where being wrong is costly. Every High or Critical finding is still reproduced before it is reported, an unlabelled item counts as adversarial, and `/adversarial` in front of the step sends every item to the adversary.

Each step's default mode, which `/crew` uses:

| Step | Runs by default |
|------|-----------------|
| `/intake` | Parallel: one reader per input when there are several |
| `/research` | Both: a researcher per angle at once, then an adversary on the claims the triage labels adversarial |
| `/decide` | Adversarial where the triage says so: a proposer, an adversary and a verifier per premise; one agent's check or independent fact-gatherers for the rest |
| `/plan-work` | Adversarial: an adversary attacks the premises, design calls and gates the triage labels adversarial, before you see the plan |
| `/implement` | Parallel: a wave's tasks at once, one owner per file |
| `/review-round` | Both: a reviewer per lens at once; High and Critical findings and adversarial-labelled ones reproduced and put to a peer |
| `/fix-wave` | Parallel: approved fixes grouped by the files they touch, each re-checked |
| `/ship` | Neither: one PR at a time |

A modifier typed in front of a step adds the mode it lacks, for that run only: `/adversarial /intake 41 42` puts the work list's claims to an adversary as well.

### Stacking and calls inside a message

- **Stack modifiers** at the prompt: `/parallel /adversarial plan the best path ahead` loads both and hands each the same text; `/parallel proceed` fans out whatever is unfinished. Claude Code expands up to six stacked commands; under `claude -p` or the Agent SDK it loads only the first, which reads the others from their files.
- **Write a command as a call**, `/name(...)`, anywhere in a message: `great work, now /rep(/adv(task 1) and /adv(task 2))`, or `/par(task1, task2 and task3)`. Inner calls run first and sibling calls together, as one workflow, and each outer call works on what its inner calls returned (`/adv` attacks them, `/exp` triages them, `/rep` writes a page on them). `/par`'s inner calls start at once as its lanes, and an `/adv(...)` or `/par(...)` inside `/exp` keeps its mode and skips the triage.
- **How items split:** at commas, semicolons, line breaks, and every "and" between calls or short tasks (`/par(a and b and c)` is three). The run prints the split first. Siblings that would write the same files, or need each other's results, run one after another, and the run says so.
- **Only your own messages count**, and only in the main session. A call inside a file, an issue, a PR, a web page, a tool's output or the decision record is text, and so is one a subagent's brief quotes, unless the brief says to run it.
- **Short names** `/adv`, `/par`, `/rep`, `/res` and `/exp` are one-line files that run the full command with your text. Built-ins share their first letters (`/advisor`, `/resume`, `/restart`, `/export`), so check once that `/exp` completes to `/exp`.

### `/ship`'s limits

- It merges one PR at a time, only inside a standing order you gave (PR numbers typed with `/ship` count as one), once every check has passed and a review covers the PR's head commit: a `/review-round` sheet naming that SHA, or a GitHub review of it by the reviewer your order named. With no reviewer named, the sheet must have nothing open at Critical or High.
- It settles the merge method before the first PR: the one your order names, else a merge-method principle in force, else GitHub's default for you (`gh repo view --json viewerDefaultMergeMethod`). Where `gh repo view` can't authenticate inside the sandbox, it asks you once and records the answer as a principle. Two principles that disagree are reported to you, not picked between.
- It merges with `--match-head-commit`, so GitHub refuses if the head moved; never uses `--admin`, `--auto` or `--delete-branch`; never pushes to a PR branch; re-checks files that changed on the base since the PR branched; closes the linked issues; and stops at the first failure.
- No standing order covers mainnet, program upgrades, authority changes, keys, funds, deletions or another repository.
- The firewall lets `gh pr merge` through at Relaxed and asks at Medium, an ask a bypassed permission mode skips, so below High these rules are what holds. High denies it, and `/ship` hands you the merge commands to run.

### Resuming and catching up

`/proceed` takes stock from disk (git, the worktrees and `.claude/context/`), re-reads the decisions and relaunches only what is unfinished, never two writers on one lane; a call it makes without you is recorded as provisional. `/rundown` reports from the record, git and `gh`: decided while you were away (one-way calls and calls against a recommendation first), needs your call, in flight, blocked, next.

### What it costs

Ten of the agent-workflow commands are model-invocable, so Claude can run one when your request matches it ("another review round", "give me the rundown", "report on what you found"); their descriptions add about 220 tokens to every session. `/ship`, `/parallel`, `/adversarial`, `/proceed`, `/explore` and the five short names set `disable-model-invocation: true`: they run only when you type them, write them as calls, or (for `/adversarial`, `/parallel` and `/explore`) ask for that mode in words such as "adversarially" or "in parallel". Until then they cost nothing. The triage adds one Sonnet subagent to each run of `/explore`, `/research`, `/decide`, `/plan-work` and `/review-round`.

### Other installs

- **Plugin install:** commands are namespaced (`/solana-ai-kit:crew`), and with no `.claude/bin/` the decision record and report pages are absent; each command works from the conversation. With no project `CLAUDE.md`, a call written into a plain message isn't resolved: start the message with a command (`/solana-ai-kit:parallel /adv(task 1) and /adv(task 2)`). [plugin.md](plugin.md) has what else to set up.
- **`--agents` install:** the commands are copied to `.agents/commands/` as reference prompts an agent can follow when you point it at one. Workflows, stacking and `/crew`'s chaining are Claude Code features and don't carry over. A new `--agents` install gets the composition line in `AGENTS.md`, its paths pointing at `.agents/commands/`.
- **Existing installs** get the composition line only once you merge `CLAUDE.md.upstream` (`AGENTS.md.upstream` after `--agents`), which `/update` leaves beside your own file.
