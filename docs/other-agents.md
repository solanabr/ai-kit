# Use with Codex, Grok Build and other agents

The kit's skills are [Agent Skills](https://agentskills.io) folders, which most coding agents load. Pick the install by where your agent looks, and check the last column before you rely on a firewall tier: only Claude Code enforces one.

| Agent | Install | It reads | Enforces the [firewall tier](firewall.md)? |
|-------|---------|----------|--------------------------------------------|
| Claude Code | `install.sh` (default) | `CLAUDE.md`, `.claude/`, `.mcp.json` | **Yes.** safe-ai-skill's hooks and sandbox, and the kit's permission rules |
| Claude Code | [plugin](plugin.md) | The plugin's agents, commands, skills, MCP servers and hooks | **No kit tier.** safe-ai-skill at your own tier; [what still holds](#claude-code-plugin-install-what-is-enforced) |
| Grok Build | default (`--agents` works too) | Claude Code's files, plus `AGENTS.md` and `.agents/skills/`, once you trust the folder | **Partly.** The kit's permission rules, and safe-ai-skill's hooks where the plugin is enabled for Grok (from Grok 1.0.106 the kit's install doesn't enable it there). No sandbox. [Caveats](#grok-build) |
| Codex | `--agents` | `AGENTS.md`, `.agents/skills/` | **No.** File reads cannot be gated at all. [Details](#codex) |
| Cursor, GitHub Copilot, Gemini CLI, opencode and other Agent Skills clients | `--agents` | `AGENTS.md`, `.agents/skills/` | **No.** Instructions only: the house rules are a request, not a boundary |

The `--agents` install command is in [install.md](install.md#codex-opencode-and-other-agents).

## Claude Code plugin install: what is enforced

A plugin's `plugin.json` `settings` object honors only `agent` and `subagentStatusLine`, so its `permissions` and `sandbox` keys are dropped at load. The kit plugin depends on safe-ai-skill, so installing it installs the firewall too, without a kit tier.

**What still holds:** safe-ai-skill's hooks, at the tier you set for it (Relaxed by default): credential stores, key files and shell history, git, `gh`, publishing, data leaving the machine, MCP value moves, the supply-chain check and redaction. Its sandbox comes once you agree to it: the first session offers it in one line, and `safe-ai-skill firewall apply` turns it on.

**What is missing**

- **The kit tier,** which `/firewall` keeps in `.claude/security.json` and writes into the project's `.safe-ai-skill/policy.yaml` (`tier:`), and the kit's own few rules (the hook-script deny, `chmod 777`, `chown`, `defaults`, the `.safe-ai-skill/` deny, the `.claude/bin/` deny at Medium and High, Medium's `bash -c`, High's `.git/config` fence).
- **safe-ai-skill's Solana rules, until you turn them on.** They are a safe-ai-skill setting, off by default. A full install turns them on with `solana: on` in the project's `.safe-ai-skill/policy.yaml`, which a plugin install does not write. Put `solana: on` in `~/.safe-ai-skill/policy.yaml` (or the project's `.safe-ai-skill/policy.yaml`) to get the on-chain gates: cluster resolution, mainnet and irreversible actions, spend caps and grants. safe-ai-skill says so once, at the first session in a project that looks like Solana work. Key files, the wallet included, are protected either way.

## Grok Build

Grok reads Claude Code's `.claude/settings.json` for hooks and permission rules and maps Claude's tool names, but Claude Code's sandbox doesn't apply: Grok's sandbox is its own. It also runs the hooks of the Claude Code plugins enabled for it, safe-ai-skill's included. safe-ai-skill then judges each Grok call as it judges the same Claude Code call, and Grok asks as Claude Code does. That support is experimental in safe-ai-skill: it follows Grok's documented hook payloads and has not been run in a live Grok session ([safe-ai-skill on Grok Build](https://github.com/solanabr/safe-ai-skill/blob/v1.3.10/docs/adapters.md#grok-build-experimental)).

- **From Grok 1.0.106, the kit's install doesn't turn safe-ai-skill on for Grok.** The kit installs the plugin at project scope, which doesn't reach Grok 1.0.106 or later. Grok runs it from a user-scope install enabled in `~/.claude/settings.json` (what safe-ai-skill's own `install.sh` does), or, once you have answered Grok's `/import-claude`, from `enabled = ["safe-ai-skill"]` under `[plugins]` in `~/.grok/config.toml` ([turning it on](https://github.com/solanabr/safe-ai-skill/blob/v1.3.10/docs/adapters.md#turning-it-on-for-grok)). `safe-ai-skill doctor` says whether Grok loads it. Without it, the kit's decision-record hooks are the only hooks that run.
- **What safe-ai-skill doesn't cover there** ([not covered](https://github.com/solanabr/safe-ai-skill/blob/v1.3.10/docs/adapters.md#not-covered-grok)): Grok has no `PermissionRequest`, `ConfigChange`, `FileChanged` or `UserPromptExpansion` hook; safe-ai-skill's sandbox block doesn't apply, and Grok's own sandbox is off by default; confirmation codes work only in Claude Code.
- **The kit's hooks are fail-open.** Grok sends camelCase JSON (`toolInput`) where Claude Code sends `tool_input`. The kit's hooks read both, but one that errors or prints malformed output permits rather than blocks. safe-ai-skill answers a crash of its engine with a deny or an ask, as under Claude Code, but a Grok before 1.0.106 runs a call whose safe-ai-skill hook can't start.

Per the [Grok Build docs](https://docs.x.ai/build/features/project-rules):

- **Trust the folder first** (`/hooks-trust` or `grok --trust`), or it loads no project instructions and no project skills, and in an interactive session it runs no hooks, safe-ai-skill's included.
- **The instruction file must not be gitignored.** Grok skips an instruction file that `.gitignore` lists, so neither install mode puts `CLAUDE.md` or `AGENTS.md` in the kit's ignore block, and `/update` takes it out of the block an older install wrote. Skills load either way. CI checks this against a pinned Grok.
- **Check what it loaded:** `grok inspect` (add `--json`) prints the instruction files, skills, hooks and MCP servers it resolved, without starting a session. In an untrusted folder it reports nothing and still exits 0, so check the `Project trusted` line first.
- **Under `--agents`, Grok gets none of the kit's hooks or permission rules:** it reads them from `.claude/settings.json`, which an `--agents` install doesn't write. safe-ai-skill's hooks still run where the plugin is enabled for Grok.

## Codex

- **No file-read gate.** Even with hooks wired up, Codex's PreToolUse coverage is `Bash`, `exec_command` and `apply_patch`. There is no `Read` tool to gate, and Codex's own docs call hooks "a useful guardrail, not a complete enforcement boundary".
- **About 45 skills fit.** Codex splits one shared description budget (about 22,000 characters) across every skill it registers, its built-ins and your user-level skills included, and cuts each description to its share without a marker. Far enough past that it lists bare names and then drops skills, so it can't route to them ([#212](https://github.com/solanabr/ai-kit/issues/212)). The count is of `SKILL.md` files, not packs: a default install registers 8; `helius`, `solana-mobile`, `light-protocol` and `jupiter` together bring it to 42 with every description whole; `sendai` alone ships 49, which takes an install to 57 with 11 cut.
- `skills.sh add`, `/update` and `install.sh --agents` warn once an `--agents` install passes 45. To remove an extension, delete its line from `.agents/skills/extensions.txt` and run `bash .agents/bin/skills.sh prune`.

opencode has no budget and truncates nothing, so every description it finds loads in every session: about 95 KB (~24k tokens) with every extension installed. Install only the extensions a project uses.

**A skill shipped twice in one pack registers once.** Codex and opencode find `SKILL.md` at any depth, and some packs (alchemy, mongodb, redis) ship each skill under both `skills/` and `plugins/<p>/skills/`. In an `--agents` install, `skills.sh add`, `/update` and `install.sh` remove a copy whose files are byte-identical to another copy of that name in the same pack, keeping the one a kit file links to, else the shallowest. Different skills that share a name (`helius` in both the `helius` and `sendai` packs) are kept, and the kit warns about them once, and again only when that set changes; `bash .agents/bin/skills.sh duplicates` lists them.

## safe-ai-skill on Codex and opencode

The kit installs safe-ai-skill only as a Claude Code plugin, but safe-ai-skill also ships an experimental [Codex adapter](https://github.com/solanabr/safe-ai-skill/blob/v1.3.10/docs/adapters.md#codex-cli-adapter-experimental) and [opencode plugin](https://github.com/solanabr/safe-ai-skill/blob/v1.3.10/docs/adapters.md#opencode-plugin-experimental) that run its engine on those agents' tool calls: its on-chain, secrets, exfiltration, download-and-run and MCP gates on shell commands and MCP calls, and under opencode on the read and write tools too.

- Both need its standalone CLI (its own `install.sh`), and every `ask` becomes a deny, because neither agent can prompt from a hook.
- Codex still has no `Read` tool to gate, and opencode's `webfetch` is ungated.
- Neither makes the kit's tier apply: an `--agents` install has no `security.json` and no `.safe-ai-skill/policy.yaml`, so safe-ai-skill runs at its own tier, Relaxed unless you set another.

To vet an add-on from any agent, use its CLI: `npx @stbr/safe-ai-skill add skill|mcp <source>`.

## Notes on `--agents` installs

- **No `settings.json`, `security.json`, `bin/firewall.sh` or `/firewall`.** Permission rules, the sandbox and the `hooks` block are Claude Code's format, and nothing that reads `.agents/` would enforce them, so a copy there would read as policy in force without being any. `/update` and a re-install delete one an older install wrote, unless `.agents/` is a symlink to `.claude/`, where the file is Claude Code's live one. The guard scripts still land in `.agents/hooks/`; wiring them into Codex's `.codex/hooks.json` is up to you, with the coverage limits above.
- **A regular and an `--agents` install can sit side by side**, and converge to the same files whichever runs first. Only Claude Code sessions are governed: a Codex or opencode session in the same project works on the same repo, keys and clusters under none of the rules. `/doctor` names this when it finds both.
- **Gemini CLI** reads `GEMINI.md` unless you add `AGENTS.md` to `context.fileName` in its `settings.json`.
- **CI** pins Codex and Grok Build and gates every change on both discovering an `--agents` install (`agents-mode-clients` in `.github/workflows/ci.yml`). The other clients read the same files, but nothing proves it on each commit.
