# Quick start

Install the kit, finish the setup, and start working. Each code block holds one command: `bash` blocks run in your terminal, `text` blocks are typed into Claude Code.

## 1. Install

The installer installs into the current directory, so go to your project's root first:

```bash
cd your-project
```

```bash
curl -fsSL https://aikit.superteam.codes | bash
```

To read the installer before it runs, download it, read it, then run the copy you read:

```bash
curl -fsSL https://aikit.superteam.codes/install.sh -o /tmp/solana-ai-kit-install.sh
```

```bash
less /tmp/solana-ai-kit-install.sh
```

```bash
bash /tmp/solana-ai-kit-install.sh
```

Codex, opencode or another tool that reads `AGENTS.md`? Add `--agents`: `curl -fsSL https://aikit.superteam.codes | bash -s -- --agents`. Other routes (from a clone, no install, plugin): [docs/install.md](docs/install.md).

## 2. Finish the setup

Start Claude Code in the project:

```bash
claude
```

Set the Helius API key and pick any opt-in MCP servers:

```text
/setup-mcp
```

Add memory across sessions (restart Claude Code once afterwards):

```text
/plugin marketplace add zilliztech/memsearch
```

```text
/plugin install memsearch
```

Add code intelligence for the languages you write. Install the language server first (`rustup component add rust-analyzer`, `npm i -g typescript typescript-language-server`, a C# server such as `csharp-ls`):

```text
/plugin install rust-analyzer-lsp@claude-plugins-official
```

```text
/plugin install typescript-lsp@claude-plugins-official
```

```text
/plugin install csharp-lsp@claude-plugins-official
```

Check everything; it prints one fix-it command per problem:

```text
/doctor
```

Good to know:

- An existing `CLAUDE.md` was saved as `CLAUDE.md.bak` and replaced; merge your own rules back in.
- The kit is gitignored by default, except `CLAUDE.md`. `/commit-claude-config` commits it for a team.
- You start on the **Relaxed** firewall tier, meant for local development: keys, credential stores and shell history are unreadable, mainnet writes ask first, and your Solana config and `.env` stay readable so the toolchain works. `/firewall` switches tier ([what each does](docs/firewall.md#the-tiers-in-detail)).
- The [safe-ai-skill](README.md#security-firewall-safe-ai-skill) security plugin is installed for you. If the installer couldn't, it printed the command: `claude plugin install safe-ai-skill@stbr --scope project`.

## 3. Use it

Ask in plain words; Claude picks the agent and the skills. Or run a command.

### Start a program

```text
You: Create an escrow program with a time lock
Claude: [solana-architect designs it, anchor-engineer implements it, with tests]
```

### Build, test and profile

```text
You: /build-program
Claude: [Runs anchor build and reports any errors]

You: /test-rust
Claude: [Runs the Rust test suites and shows results]

You: /profile-cu
Claude: [Reports compute units per instruction and suggests optimizations]
```

### Audit before you ship

```text
You: /audit-solana
Claude: [Audits the program with the auditor-skill checklists and writes a findings report]

You: /diff-review
Claude: [Reviews the branch diff for Solana security issues, CU waste and AI slop]
```

### Deploy

```text
You: /deploy devnet
Claude: [Deploys to devnet and records the program ID]
```

Mainnet only when you ask for it, after a preconditions check: `/deploy mainnet`.

### Integrate a protocol

```text
You: Integrate Jupiter swaps into the vault
Claude: [defi-engineer; offers /add-skill jupiter if the pack isn't installed]
```

### Launch a token

```text
You: Create a Token-2022 token with transfer fees
Claude: [token-engineer with the token-extensions skill]
```

### Work through a backlog

```text
You: /crew 41 42
Claude: [Intake, research and decisions, then a plan it waits for you to approve; implementation,
         review and fixes; ends asking you to push the branch and type /ship]

You: /decide
Claude: [Every open question as numbered briefs, plus a decision page: pick, add notes, Copy answers]

You: /parallel /adversarial plan the migration to Token-2022
Claude: [Parallel lanes, each key claim put to a proposer and an adversary]

You: great work, now /rep(/adv(check the fee math) and /adv(check the upgrade path))
Claude: [Both checks run at once; the results land on one HTML report page]

You: /exp rewrite the upload guard, add a CSV export, pick the landing-page palette
Claude: [One line per task: adversarial, parallel or yours, with the reason; runs the first two,
         puts the palette on a decision page]

You: /rundown
Claude: [Decided while you were away, needs your call, in flight, blocked, next]
```

## What you get

### 15 Specialized Agents

| Agent | Use for |
|-------|---------|
| **solana-architect** | System design, account structures, PDAs |
| **anchor-engineer** | Anchor program development |
| **pinocchio-engineer** | CU-optimized native programs |
| **defi-engineer** | DeFi integrations (Jupiter, Kamino and more) |
| **token-engineer** | Token-2022 extensions, token launches |
| **solana-frontend-engineer** | React/Next.js dApp frontends |
| **mobile-engineer** | React Native/Expo mobile dApps |
| **rust-backend-engineer** | Rust backend services |
| **devops-engineer** | CI/CD, monitoring, infrastructure |
| **solana-qa-engineer** | Testing, fuzzing, quality |
| **tech-docs-writer** | Documentation |
| **game-architect** | Solana game design, concept docs |
| **unity-engineer** | Unity/C# with Solana.Unity-SDK |
| **solana-guide** | Learning and tutorials |
| **solana-researcher** | Ecosystem research |

Every agent runs on Opus, whatever your session model ([why](docs/agents-and-commands.md#agents)).

### 54 Slash Commands

**Build:** `/build-program` · `/build-app` · `/build-unity` · `/scaffold`

**Test and quality:** `/test-rust` · `/test-ts` · `/test-dotnet` · `/test-and-fix` · `/audit-solana` · `/audit-infra` · `/product-review` · `/diff-review` · `/profile-cu` · `/benchmark` · `/debug-user-tx` · `/inspect-mint`

**Deploy and migrate:** `/deploy` · `/migrate-web3` · `/generate-idl-client`

**Workflow and setup:** `/quick-commit` · `/pr-description` · `/commit-claude-config` · `/setup-ci-cd` · `/firewall` · `/setup-mcp` · `/add-skill` · `/resync` · `/write-docs` · `/explain-code` · `/plan-feature` · `/update` · `/cleanup` · `/doctor` · `/dream`

**Agent workflow:** `/intake` → `/research` → `/decide` → `/plan-work` → `/implement` → `/review-round` → `/fix-wave` → `/ship`, with `/crew` to chain steps 1 to 7. Modifiers and helpers: `/parallel`, `/adversarial`, `/explore`, `/proceed`, `/rundown`, `/report`, and the short names `/adv`, `/par`, `/rep`, `/res`, `/exp`.

What each one does: [docs/agents-and-commands.md](docs/agents-and-commands.md#commands). How the workflow chains, with a diagram: [the agent workflow](docs/agents-and-commands.md#how-the-agent-workflow-chains).

### Skill packs

Installed by default: `solana-dev`, `auditor-skill`, `colosseum` and `anthropic-skills`. `colosseum` needs one sign-in per machine: `npx @colosseum-org/copilot-connect login` (Node 20+).

Add more when a task needs them. List them all, with which are installed and when to use each:

```text
/add-skill
```

Install by id (a pack you already have says so):

```text
/add-skill jupiter metaplex
```

The full catalog, with each pack's caveats: [docs/skill-packs.md](docs/skill-packs.md).

### MCP servers

On by default (Claude Code asks once before starting them): **Helius** (on-chain data; needs a key), **solana-dev** (official Solana docs), **Context7** (library docs) and **context-mode** (keeps large output out of context; Node 22.5+).

Opt-in through `/setup-mcp`: **Playwright** (browser automation), **Surfpool** (local validator and mainnet fork), **Chainstack** (multi-chain RPC), **Nansen** (wallet intelligence), **Supabase** (your app's Postgres), **Cloudflare** (Workers and DNS) and **Phantom** (a wallet that signs and moves real funds). Read what each exposes first: [docs/configuration.md](docs/configuration.md#optional-mcp-servers).

## Project structure after setup

```
your-project/
├── CLAUDE.md              # Project instructions (from CLAUDE-solana.md)
├── .claude/
│   ├── agents/            # 15 specialized agents
│   ├── commands/          # 54 slash commands
│   ├── skills/
│   │   ├── SKILL.md           # Skill hub: routes each task to the files it needs
│   │   ├── ext/               # Skill packs: core by default, extensions as installed
│   │   │   ├── solana-dev/        # Solana Foundation dev skill (core)
│   │   │   ├── auditor-skill/     # Security audit checklists and vectors (core)
│   │   │   ├── colosseum/         # Colosseum Copilot, startup research (core)
│   │   │   └── ...                # Extensions you add: sendai, jupiter, metaplex, magicblock,
│   │   │                          # helius, alchemy, qedgen, solana-fuzz,
│   │   │                          # solana-game, solana-mobile, cloudflare, vercel, supabase,
│   │   │                          # solana-new, sign-safe, counterparty-gate, get-shit-pretty,
│   │   │                          # community-moderation, position-manager-skill,
│   │   │                          # content-gen-skill, writer-style-skill, frontend-slides,
│   │   │                          # superseo, expo, duckdb, crypto-legal, obsidian-skills,
│   │   │                          # huggingface-skills, dune, circle,
│   │   │                          # knowledge-work, mongodb, elevenlabs, light-protocol,
│   │   │                          # gmgn, redis, resend, pulumi, meteora-invent,
│   │   │                          # playwright-skill, gsap-skills, startup-builder
│   │   ├── extensions.txt     # Extensions this project installed (kept by /update)
│   │   ├── skill-registry.json # Pack tiers and pins, plus the opt-in add-on catalog
│   │   ├── skill-packs/       # Local skill: which pack fits which work
│   │   ├── solana-mobile-qa/  # Local skill: mobile TDD, test plan, dApp Store checklist
│   │   ├── frontend-design/   # anthropic-skills (core), with webapp-testing/
│   │   ├── token-extensions/  # Local skill: Token-2022 extensions
│   │   ├── backend-async.md   # Axum/Tokio patterns
│   │   ├── address-lookup-tables.md  # ALTs, v0 fallback
│   │   ├── keeper-ops.md      # Keepers and cranks
│   │   ├── monitoring.md      # Post-deploy alerts
│   │   ├── csharp-unity-conventions.md  # C#/Unity build and player gotchas
│   │   └── deployment.md      # Deploy workflows
│   ├── reports/           # /decide and /report pages (gitignored)
│   ├── security.json      # Firewall tier in force (Relaxed by default)
│   └── settings.json      # Permissions and hooks, generated from the tier
├── .mcp.json              # MCP servers
├── .safe-ai-skill/        # safe-ai-skill project policy
├── .env.schema            # varlock schema: key names and which are secret (commit it)
├── programs/              # Your Solana programs
├── app/                   # Your frontend
└── ...
```

## Customize

- **Project context:** add a section to `CLAUDE.md` with what every session should know: program IDs, the main token mint, patterns specific to this project.
- **Permissions:** `/firewall <tier>` switches tier. safe-ai-skill, the kit's firewall, follows it at once; the kit's permission block in `.claude/settings.json` is regenerated from the tier, and Claude Code applies it in the running session. Put your own rules in `.claude/settings.local.json`, which `/update` never touches and safe-ai-skill keeps.
- **API keys:** `/setup-mcp`, or edit `.env`. To keep keys in a secret manager, use [varlock](docs/configuration.md#secrets-with-varlock) with the installed `.env.schema`.

## Update

```text
/update
```

The same from your project's root:

```bash
SOLANA_AI_KIT_BRANCH="$(bash .claude/bin/kit-ref.sh)" bash .claude/bin/update.sh
```

`/resync` checks that every link in the skill hub resolves.

## Troubleshooting

| Problem | Fix |
|---------|-----|
| Claude ignores the config | Check `CLAUDE.md` and `.claude/` are at the project root, then restart Claude Code |
| A command or agent is missing | Check the file exists in `.claude/commands/` or `.claude/agents/`; run `/doctor` |
| MCP servers don't connect | Run `/setup-mcp`; check the API keys in `.env` |
| `.claude/skills/ext/` packs are missing or empty | Run `/update`, which fetches the core packs and the extensions you installed (in a fork of the kit repo: `git submodule update --init --recursive`) |
| A skill link points at a missing `ext/` folder | That pack is an extension: `/add-skill <id>` |
| A firewall change didn't apply | Rules load at session start: restart Claude Code |

## Resources

- [README](README.md): overview, screenshots and the full documentation index
- [CLAUDE-solana.md](CLAUDE-solana.md): the project instructions the install writes to `CLAUDE.md`
- [.claude/agents/](.claude/agents/), [.claude/commands/](.claude/commands/), [.claude/skills/](.claude/skills/): every agent, command and skill
- [.mcp.json](.mcp.json): the MCP server configuration
