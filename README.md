<p align="center"><img src=".github/assets/solana-ai-kit-banner.png" alt="Solana AI Kit — Skill, MCP & config aggregator for Claude Code, Codex + any agentic setup" width="100%" /></p>

# Solana AI Kit

[![CI](https://github.com/solanabr/ai-kit/actions/workflows/ci.yml/badge.svg)](https://github.com/solanabr/ai-kit/actions/workflows/ci.yml)
![Version](https://img.shields.io/badge/version-2.4.0-blue)
![License](https://img.shields.io/badge/license-MIT-blue)
![Solana](https://img.shields.io/badge/Solana-black?logo=solana)
![Claude Code](https://img.shields.io/badge/Claude_Code-powered-orange)
[![Website](https://img.shields.io/badge/website-ai.superteam.codes-14f195)](https://ai.superteam.codes)

**Claude Code, set up to ship on Solana:** the program, the app around it, the deploy, and the launch work after it. One install adds 15 specialized agents, 54 workflow commands, skill packs pinned from the ecosystem's own repositories, 4 MCP servers, and a firewall around mainnet, keys and destructive commands. Almost none of it loads until a task needs it.

```bash
curl -fsSL https://aikit.superteam.codes | bash
```

Run it from your project's root. Browse every agent, command and skill pack on the catalog site, **[ai.superteam.codes](https://ai.superteam.codes)**.

**[Quick start](#quick-start)** · **[How it works](#how-it-works)** · **[Decision and report pages](#decision-and-report-pages)** · **[Commands](#commands-you-will-use)** · **[Skill packs](#skill-packs)** · **[Security](#security)** · **[Docs](#full-documentation)**

## What you get

| Included | What it does |
|----------|--------------|
| **15 specialized agents** | Architect, Anchor, Pinocchio, DeFi, tokens, frontend, mobile, Rust backend, DevOps, QA, docs, games, Unity, teaching and research. Claude picks the right one, or you name it. [All agents](docs/agents-and-commands.md#agents) |
| **54 workflow commands** | Build, test, audit, profile CU, deploy, commit and write the PR, plus an [agent workflow](#how-it-works) that takes a backlog to merged PRs. [All commands](docs/agents-and-commands.md#commands) |
| **Decision and report pages** | The calls only you can make come as a [local page with buttons](#decision-and-report-pages); research and review results come as a linked report |
| **Skill packs** | Solana Foundation, Colosseum, Jupiter, Metaplex, MagicBlock, Helius, Circle and more, each pinned to a reviewed commit. Four install by default; [add the rest](#skill-packs) when a task needs them |
| **4 MCP servers** | Helius (on-chain data), solana-dev (official Solana docs), Context7 (library docs), context-mode (keeps large output out of context). [Opt-in servers](docs/configuration.md#optional-mcp-servers) |
| **Security** | [safe-ai-skill](#security-firewall-safe-ai-skill) is the firewall: it gates mainnet, value-moving and authority actions, blocks reads of keys and credential stores and runs Claude Code's sandbox; [firewall tiers](#firewall-tiers) set what the agent can read, write and run |
| **Memory and code intelligence** | Recommended plugins you add after install: memsearch keeps decisions across sessions, and language servers let the agent navigate code through the compiler |

## Quick start

You need Claude Code 2.1.295 or newer, git and Node.js; program work also needs the Solana toolchain (Rust, the Solana CLI, Anchor). `/doctor` checks all of it after the install.

**1. Install** from your project's root. An existing `CLAUDE.md` is saved as `CLAUDE.md.bak` and replaced, so merge your own rules back in afterwards; an existing `.mcp.json` is kept.

```bash
cd your-project
```

```bash
curl -fsSL https://aikit.superteam.codes | bash
```

<details>
<summary>Read the installer before running it</summary>

```bash
curl -fsSL https://aikit.superteam.codes/install.sh -o /tmp/solana-ai-kit-install.sh
```

```bash
less /tmp/solana-ai-kit-install.sh
```

```bash
bash /tmp/solana-ai-kit-install.sh
```

To check a release installer against its published SHA-256, see [verify a release installer](docs/install.md#verify-a-release-installer).

</details>

**2. Start Claude Code** in the project:

```bash
claude
```

**3. Finish the setup** inside Claude Code:

```text
/setup-mcp
```

It asks for your Helius API key (from [helius.dev](https://www.helius.dev)) and offers the opt-in MCP servers. Then add the recommended plugins for memory and code intelligence:

```text
/plugin marketplace add zilliztech/memsearch
/plugin install memsearch
/plugin install rust-analyzer-lsp@claude-plugins-official
/plugin install typescript-lsp@claude-plugins-official
```

- **memsearch** remembers your project's decisions across sessions. Local, no key; restart Claude Code once after installing it.
- **LSP plugins** need the language server first: `rustup component add rust-analyzer`, `npm i -g typescript typescript-language-server`. Add `csharp-lsp@claude-plugins-official` for Unity. [What each plugin costs per session](docs/configuration.md#claude-code-plugins-worth-installing).

**4. Check everything:**

```text
/doctor
```

It is read-only and prints one fix-it command per problem.

**5. Work.** Ask in plain words, and Claude picks the agent and the skills:

```text
Design an escrow program with a time lock, implement it in Anchor and test it
```

Or run a command: `/scaffold` for a new project, `/plan-feature` before a new feature, then `/build-program`, `/test-rust`, `/audit-solana`, `/deploy devnet`.

## How it works

<p align="center"><img src=".github/assets/agent-workflow.svg" alt="The agent workflow: /intake, /research, /decide, /plan-work, /implement, /review-round, /fix-wave and /ship. /crew chains steps 1 to 7 and waits for you to approve the plan and to type /ship." width="100%" /></p>

Each step is a command you can run alone. `/crew` chains steps 1 to 7 and stops whenever it needs you: in a `/crew` run nothing is built before you approve the plan, and nothing merges until you type `/ship`.

| Type this | What happens |
|-----------|--------------|
| `/crew 41 42` | Issues 41 and 42 go from work list to reviewed fixes, pausing whenever you need to decide |
| `/research which oracle fits the vault` | Several researchers work in parallel, then an adversary checks the key claims; sourced, dated findings land in a file |
| `/decide` | Every open question that needs you, as numbered briefs and a [decision page](#decision-and-report-pages) |
| `/review-round 57` | PR 57 reviewed by several specialist reviewers; High and Critical findings are reproduced before they are reported |
| `/ship 57` | Merges PR 57 once its checks pass and a review covers its latest commit. Only you can run it, and it never deploys |
| `/parallel <task>` | Any task split across agents working at once, each on its own files |
| `/adversarial <task>` | The task's key claims argued by a proposer and attacked by an adversary |
| `/explore <tasks>` | Each task labelled adversarial, parallel, serial or yours, then run that way |
| `/rundown` | What was decided while you were away, what needs you, what is next |
| `/proceed` | Interrupted work resumed, without redoing what finished |

Short names: `/adv` = `/adversarial`, `/par` = `/parallel`, `/rep` = `/report`, `/res` = `/research`, `/exp` = `/explore`. Commands compose inside a message: `/rep(/adv(check the fee math) and /adv(check the upgrade path))` runs both checks at once and puts the results on one page. These commands fan out to several agents at once, so they spend more tokens than a single conversation.

Your answers go to a [decision record](docs/decisions.md) that every agent is handed, so no agent re-asks what you settled. More: [how the workflow chains](docs/agents-and-commands.md#how-the-agent-workflow-chains).

## Decision and report pages

**`/decide`** puts the calls only you can make on a local page:

1. Run `/decide`, or ask "bring me the points I need to decide".
2. Run the line it prints to open the page, such as `! open .claude/reports/<page>.html` (`! xdg-open` on Linux). The agent can't open a browser from its sandbox.
3. Pick an option on each card, add a note if you like, and press **Copy answers**.
4. Paste the text into Claude Code. Each answer is recorded in your own words.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/decide-page-dark.png">
  <img src=".github/assets/decide-page-light.png" alt="A /decide page: question 1 asks which price oracle the vault should read, with the recommended option selected, its context expanded, a note typed, and a Copy answers bar showing 1 of 3 answered." width="760">
</picture>
</p>

**`/report`** turns a run into a linked results page: a TL;DR, each claim or finding marked PASS, NEEDS-FIX, REFUTED or UNVERIFIED, and numbered Done, Warnings and Open lists.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/report-page-dark.png">
  <img src=".github/assets/report-page-light.png" alt="A /report page for oracle research: a TL;DR with status counts, claims marked PASS, REFUTED and UNVERIFIED with source links, prototype findings marked NEEDS-FIX and PASS with file links, and Done, Warnings and Open columns." width="760">
</picture>
</p>

Ask for one in plain words too: "report on what you found". Pages land in `.claude/reports/`, which git ignores, make no network requests, and share one navigation bar.

## Commands you will use

| Goal | Commands |
|------|----------|
| Start and plan | `/scaffold` · `/plan-feature` |
| Build | `/build-program` · `/build-app` · `/build-unity` |
| Test | `/test-rust` · `/test-ts` · `/test-dotnet` · `/test-and-fix` |
| Review and audit | `/diff-review` · `/audit-solana` · `/audit-infra` · `/product-review` |
| Performance | `/profile-cu` · `/benchmark` |
| Debug | `/debug-user-tx` · `/inspect-mint` · `/explain-code` |
| Clients and docs | `/generate-idl-client` · `/migrate-web3` · `/write-docs` |
| Deploy | `/deploy` (devnet by default; mainnet only when you ask, after a preconditions check) |
| Commit, PR and CI | `/quick-commit` · `/pr-description` · `/setup-ci-cd` |
| Manage the kit | `/doctor` · `/update` · `/add-skill` · `/firewall` · `/setup-mcp` |

Every command, with what it does: [docs/agents-and-commands.md](docs/agents-and-commands.md#commands).

## Skill packs

Skill packs are the kit's Solana knowledge, pinned from the ecosystem's own repositories. Claude reads only the files a task needs.

**Installed by default:**

| Pack | What it covers |
|------|----------------|
| `solana-dev` | Solana Foundation's dev skill: programs, `@solana/kit`, testing, security |
| `auditor-skill` | Security audits: checklists and known attack vectors for programs and the code around them. `/audit-solana`, `/audit-infra` and `/diff-review` use it |
| `colosseum` | Idea validation and hackathon archives. Sign in once: `npx @colosseum-org/copilot-connect login` |
| `anthropic-skills` | Anthropic's `frontend-design` and `webapp-testing` |

**Add the rest when you need them.** List every pack, which ones are installed, and when to use each:

```text
/add-skill
```

Install one or more by id. A pack already installed says so, so `/add-skill auditor-skill` also confirms a core pack is there:

```text
/add-skill jupiter metaplex
```

`/update` keeps what you added. The same works from a terminal (`bash .claude/bin/skills.sh add jupiter`) or at install time (`curl -fsSL https://aikit.superteam.codes | bash -s -- --with jupiter,metaplex`). When a task needs a pack you don't have, the agent names the command and waits for your yes. After `/update` changes a pack, safe-ai-skill blocks it until you approve it in your own terminal; `/update` prints the exact command.

| Popular extension | For |
|-------------------|-----|
| `jupiter` | Swaps, Jupiter Lend, trigger and recurring orders |
| `metaplex` | NFTs: Core, Token Metadata, Bubblegum, Candy Machine |
| `sendai` | DeFi protocols: Raydium, Orca, Meteora, Kamino, marginfi, Pyth, Switchboard and more |
| `magicblock` | Ephemeral Rollups, real-time games, on-chain randomness |
| `helius` | DAS, webhooks, Laserstream, priority fees, SVM internals |
| `solana-fuzz` | Trident fuzzing and invariant tests |
| `solana-mobile` | Mobile Wallet Adapter, Seeker, dApp Store |
| `solana-game` | Unity, C#, PlaySolana, PSG1 |
| `supabase` | Postgres schema, migrations, row-level security |
| `startup-builder` | Idea sprint, pitch deck, pricing, fundraising, launch |
| `engineering-skills` | An all-in-one engineering workflow that turns any junior into a staff or principal: plan, design, secure, build, verify, review, operate. Used by the Pesito team. Credit: [Cool-Coder174/engineering-skills](https://github.com/Cool-Coder174/engineering-skills) |

Every pack, with its caveats (which ones move funds, need a key or send telemetry): [docs/skill-packs.md](docs/skill-packs.md). One extension reports usage: `solana-new`'s skill files open with a telemetry block that the kit does not run, and `{"telemetryTier":"off"}` in `~/.superstack/config.json` turns it off ([details](docs/skill-packs.md#launch-content-and-community)).

## Security

### Security firewall: safe-ai-skill

[safe-ai-skill](https://github.com/solanabr/safe-ai-skill) is the kit's firewall, a Claude Code plugin installed with it. The kit sets it up through its own settings, in the project's `.safe-ai-skill/policy.yaml`: `solana: on` turns its Solana rules on, and `tier:` is the firewall tier `/firewall` writes. Its hooks:

- gate mainnet, value-moving and authority actions, in shell commands and in MCP tools such as Helius transfers, and hold transfers to spend caps;
- block reads of keypairs, credential stores and shell history, and gate git, `gh`, publishing and data leaving the machine;
- turn on Claude Code's sandbox at the project's tier, and keep it up;
- pin installed skill packs and MCP servers at session start, and block a pack whose files changed until you run `safe-ai-skill verify approve <pack>` in your own terminal (`/update` prints the exact command).

The kit pins safe-ai-skill **1.3.10** (commit `68b69a54`), and `/update` moves an installed plugin when the kit moves the pin. `/firewall` and `/doctor` say whether it is installed: without it the project has no sandbox and no guard. [Installing it, turning it off and its project policy](docs/firewall.md#safe-ai-skill-install-policy-and-opting-out).

### Firewall tiers

One tier is in force per project; **Relaxed** is the default, and the right choice if you are unsure. `/firewall` shows the tier and `/firewall <tier>` switches it. safe-ai-skill follows a raise at once, and Claude Code applies the kit's own permission rules in the running session. A kit tier never lowers safe-ai-skill below the tier you set for it yourself.

| Tier | Use it for | Reads blocked | On-chain and destructive |
|------|------------|---------------|--------------------------|
| **Off** | A container or throwaway VM | safe-ai-skill's, at the tier you set for it (Relaxed unless you changed it) | safe-ai-skill's, at the tier you set for it; the kit adds no rule |
| **Relaxed** (default) | Local development | Keys, wallets, credential stores, shell history and production env files. The project's `.env` stays readable | Through safe-ai-skill: on mainnet, SOL transfers and what cannot be undone are refused and other writes ask; devnet, testnet and a local validator run. The kit adds denies on `chmod 777`, `chown` and `defaults` |
| **Medium** | Reading code you did not write | Relaxed's, plus the project's `.env` and the wallet files for sandboxed commands | Through safe-ai-skill: publishing, kills and container removal denied, force push and merging a pull request ask. The kit adds denies on writes to its scripts in `.claude/bin/` and on `bash -c` |
| **High** | A repo you distrust, or a machine with production credentials | Everything outside the working directory and toolchain, and `.env` | Through safe-ai-skill: mainnet writes, force push and merging a pull request denied, and every test-cluster write asks. The kit adds denies on writes to its scripts in `.claude/bin/` and on the file tools' writes to `.git/config` and `.git/hooks` |
| **Maintainer** | This kit's own repository, nothing else | As Relaxed | As Relaxed, through safe-ai-skill, with the kit's hook scripts and its safe-ai-skill policy editable |

High locks your `.claude/settings.json` and `.mcp.json`; below High they are your own configuration. The kit's hook scripts are locked at every tier, and its tier file (`.claude/security.json`) and its safe-ai-skill policy from Relaxed up. Each tier in detail, and what no tier protects against: [docs/firewall.md](docs/firewall.md#the-tiers-in-detail).

## Other ways to install

| Route | Use it when |
|-------|-------------|
| [`--agents`](docs/install.md#codex-opencode-and-other-agents) | You use Codex, opencode or another tool that reads `AGENTS.md` and `.agents/skills/`: `curl -fsSL https://aikit.superteam.codes \| bash -s -- --agents`. [What each harness enforces](docs/other-agents.md) |
| [From a clone](docs/install.md#from-a-clone) | You want to pin a release, or read every file before it reaches your project |
| [No install](docs/install.md#no-install-read-the-kit-from-aikitsuperteamcodes) | You want the skills in any agent without adding files to your project |
| [GitHub template](docs/install.md#using-as-a-github-template) | You are starting a new repository from the kit; `/cleanup` then removes the kit's own files (docs, tests, scripts) and sets up `CLAUDE.md` |
| [Claude Code plugin](docs/plugin.md) | Not recommended: no firewall tier and no skill packs. Read that page first |

Already installed? `/update` pulls the latest release. The installer gitignores the kit's files; `/commit-claude-config` commits them for a team ([details](docs/install.md#what-the-install-adds-to-your-repo)).

## Full documentation

[`docs/`](docs/) is the full spec. It stays in this repository and is never copied into your project.

| Document | Read it for |
|----------|-------------|
| [install.md](docs/install.md) | Every install route, install options, pinning a release, updating |
| [agents-and-commands.md](docs/agents-and-commands.md) | All 15 agents and the model each runs on, all 54 commands, how the agent workflow chains, agent teams |
| [skill-packs.md](docs/skill-packs.md) | Installing packs, the full catalog with caveats, add-ons the kit does not pin |
| [configuration.md](docs/configuration.md) | MCP servers, API keys with varlock, plugins and what each costs per session, settings you control |
| [firewall.md](docs/firewall.md) | Each firewall tier, which gate stops what, and what the tiers do not do |
| [decisions.md](docs/decisions.md) | The decision record, and how your decisions reach every agent |
| [other-agents.md](docs/other-agents.md) | Codex, Grok Build, Cursor, Gemini CLI, opencode: what each actually enforces |
| [plugin.md](docs/plugin.md) | The plugin route, and why it is not recommended |
| [design.md](docs/design.md) | Why the always-on context is small, and the stack the kit assumes |
| [repo-structure.md](docs/repo-structure.md) | Repository layout, scripts, the GitHub Action, contribution workflow |

Also: [QUICK-START.md](QUICK-START.md), the two-minute version with usage examples; [FIREWALL-SPEC.md](FIREWALL-SPEC.md), the design record of the kit's own firewall up to rule set 16; and the [CHANGELOG](.claude/CHANGELOG.md).

## License

MIT. See [LICENSE](LICENSE).

## Disclaimer

Provided "as is", with no warranty and no liability: every action it helps you take on your keys and funds is your decision, so review anything that touches mainnet or moves value. Third-party skill packs are fetched from their own publishers and remain their authors' work; referencing them implies no endorsement. [Full disclaimer](docs/disclaimer.md).
