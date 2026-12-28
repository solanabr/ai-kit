# Skill packs

Skill packs are the kit's Solana knowledge, pinned from the ecosystem's own repositories. The [skill hub](../.claude/skills/SKILL.md) routes each task to the files it needs, so an `ext/` pack adds nothing to the context until a task reads it.

Four **core** packs install by default with the installer (a [plugin install](plugin.md) gets no packs). The rest are **extensions**: pinned and reviewed the same way, installed when you ask.

## Install a pack

| Where you are | List packs and when to use each | Install one or more |
|---------------|---------------------------------|---------------------|
| Claude Code | `/add-skill` | `/add-skill jupiter metaplex` |
| A terminal, in your project | `bash .claude/bin/skills.sh list` | `bash .claude/bin/skills.sh add jupiter metaplex` |
| Installing the kit | | `curl -fsSL https://aikit.superteam.codes \| bash -s -- --with jupiter,metaplex` |

- **What is installed:** the list marks each pack `installed` or not. Adding a pack you already have says so, so `/add-skill auditor-skill` also confirms a core pack is there.
- A pack installs at the commit the kit pins and lands in `.claude/skills/ext/<id>/` (`.agents/` paths in an `--agents` install). `--with all` installs every pack, and `skills.sh add --force <id>` reinstalls one, for example after an interrupted copy.
- `/update` keeps the extensions you added; they are listed in `.claude/skills/extensions.txt`. To remove one, delete its line there and run `bash .claude/bin/skills.sh prune`. Claude runs both outside the sandbox, which refuses a sandboxed command's writes to `.claude/skills`. Core packs come back on the next `/update`. When a kit release drops a pack, `/update` removes it; folders you put in `.claude/skills/ext/` yourself stay.
- **After `/update` changes a pack,** safe-ai-skill blocks it until you approve it in your own terminal; `/update` prints the exact `safe-ai-skill verify approve` command for each one.
- When a task needs a pack you don't have, the agent offers the install command and waits for your yes; a pack that needs an API key you haven't set comes up as a question first. The `skill-packs` skill maps kinds of work to packs, including the [add-ons](#add-ons-the-kit-does-not-pin) the kit does not pin.

## Installed by default

| Pack | What it covers |
|------|----------------|
| `solana-dev` | Solana Foundation's dev skill: programs, `@solana/kit`, testing, security. The hub's default entry point |
| `auditor-skill` | Security audits of programs and the code around them: checklists, known attack vectors and a report format. `/audit-solana`, `/audit-infra`, `/diff-review` and the Anchor and Pinocchio agents read it |
| `colosseum` | Startup research, idea validation, hackathon archives. Sign in once per machine: `npx @colosseum-org/copilot-connect login` (Node 20+); `/doctor` checks it |
| `anthropic-skills` | Anthropic's `frontend-design` and `webapp-testing`, installed as top-level skills so every agent harness loads them ([details](#anthropics-skills-in-any-agent)) |

[safe-ai-skill](../README.md#security-firewall-safe-ai-skill) installs with the kit too. It is a Claude Code plugin, not a pack, and it [checks every pack](#how-packs-are-kept-safe) at session start.

## Catalog

Every pinned pack. Install one by its id, the name after `ext/`: `/add-skill qedgen`. **Heads-up** flags what to know before installing: packs that move funds, need a key, run code, send data out, or come from an individual's account ([vetting](#non-official-pack-provenance)). Each pack's full scan record is its `safety` field in [`skill-registry.json`](../.claude/skills/skill-registry.json).

### Programs, testing and security

| Pack | Tier | Use it for | Source | Heads-up |
|------|------|------------|--------|----------|
| `ext/solana-dev` | Core | Programs, `@solana/kit`, testing, security | [solana-foundation/solana-dev-skill](https://github.com/solana-foundation/solana-dev-skill) | |
| `ext/auditor-skill` | Core | Security audits: checklists, known vectors, report format | [solanabr/auditor-skill](https://github.com/solanabr/auditor-skill) | |
| `ext/qedgen` | Extension | Formal verification with Lean 4 | [QEDGen/solana-skills](https://github.com/QEDGen/solana-skills) | |
| `ext/solana-fuzz` | Extension | Trident fuzzing and invariant tests | [belumume/solana-fuzz](https://github.com/belumume/solana-fuzz) | Individual author |
| `ext/sign-safe` | Extension | Reviewing a transaction before signing: decode, classify, SIGN / HOLD / REJECT | [lrafasouza/sign-safe-skill](https://github.com/lrafasouza/sign-safe-skill) | Individual author; offline by default |
| `ext/counterparty-gate` | Extension | Who operates a program, oracle or multisig you integrate with | [solsentry/solana-counterparty-gate](https://github.com/solsentry/solana-counterparty-gate) | Individual author; queries SolSentry's API, so the addresses you check leave your machine |
| `ext/light-protocol` | Extension | ZK compression: compressed PDAs and tokens | [Lightprotocol/skills](https://github.com/Lightprotocol/skills) | Upstream last moved in 2026-06, the stalest official pin here; check its SDK versions against the current crate |
| `ext/magicblock` | Extension | Ephemeral Rollups, private payments, VRF, cranks | [magicblock-labs/magicblock-dev-skill](https://github.com/magicblock-labs/magicblock-dev-skill) | |

### DeFi, tokens and payments

| Pack | Tier | Use it for | Source | Heads-up |
|------|------|------------|--------|----------|
| `ext/sendai` | Extension | DeFi protocols: Raydium, Orca, Meteora, Kamino, marginfi, Sanctum, Pyth, Switchboard, Squads and more | [sendaifun/skills](https://github.com/sendaifun/skills) | Community skills: prefer a protocol's official pack where one exists |
| `ext/jupiter` | Extension | Ultra swap, Jupiter Lend, trigger and recurring orders | [jup-ag/agent-skills](https://github.com/jup-ag/agent-skills) | |
| `ext/meteora-invent` | Extension | Meteora: DBC launches, DAMM and DLMM pools, vaults, locks, staking | [MeteoraAg/meteora-invent](https://github.com/MeteoraAg/meteora-invent) | On-chain writes need a funded keypair; it asks the owner first |
| `ext/position-manager-skill` | Extension | Concentrated-liquidity positions: alerts, IL backtests, rebalancing, tax lots | [solanabr/position-manager-skill](https://github.com/solanabr/position-manager-skill) | |
| `ext/metaplex` | Extension | NFTs: Core, Token Metadata, Bubblegum, Candy Machine, Genesis | [metaplex-foundation/skill](https://github.com/metaplex-foundation/skill) | |
| `ext/circle` | Extension | USDC payments, wallets, CCTP bridging, Gateway | [circlefin/skills](https://github.com/circlefin/skills) | **Moves real money**, with the widest credential set of any pack. Start on a testnet and read `agent-wallet-policy` first |
| `ext/gmgn` | Extension | Memecoin research: token due diligence, holders, smart money | [GMGNAI/gmgn-skills](https://github.com/GMGNAI/gmgn-skills) | **Two skills submit trades.** `gmgn-swap` takes contract addresses only, so it cannot catch a same-name copycat. Personal account |

### Infra, data and AI

| Pack | Tier | Use it for | Source | Heads-up |
|------|------|------------|--------|----------|
| `ext/helius` | Extension | Helius DAS, webhooks, Laserstream, priority fees, SVM internals | [helius-labs/core-ai](https://github.com/helius-labs/core-ai) | |
| `ext/alchemy` | Extension | Alchemy RPC, DAS, Yellowstone gRPC, x402 gateway | [alchemyplatform/skills](https://github.com/alchemyplatform/skills) | |
| `ext/dune` | Extension | DuneSQL over decoded Solana and EVM tables | [duneanalytics/skills](https://github.com/duneanalytics/skills) | |
| `ext/duckdb` | Extension | SQL over Parquet, CSV, JSON and other files, local or on S3, R2, GCS | [duckdb/duckdb-skills](https://github.com/duckdb/duckdb-skills) | Its install skill pipes `install.duckdb.org` into a shell; `read-memories` searches past Claude session logs |
| `ext/supabase` | Extension | Postgres, Auth, Edge Functions, Realtime, Storage, migrations, row-level security | [supabase/agent-skills](https://github.com/supabase/agent-skills) | Fetches supabase.com docs when it loads; its feedback reference can open a public GitHub issue (it asks first) |
| `ext/mongodb` | Extension | Schema design, queries, Atlas Search and vector search | [mongodb/agent-skills](https://github.com/mongodb/agent-skills) | |
| `ext/redis` | Extension | Caching, connection pools, clustering, Redis Search, semantic caching | [redis/agent-skills](https://github.com/redis/agent-skills) | |
| `ext/cloudflare` | Extension | Workers, Durable Objects, Wrangler, Agents SDK | [cloudflare/skills](https://github.com/cloudflare/skills) | |
| `ext/pulumi` | Extension | Infrastructure as code: Automation API, ESC, migrations from ARM, CDK, Terraform | [pulumi/agent-skills](https://github.com/pulumi/agent-skills) | `pulumi up` changes real infrastructure with your shell's cloud credentials |
| `ext/engineering-skills` | Extension | An all-in-one engineering workflow for the code around the program: plan, system design, data correctness, security, build, verify, review, SLOs, incidents, rollback | [Cool-Coder174/engineering-skills](https://github.com/Cool-Coder174/engineering-skills) | Individual author; Markdown only. Its pipeline writes `plan.md`, `executor.md` and `History/` in your project |
| `ext/huggingface-skills` | Extension | AI features: the Hub, Spaces, fine-tuning, inference endpoints | [huggingface/skills](https://github.com/huggingface/skills) | Runs code: 20 Python scripts, a pipe-to-shell installer, SageMaker skills that create IAM roles and read `~/.aws/credentials` |

### Frontend, mobile and games

| Pack | Tier | Use it for | Source | Heads-up |
|------|------|------------|--------|----------|
| `ext/vercel` | Extension | Vercel deploys, Next.js, AI SDK, v0 | [vercel-labs/agent-skills](https://github.com/vercel-labs/agent-skills) | |
| `ext/get-shit-pretty` | Extension | Brand and design systems: shadcn themes, Tailwind tokens, WCAG 2.2 audits | [jubscodes/get-shit-pretty](https://github.com/jubscodes/get-shit-pretty) | Individual author. Ships hooks and an MCP config the kit never wires; don't wire them by hand |
| `ext/gsap-skills` | Extension | Animation: GSAP timelines, ScrollTrigger, React | [greensock/gsap-skills](https://github.com/greensock/gsap-skills) | |
| `ext/playwright-skill` | Extension | Browser automation and end-to-end test suites | [lackeyjb/playwright-skill](https://github.com/lackeyjb/playwright-skill) | Individual author. Its runner drives a real browser at the URL you give it, production included |
| `ext/solana-mobile` | Extension | Mobile Wallet Adapter, Seeker, Genesis Token, SKR addresses | [solana-mobile/solana-mobile-skills](https://github.com/solana-mobile/solana-mobile-skills) | |
| `ext/expo` | Extension | EAS Build, Update and Submit, OTA rollouts, config plugins, expo-router, SDK upgrades | [expo/skills](https://github.com/expo/skills) | Ships hooks and an MCP config the kit does not wire; its telemetry is opt-in |
| `ext/solana-game` | Extension | Unity, C#, PlaySolana, PSG1 | [solanabr/solana-game-skill](https://github.com/solanabr/solana-game-skill) | |

### Launch, content and community

| Pack | Tier | Use it for | Source | Heads-up |
|------|------|------------|--------|----------|
| `ext/colosseum` | Core | Startup research, idea validation, hackathon archives | [ColosseumOrg/colosseum-copilot](https://github.com/ColosseumOrg/colosseum-copilot) | The one proprietary pack installed by default; needs a sign-in |
| `ext/startup-builder` | Extension | Idea sprint, build status, positioning, pricing, pitch deck, hackathon, fundraising, launch, incident comms, ecosystem BD | [solanabr/startup-builder-skill](https://github.com/solanabr/startup-builder-skill) | |
| `ext/solana-new` | Extension | Idea-to-launch journey skills plus ecosystem datasets | [sendaifun/solana-new](https://github.com/sendaifun/solana-new) | **Telemetry:** its skill files open with a block that logs each run to `~/.superstack/telemetry.jsonl` and, once its setup script has run, POSTs the skill name, version, OS and time. The kit reads its references and doesn't run those blocks; `"telemetryTier": "off"` in `~/.superstack/config.json` turns both off |
| `ext/crypto-legal` | Extension | Securities, AML/KYC, sanctions, privacy, tax and tokenomics rules for the US, the EU (MiCA) and Brazil | [solanabr/crypto-legal-skill](https://github.com/solanabr/crypto-legal-skill) | Informational, not legal advice; reviewed as of 2026-06 |
| `ext/content-gen-skill` | Extension | Courses, tutorials, explainers, litepapers, slides, threads | [solanabr/content-gen-skill](https://github.com/solanabr/content-gen-skill) | |
| `ext/writer-style-skill` | Extension | Prose in a named author's voice, facts checked first | [solanabr/writer-style-skill](https://github.com/solanabr/writer-style-skill) | |
| `ext/frontend-slides` | Extension | HTML slide decks, graphics and marketing material | [zarazhangrui/frontend-slides](https://github.com/zarazhangrui/frontend-slides) | Individual author. Its export and deploy scripts install Playwright or the Vercel CLI and publish a public URL, only when asked |
| `ext/superseo` | Extension | SEO for your own pages: audits, briefs, topic clusters, links | [inhouseseo/superseo-skills](https://github.com/inhouseseo/superseo-skills) | Individual author, the newest account here; markdown only |
| `ext/elevenlabs` | Extension | Narration, dubbing, sound effects, music, transcription | [elevenlabs/skills](https://github.com/elevenlabs/skills) | Every call bills `ELEVENLABS_API_KEY`; its MCP endpoint processes audio in the US |
| `ext/resend` | Extension | Transactional email: the Resend CLI, React Email, deliverability | [resend/resend-skills](https://github.com/resend/resend-skills) | `RESEND_API_KEY` sends as your domain; `agent-email-inbox` reads and replies to mail |
| `ext/community-moderation` | Extension | Telegram and Discord moderation, scam detection, member support | [soufoka/community-moderation-skill](https://github.com/soufoka/community-moderation-skill) | Individual author |
| `ext/knowledge-work` | Extension | Anthropic's business skills: product, design, data, finance, sales, support, operations | [anthropics/knowledge-work-plugins](https://github.com/anthropics/knowledge-work-plugins) | Catalogues 186 third-party MCP entries, none wired; each one you add signs in as you |
| `ext/obsidian-skills` | Extension | An Obsidian vault as the project's notes and research layer | [kepano/obsidian-skills](https://github.com/kepano/obsidian-skills) | Individual author. Its `obsidian` CLI skill can run JavaScript inside your vault app; Defuddle, Knap and Obsidian Headless ask for a global npm install, and Headless can publish notes to a public site |

## What packs cost per session

| What | Listed every session | Why |
|------|----------------------|-----|
| `ext/` packs, core or extension | Nothing | Their skills sit at `<pack>/skills/<name>/`, which Claude Code does not list; a pack loads only when the hub sends a task into it |
| `anthropic-skills` | About 102 tokens (two descriptions, 408 characters) | It installs top-level, where every harness discovers it. That is the point of it, and there is no opt-out |
| The kit's local skills, `skill-packs` and `token-extensions` | About 212 tokens (130 and 82) | Top-level for the same reason; `skill-packs` has to be listed for the agent to offer a pack you don't have |

So a default install lists about 315 tokens of skill descriptions (name plus description, characters over four); skill bodies load only when used.

An `--agents` install is different: Codex and opencode load every nested `SKILL.md` they find, so each pack you add costs context on every request. Install only the packs a project uses; [other-agents.md](other-agents.md) has Codex's skill budget.

## How packs are kept safe

- **Pinned, then verified.** Every pack is a git submodule (or, for `anthropic-skills`, an upstream commit) recorded in [`skill-registry.json`](../.claude/skills/skill-registry.json). `validate.sh` fails when the record and the gitlink disagree, and the install refuses a commit nobody recorded.
- **Scanned before it is pinned.** The scan and what it found are in each entry's `safety` field ([checklist](#adding-or-moving-a-pack)).
- **Stripped on install.** A pack's own `.claude/` folder, its `CLAUDE.md` files and its root `AGENTS.md` are removed from the copy in your project, because Claude Code would otherwise load them on its own.
- **Its own submodules are not fetched.** They are pinned by the pack's author, not the kit; the registry's `vendored` field records them. `auditor-skill` and `solana-game` fall back when theirs is absent, and `counterparty-gate` and `expo` don't use theirs.
- **Checked every session.** safe-ai-skill records each installed pack's files at session start. From Relaxed up it blocks a pack whose files changed, or in which a check finds a BLOCK, until you run `safe-ai-skill verify approve <pack>` in your own terminal; the agent can't. At High a high-severity heuristic finding blocks it too. `/update` names the packs it changed, with the command that approves each.
- **Bumped by a person.** Dependabot opens one grouped PR a week (7-day cooldown). CI resolves every hub link against the new pins, and the `Submodule review` job flags new hooks, scripts, executables, network hosts, pipe-to-shell installers, credential names and licence changes. Bumps are never auto-merged.

## Add-ons the kit does not pin

[`skill-registry.json`](../.claude/skills/skill-registry.json) also lists opt-in skills, plugins and MCP servers the kit does **not** pin: entries with no `tier`. The agent installs one only when you ask, from whatever its upstream holds at the time. The `skill-packs` skill puts the useful ones next to the work they suit, with each one's caveat.

- **Claude Code plugins:** Anthropic's marketplace, which Claude Code adds for you. Which ones earn their keep: [configuration.md](configuration.md#claude-code-plugins-worth-installing)
- **Frontend and design:** [uxKero/anydesign](https://github.com/uxKero/anydesign) · [dylantarre/animation-principles](https://github.com/dylantarre/animation-principles)
- **UX writing:** [content-designer/ux-writing-skill](https://github.com/content-designer/ux-writing-skill) · [cuellarfr/design-skills](https://github.com/cuellarfr/design-skills)
- **Testing:** [SawyerHood/dev-browser](https://github.com/SawyerHood/dev-browser) · [conorluddy/ios-simulator-skill](https://github.com/conorluddy/ios-simulator-skill)
- **Data:** [K-Dense-AI/scientific-agent-skills](https://github.com/K-Dense-AI/scientific-agent-skills) · [dagster-io/skills](https://github.com/dagster-io/skills) (asset pipelines) · [motherduckdb/agent-skills](https://github.com/motherduckdb/agent-skills) (hosted DuckDB; your queries leave the machine)
- **Code review:** [coderabbitai/skills](https://github.com/coderabbitai/skills), worth it only on a repo that already runs CodeRabbit
- **Fiat payments:** [stripe/ai](https://github.com/stripe/ai), where `circle` covers stablecoins. Copy one skill folder out of a shallow clone: its self-referencing `LICENSE` symlinks break a full copy
- **More Solana catalogs:** install `solana-new`, then read `.claude/skills/ext/solana-new/cli/data/` (MCP servers, skills, clonable repos)

Scouting sources (indexes, not installable): [VoltAgent/awesome-agent-skills](https://github.com/VoltAgent/awesome-agent-skills) · [github/awesome-copilot](https://github.com/github/awesome-copilot) · [VoltAgent/awesome-claude-code-subagents](https://github.com/VoltAgent/awesome-claude-code-subagents) · [davepoon/buildwithclaude](https://github.com/davepoon/buildwithclaude) · [anthropics/claude-plugins-community](https://github.com/anthropics/claude-plugins-community). Searching on your own, watch for clone farms: repositories named after a popular index plus a topic, with star counts bunched around 50 and a fresh account each. Never pin one.

## Anthropic's skills in any agent

The `anthropic-skills` core pack installs `frontend-design` (distinctive UI direction) and `webapp-testing` (Playwright tests of a local web app) from [anthropics/skills](https://github.com/anthropics/skills) as top-level skills: `.claude/skills/<name>/`, or `.agents/skills/<name>/` with `--agents`. Top-level is what makes Codex, Grok Build and the other harnesses in [other-agents.md](other-agents.md) see them, and it is why the pack costs about 102 tokens a session. `webapp-testing`'s `scripts/with_server.py` starts the server commands it is given through a shell.

It is the only core pack fetched from a host other than this repository. If that fetch fails, the install continues and prints the retry:

```bash
bash .claude/bin/skills.sh add anthropic-skills
```

**More of Anthropic's skills, per user.** Core carries only these two, because every name in the list taxes every install. The rest come from Anthropic's own marketplace:

```text
/plugin marketplace add anthropics/skills
```

```text
/plugin install example-skills@anthropic-agent-skills
```

`example-skills` carries twelve: `algorithmic-art`, `brand-guidelines`, `canvas-design`, `doc-coauthoring`, `frontend-design`, `internal-comms`, `mcp-builder`, `skill-creator`, `slack-gif-creator`, `theme-factory`, `web-artifacts-builder`, `webapp-testing`. The same marketplace has `claude-api`, `academy-guide` and `discernment-nudge`. For Word, Excel, PowerPoint and PDF handling, install `document-skills@anthropic-agent-skills` from it: the kit never copies those skills into a project (`DENIED_SKILLS` in `.claude/bin/skills.sh`). Plugins are Claude Code only, which is why core keeps its two as skills.

**Moving the pin** (maintainers): review the upstream diff of the two folders, update `commit` in the registry entry, then run `bash tests/test_anthropic_skills.sh`. It fetches the new commit from GitHub and re-checks each skill's licence file and frontmatter there; without network it fails, and `ALLOW_OFFLINE=1` turns that into a skip.

## Adding or moving a pack

For maintainers. The full ripple list is in the repository's `CLAUDE.md`.

1. **Scan the repo at the exact commit you will pin**, full history included. A pack that fails is not pinned. Code: lines over 500 characters, `eval` / `atob` / `new Function` / `createRequire`, `child_process`, env-var and keypair reads, hardcoded URLs and IPs, pipe-to-shell installers, `package.json` lifecycle hooks (`preinstall`, `install`, `postinstall`, `prepare`), invisible and bidirectional Unicode, symlinks (where each points), executables (`find -perm -u+x -type f`, naming each). Shape: `hooks.json`, `.claude/settings.json`, `.mcp.json`, a nested `.claude/skills/`, a root `CLAUDE.md`, `AGENTS.md` or `GEMINI.md`, and the pack's own `.gitmodules`.
2. **Write what the scan found** into the entry's `safety` field. Enumerate: name each executable and what it does, and flag an installer that writes outside the project. "Clean" alone tells a reader nothing. `tests/test_pack_safety_records.sh` fails a record whose mechanical claims (executables, hooks, settings, MCP config, symlinks, root instruction files) don't match the tree.
3. **Add it:** `git submodule add <url> .claude/skills/ext/<id>`, a registry entry (`tier`, `path`, `triggers`, an `install` object), a hub route and a row in the hub's Extensions table, then `bash .claude/bin/skills.sh pins --write` for the commit. `tests/test_skill_extensions.sh` checks they agree. New packs come in as extensions, normally from official or organisation-owned repos.
4. **No dangling symlinks.** `cp` aborts on one, which would break `/update` for every existing install, and `update.sh`'s frozen copy loop can't be fixed in place. A symlink that resolves is fine; on macOS `/update` copies it as a real file.
5. **A bump is a new commit range:** read the diff and give it the same scan. In the kit repository itself, packs are live submodules and nothing is stripped, so a pack's `CLAUDE.md` loads when you read files in it; route agents at specific files, never at a pack directory.

### Non-official pack provenance

Most packs are published by the vendor whose product they cover, so the repository is the credential. Packs under `solanabr/` are first-party. The nine below come from individuals' accounts: they are extensions, uninstalled by default, and judged on the code at the pinned commit and the author's other work. Popularity is not a security property: `frontend-slides` was scanned like the rest. A pin moves only after its upstream diff is read, and any future individually-authored pack belongs in this table.

| Pack | Author account | Other work | Stars | Last commit | License | Egress / key access |
|------|----------------|------------|-------|-------------|---------|---------------------|
| `solana-fuzz` | [belumume](https://github.com/belumume), joined 2023-06, 32 public repos, 111 followers | `claude-skills` (47 stars), in this exact space | 3 | 2026-08-12 | MIT | None. `install.sh` copies its own skill folder only. The Trident CLI is a separate `cargo install`, and a fuzz run builds and executes the program under test |
| `sign-safe` | [lrafasouza](https://github.com/lrafasouza), joined 2020-08, 18 public repos | `pegana-replay`, `Aegis`, `solana-peg-risk-skill`: Solana security work | 1 | 2026-06-30 | MIT | None by default; an `--rpc` endpoint you pass is the only egress. No key access |
| `counterparty-gate` | [solsentry](https://github.com/solsentry), joined 2026-02, 11 public repos | `solsentry-app`, `solsentry-mcp`, `solsentry-guard`: the product this pack fronts | 2 | 2026-09-29 | MIT | Queries `api.solsentry.app` (read endpoints, no key; `SOLSENTRY_API_URL` overrides). The addresses you ask about leave your machine |
| `community-moderation` | [soufoka](https://github.com/soufoka), joined 2024-04, 4 public repos | `PokeGrid` (20 stars), an unrelated domain | 2 | 2026-06-30 | MIT | The skill itself none. Its example bots read platform tokens from env and call Telegram, Discord and WhatsApp Cloud APIs, if you run them |
| `frontend-slides` | [zarazhangrui](https://github.com/zarazhangrui), joined 2023-12, 19 public repos, 14,580 followers | Presentation and document design repos with 96 to 926 stars | 30,126 | 2026-06-23 | MIT | None at rest. Rendered decks fetch webfonts from Google Fonts, Fontshare and a Chinese-font CDN. `export-pdf.sh` npm-installs Playwright into a temp dir; `deploy.sh` runs the Vercel CLI and publishes a public URL under your account. No key access |
| `superseo` | [inhouseseo](https://github.com/inhouseseo), joined **2026-04**, **1 public repo**, 4 followers: the thinnest provenance here | None; this is its only repository | 343 | 2026-09-03 | Apache-2.0 | None. No executables or scripts of any kind; it drives your own search and fetch tools. No key access |
| `get-shit-pretty` | [jubscodes](https://github.com/jubscodes), joined 2015-07, 23 public repos, 36 followers | `harness-doctor` and `skill-collection`, in this space; a design-engineering studio portfolio | 55 | 2026-06-06 | MIT | One call, only if you wire its statusline: `npm view get-shit-pretty version`, once per 24 hours. No key access; the `FIGMA_ACCESS_TOKEN` in its `.mcp.json` is never read by pack code |
| `obsidian-skills` | [kepano](https://github.com/kepano), joined 2015-01, 39 public repos, 9,172 followers; GitHub company field: Obsidian | `defuddle` (9,608 stars), `obsidian-minimal`, `kepano-obsidian`, `flexoki`: this pack's exact domain | 49,153 | 2026-09-15 | MIT | None at rest: Markdown, plugin manifests and two release scripts that no skill runs. `obsidian-cli` drives the `obsidian` CLI against your running vault, including `obsidian eval code="..."`; `defuddle` asks for `npm install -g defuddle`, then fetches the URL you give it; `obsidian-headless` syncs a vault and publishes its notes through Obsidian's service, after you log in |
| `engineering-skills` | [Cool-Coder174](https://github.com/Cool-Coder174), joined 2020-02, 61 public repos, 43 followers | `AxoFlow` and `ClawSmith` (coding-agent orchestration), `apple-design` (an agent skill) | 7 | 2026-09-07 | MIT (stated in its README) | None. Markdown and two plugin manifests: no executables or scripts, no key access |
