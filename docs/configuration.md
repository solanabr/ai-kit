# Configuration

MCP servers, API keys, Claude Code plugins, and the settings you control. `/setup-mcp` walks you through the first two.

## MCP servers

Four servers are on by default in `.mcp.json`. Claude Code asks once per project before it starts them.

| Server | Gives the agent | Needs |
|--------|-----------------|-------|
| **Helius** | RPC, DAS, parsed transactions, webhooks, priority fees, token and NFT data | `HELIUS_API_KEY` ([API keys](#api-keys)) |
| **solana-dev** | Solana Foundation's docs, guides and API references (remote) | Nothing |
| **Context7** | Up-to-date library documentation | Nothing |
| **context-mode** | Keeps large tool output out of the context window | Node 22.5+ |

**context-mode also runs code.** Its `ctx_execute` tools run shell, Python, JavaScript and more in a subprocess outside the OS sandbox. safe-ai-skill checks those payloads as it checks shell commands. Relaxed allows the executor; Medium and High refuse the executor and indexer tools by name and keep search and stats. The only way to drop the executor at Relaxed is to remove the server from `.mcp.json`, which drops the compression too. [What the gating does not cover](firewall.md#what-the-tiers-do-not-do).

### Optional MCP servers

| Server | Gives the agent | Watch out |
|--------|-----------------|-----------|
| [Playwright](#playwright) | Browser automation for dApp testing | Tier-dependent tool denies; bypasses egress rules at Off and Relaxed |
| [Chrome DevTools](#chrome-devtools) | Performance traces and Core Web Vitals from a running page | Acts in a real Chrome, signed-in sessions included |
| [Surfpool](#surfpool) | Local validator and mainnet-fork control | Needs the `surfpool` CLI |
| [Chainstack](#chainstack) | Multi-chain RPC platform control | Most tools need a key |
| [Nansen](#nansen) | Wallet and token intelligence | Needs a key; about 50 tool schemas every session |
| [Supabase](#supabase) | The Postgres behind an indexer or dApp | Write access is an unrestricted SQL channel |
| [Cloudflare](#cloudflare) | Workers, KV, R2, D1, DNS and Queues | One tool reaches the whole Cloudflare API |
| [Phantom](#phantom) | A wallet: signing, swaps, payments, perps | Moves real funds |

Each command below adds the server for you in this project. `/setup-mcp` offers the same list.

**Keep keys out of `.mcp.json`.** Adding `--scope project` shares a server through `.mcp.json`, which `/commit-claude-config` commits. Never add it to a command that carries a key in a header (Chainstack, Nansen, Cloudflare): the key would be committed with it. To share such a server, write the header with a variable in single quotes, for example `--header 'NANSEN-API-KEY: ${NANSEN_API_KEY}'`, and set the variable in the environment Claude Code starts with.

#### Playwright

```bash
claude mcp add playwright -- npx -y @playwright/mcp@latest --headless
```

Needs a browser Playwright can launch. `browser_run_code_unsafe` runs arbitrary code in the Playwright process, `browser_network_request` is an arbitrary HTTP client, and `browser_evaluate` runs JavaScript in the page: Medium and High deny the first two, and High also the third. Navigating, snapshots, clicking and typing work at every tier. The kit's hooks don't cover this server, so at Off and Relaxed it bypasses the egress rules. The denies match the server *name*, so keep it `playwright`.

#### Chrome DevTools

```bash
claude mcp add chrome-devtools -- npx -y chrome-devtools-mcp@1.10.1
```

Google's server for real performance traces and Core Web Vitals. It drives a Chrome instance, so it reads and acts on whatever that browser can reach, including any session you are signed into: use it for performance work against a local dev server. No tier denies its tools by name.

#### Surfpool

```bash
claude mcp add surfpool -- surfpool mcp
```

Needs the `surfpool` CLI on your `PATH`: `brew install txtx/taps/surfpool`, or `curl -sL https://run.surfpool.run/ | bash`.

#### Chainstack

```bash
claude mcp add --transport http chainstack https://mcp.chainstack.com/mcp
```

Five read-only tools (docs search, platform status, pricing) answer without a key. Node deployment, project management and testnet funding need one from the [Chainstack console](https://console.chainstack.com/user/settings/api-keys), added as `--header "Authorization: Bearer <key>"`. Every tool is listed either way, so a keyless install looks complete and fails at the call.

#### Nansen

```bash
claude mcp add --transport http nansen https://mcp.nansen.ai/ra/mcp --header "NANSEN-API-KEY: <key>"
```

It answers nothing without a key; a free account works within its credit limits, and premium data needs a paid plan. It loads about 50 tool schemas into every session, so attach it for analytics work and remove it after.

#### Supabase

```bash
claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?read_only=true&project_ref=<ref>"
```

Read-only and one project, as written. Sign in through the flow the server starts (`/mcp` shows it); nothing answers before you do.

- `read_only=true` hides the 12 write tools and runs `execute_sql` in a read-only Postgres session. `project_ref=<ref>` drops the `account` tool group, and with it cross-project reach and `create_project`. Drop either when you need write access or account-level reach.
- **With write access, `execute_sql` is an unrestricted SQL channel** into the app's database (`DROP`, `DELETE`, `TRUNCATE`), and `apply_migration` is the same with DDL. Don't point it at production. `create_project` and `create_branch` spend money; preview branches bill hourly on paid plans until deleted.
- **Copy the URL exactly:** `https://mcp.supabase.com/api/mcp` is a documentation page, not the server, and it returns HTML rather than an error.
- **Prefer this HTTP form.** The stdio form (`npx -y @supabase/mcp-server-supabase@latest --read-only --project-ref=<ref>`) needs `SUPABASE_ACCESS_TOKEN`, an account-wide token that `--project-ref` does not narrow.
- For documentation only, `?features=docs` narrows the server to docs, or install the `supabase` skill pack, which needs no credential.

#### Cloudflare

```bash
claude mcp add --transport http cloudflare https://mcp.cloudflare.com/mcp --header "Authorization: Bearer <token>"
```

Three tools cover the whole Cloudflare API: `docs` searches documentation, `search` finds endpoints, and `execute` runs code that calls them, deploying Workers and editing DNS included. That costs about 1,100 tokens; `?codemode=false` registers a tool per endpoint, about 244,000 tokens, so don't use it.

- **The token is the boundary.** `execute` reaches whatever the token reaches. [Create a token](https://dash.cloudflare.com/profile/api-tokens) scoped to the zone or account resources you want reachable; for an account token, add `Account Resources : Read` so the server can find the account ID. Without `--header` it uses OAuth, where you pick permissions on Cloudflare's consent screen.
- **Firewall:** High denies `mcp__cloudflare__execute` by name and keeps `docs` and `search`. Below High no rule names it and the kit's hooks don't see this server. Keep the name `cloudflare` so High's rule matches.
- Tokens with Client IP Address Filtering are not supported. Results are capped at about 6,000 tokens unless you add `?truncateToolResult=false`.
- The `cloudflare` skill pack helps write Worker code; this server changes what is deployed.

#### Phantom

```bash
claude mcp add phantom -- npx -y @phantom/mcp-server
```

It acts on funds. Of its 29 tools, `solana_sign`, `solana_send`, `evm_sign` and `evm_send` land signed transactions, and `buy`, `pay`, `transfer`, `wallet_rebalance`, `withdraw_from_hyperliquid_spot` and nine `perps_*` tools move real funds. `phantom_login` keeps the session on disk, so no key sits in a config file and Phantom itself doesn't ask again before a trade. No tier denies its tools by name and the kit's own hooks don't see this server. While safe-ai-skill is enabled, it asks before every one of its tools at Relaxed and Medium, reads included, and denies them at High ([who enforces what](firewall.md#who-enforces-what)). Fund the wallet only with what you are willing to let the agent spend.

## API keys

`/setup-mcp` asks for each key and appends it to `.env`, never to `.mcp.json`; it never reads `.env` back. `HELIUS_API_KEY` is the only key an MCP server reads; the others in `.env.example` serve skill CLIs.

- **Getting keys to the Helius server.** `.mcp.json` passes it `${HELIUS_API_KEY:-}`, which Claude Code fills from the environment it starts with. Start Claude Code with your `.env` loaded, for example through varlock (below), or export the key in your shell before running `claude`.
- **Below Medium, the agent can read `.env`.** At Off and Relaxed the project's `.env` is readable by design, and a value it reads goes into the transcript. safe-ai-skill denies it from Medium. Keep private keys in keypair files rather than `.env`: the default wallet is closed to the Read tool at every tier, and safe-ai-skill closes project keypairs.

### Secrets with varlock

Recommended, not required. [varlock](https://varlock.dev) checks `.env` against a schema and can pull values from a secret manager instead of a plaintext file.

The install writes **`.env.schema`**: every key the kit uses, with its purpose, type and whether it is secret, and no values. Commit it; an agent can read it to learn what the project expects without opening `.env`. If your `.gitignore` ignores `.env*` (create-next-app's does), add `!.env.schema` below that line. `/update` appends new kit keys to `.env.example`, `.env` and `.env.schema`, and never overwrites an existing schema.

Install varlock as a dev dependency (`npm i -D varlock`, Node 22.3+) or as its [standalone binary](https://varlock.dev/getting-started/installation/), then validate `.env`:

```bash
varlock load
```

and start Claude Code with the values:

```bash
varlock run --inject vars -- claude
```

- **`varlock load`** prints secrets redacted and fails on a bad or missing required value. A key that appears only in `.env` counts as required, so an empty leftover such as `COLOSSEUM_COPILOT_PAT=` fails the load: delete it, or declare it in the schema with `@optional`.
- **`varlock run --inject vars -- claude`** puts the validated values in Claude Code's environment, where `.mcp.json` reads them. With a [varlock plugin](https://varlock.dev/plugins/overview/) for 1Password, a cloud secret manager or the macOS keychain, the values never sit in a plaintext `.env`. Keep `--inject vars`: plain `varlock run` also sets `__VARLOCK_ENV`, a JSON copy of every value.

**Neither hides a value from the agent.** Every command the agent runs inherits the values, and where varlock is installed the agent can run `varlock printenv <KEY>`, a read safe-ai-skill doesn't see. To keep a key out of the agent's shell, give it only to the server that needs it: varlock's [Claude Code guide](https://varlock.dev/guides/ai-tools/claude/#local-stdio-servers-wrap-the-command) wraps a stdio server's command in `varlock run --filter <KEY> --inject vars`. Then remove that key from the server's `env` block in `.mcp.json`, since an inherited empty value would override it.

**`varlock proxy run -- claude`**, an early preview, goes further: the agent sees placeholders, and the proxy swaps the real value in on the wire toward the hosts each key is bound to. The shipped schema binds nothing, so bind each key you use first; for Helius, put `# @proxy(domain=["*.helius.xyz", "*.helius-rpc.com"], substituteIn=["query:api-key"])` on the line above `HELIUS_API_KEY=`. It intercepts HTTP/1.1 only (WebSockets and gRPC fail on a bound host), it is not a sandbox, and it is untested behind Claude Code's sandbox network proxy. Read [its limitations](https://varlock.dev/guides/proxy/#limitations) and pin the varlock version before relying on it.

**safe-ai-skill and the env files.** safe-ai-skill lets the agent read the env templates, `.env.schema` among them, and treats the project's `.env` by firewall tier. If you edited `.safe-ai-skill/policy.yaml` and gave it your own `secrets.allow_read_globs` list, include `"**/.env.schema"`: a list replaces safe-ai-skill's default. `/update` names it when yours leaves it out.

varlock sends anonymous usage telemetry by default; `varlock telemetry disable`, `VARLOCK_TELEMETRY_DISABLED=true` or `DO_NOT_TRACK=1` turns it off.

## Claude Code plugins worth installing

A plugin can carry hooks, MCP servers, agents, commands and skills, all running with your user permissions outside the sandbox. Check two costs before installing one: a `SessionStart` hook runs every session whether or not you use the plugin, and every description it registers is listed in every session.

Install from `claude-plugins-official`, which Claude Code adds on first run, so install by name:

```text
/plugin install rust-analyzer-lsp@claude-plugins-official
```

Every external entry there is pinned to a commit Anthropic reviewed; an author's own marketplace usually follows its default branch. Read the `@marketplace` suffix, not just the plugin name: Anthropic's separate community marketplace lists look-alike names from unknown accounts (eight more contain "superpowers"). memsearch is the exception below: it is published only in Zilliz's own marketplace.

### Standard plugins

Part of a normal setup, added after the kit. Install each language server first (`rustup component add rust-analyzer`, `npm i -g typescript typescript-language-server`, a C# server such as `csharp-ls`); Claude Code offers the matching plugin once the binary is on your `PATH`, and you can skip languages you don't write:

```text
/plugin install rust-analyzer-lsp@claude-plugins-official
```

```text
/plugin install typescript-lsp@claude-plugins-official
```

```text
/plugin install csharp-lsp@claude-plugins-official
```

Then [memsearch](#persistent-memory-memsearch), below.

| Plugin | What it gives a Solana project | Standing cost per session (approx.) |
|--------|-------------------------------|-------------------------------------|
| `rust-analyzer-lsp`, `typescript-lsp`, `csharp-lsp` | Go-to-definition, references, real types and compiler diagnostics for programs, the client and Unity (C#) | None |
| `memsearch` | Recall over your project's history: decisions, dead ends, live program IDs. Local, no key. Recall stops at Medium and High | 4 hooks and 3 skills: 400 tokens, plus a preview of recent memory at session start |

### Optional plugins

| Plugin | What it gives a Solana project | Standing cost per session (approx.) |
|--------|-------------------------------|-------------------------------------|
| `code-review` | A second review pass with confidence-scored findings for generic correctness; `/diff-review` and `/audit-solana` cover the Solana bug classes | 1 command: 6 tokens |
| `session-report` | An HTML report of tokens, cache efficiency, subagents and skills, from your local transcripts | 1 skill: 38 tokens |
| `skill-creator` | Writing, evaluating and benchmarking skills of your own | 1 skill: 80 tokens |
| `mcp-server-dev` | Designing an MCP server for your own indexer or RPC | 3 skills: 336 tokens |
| `superpowers` | TDD, systematic debugging, brainstorming and plan-execution discipline | **1,450 tokens**: a `SessionStart` hook re-injects about 800 tokens on every start, `/clear` and compaction, plus 15 skill descriptions |
| `plugin-dev` | Hooks, MCP, commands and agents for authoring plugins | **1,676 tokens** (7 skills, 3 agents): install while authoring, remove after |

`superpowers` is an external entry, not Anthropic-authored. `npm install superpowers` is an unrelated package; the plugin is the only route.

### Left out, and why

| Plugin | Why not |
|--------|---------|
| `hookify` | Its own hooks gate tool calls from markdown rules, which is the firewall's and safe-ai-skill's job. Two policies on the same events, with no precedence |
| `security-guidance` | Hooks on every prompt, edit and commit, and a first-run venv install, looking for web bug classes (XSS, SSRF) rather than the ones that break a Solana program |
| `claude-security` | 9 agents, about 570 tokens a session, for ground `/audit-solana`, `/audit-infra` and the `auditor-skill` pack already cover |
| `code-modernization` | Built for legacy estates; a `SessionStart` telemetry hook and about 860 tokens of descriptions |
| `explanatory-output-style`, `learning-output-style` | Inject about 254 and 758 tokens at every session start; `solana-guide` teaches on demand instead |
| `pr-review-toolkit`, `commit-commands`, `claude-md-management`, `frontend-design` | Restate what the kit ships: `/diff-review`, `/quick-commit`, the `CLAUDE.md` learning protocol with `/dream`, and the `frontend-design` skill the `anthropic-skills` pack already installs |
| The `external_plugins/` wrappers | MCP servers in plugin form; `claude mcp add` gets the same server without another publisher. The `context7` and `playwright` wrappers would give you a second copy of a server the kit already configures or offers |

## Persistent memory: memsearch

[memsearch](https://github.com/zilliztech/memsearch) gives the agent recall over your project's history, so a session doesn't start cold. It is a Claude Code plugin, not an MCP server.

```text
/plugin marketplace add zilliztech/memsearch
```

```text
/plugin install memsearch
```

Then **restart Claude Code**: the plugin activates only after a restart.

- **No key, no account, no backend.** It stores memory in a local Milvus Lite file (`~/.memsearch/milvus.db`) and embeds with ONNX `bge-m3` on your CPU.
- **First launch downloads a ~558 MB model** from Hugging Face.
- **Check it works** after a few conversations: daily markdown files appear in `.memsearch/memory/`. They are plain markdown you can read, edit and commit; the index is a cache rebuilt from them. The install keeps `.memsearch/` out of git.
- **Recall** with `/memory-recall <question>`, or just ask; the skill runs itself when a question needs history.
- **Tiers:** recall works at Off and Relaxed. Medium and High deny `bash -c`, which its set-up line uses, so recall stops there ([why](firewall.md#permissions-and-safety-gates)).
- For memory shared across machines or a team, point it at Zilliz Cloud (managed, free tier) or a self-hosted Milvus.

An older install may still list a `memsearch` server in `.mcp.json`; that package was never published, so it never started. `/doctor` flags it and `/update` removes it.

## Decision numbering

How the decisions and questions brought to you are numbered, the closing Open list included, so you can answer by number. The setting is the word after `Decision numbering:` in your project's `CLAUDE.md` (`AGENTS.md` in an `--agents` install):

| Value | Numbering |
|-------|-----------|
| `increasing` (default) | One sequence for the whole conversation. A new item takes the next unused number, an open one keeps its number every time it is restated, and an answered or dropped number is never reused, so "7 yes" means the same item whichever message you answer. Open items are listed in ascending order |
| `reset` | From 1 in each message |

Change the word and restart Claude Code. To set it for yourself rather than the project, put a line of your own, such as `Decision numbering: reset`, in `CLAUDE.local.md` or `~/.claude/CLAUDE.md`: it overrides the project's. `/decide`, `/adversarial`, `/rundown`, `/report` and `/review-round` follow the same line, and number increasing where there is none, as in a plugin install. `/update` never rewrites your `CLAUDE.md`, so a project installed before this setting gets the line by merging the `CLAUDE.md.upstream` that `/update` leaves beside it.

## Settings the kit leaves to you

`.claude/settings.json` holds the kit's part of the security policy: its allow list and its few deny rules (generated from the [firewall tier](../README.md#firewall-tiers), so change them with `/firewall`), the hooks, attribution, and the `stbr` marketplace that provides safe-ai-skill, which writes the sandbox into `.claude/settings.local.json` ([firewall.md](firewall.md)). The hooks are the session banner (which also tells Claude the RPC host, the wallet and the tier) and the [decision-record hooks](decisions.md#how-it-reaches-agents).

Everything else is yours. Set it with the command shown, or in `.claude/settings.local.json`, which `/update` never touches:

| Setting | How |
|---------|-----|
| Effort | `/effort` |
| Agent teams | `{"env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}}`; see [agent teams](agents-and-commands.md#agent-teams) |
| Code intelligence | The LSP plugins above; nothing in `settings.json` |
| MCP auto-approval | `"enableAllProjectMcpServers": true` skips the approval prompt for every server in `.mcp.json`, including one a later pull adds |
