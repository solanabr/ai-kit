# Use with Codex, Grok Build and other agents

The kit's skills are [Agent Skills](https://agentskills.io) folders, which most coding agents load. Pick the install by where your agent looks, and check the last column before you rely on a firewall tier: only Claude Code enforces one.

| Agent | Install | It reads | Enforces the [firewall tier](firewall.md)? |
|-------|---------|----------|--------------------------------------------|
| Claude Code | `install.sh` (default) | `CLAUDE.md`, `.claude/`, `.mcp.json` | **Yes.** Permission rules, sandbox and hooks all apply |
| Claude Code | [plugin](plugin.md) | The plugin's agents, commands, skills, MCP servers and hooks | **No tier.** Hooks only; [what still holds](#claude-code-plugin-install-what-is-enforced) |
| Grok Build | default (`--agents` works too) | Claude Code's files, plus `AGENTS.md` and `.agents/skills/`, once you trust the folder | **Hooks only, and partly.** [Caveats](#grok-build) |
| Codex | `--agents` | `AGENTS.md`, `.agents/skills/` | **No.** File reads cannot be gated at all. [Details](#codex) |
| Cursor, GitHub Copilot, Gemini CLI, opencode and other Agent Skills clients | `--agents` | `AGENTS.md`, `.agents/skills/` | **No.** Instructions only: the house rules are a request, not a boundary |

The `--agents` install command is in [install.md](install.md#codex-opencode-and-other-agents).

## Claude Code plugin install: what is enforced

A plugin's `plugin.json` `settings` object honors only `agent` and `subagentStatusLine`, so its `permissions` and `sandbox` keys are dropped at load. You get hooks and nothing else: no file fence, no sandbox, no egress denylist.

**What still holds**

- **The kit's two guards.** On mainnet, and on a cluster it cannot identify, the on-chain guard refuses the irreversible set and a transfer of SOL, and asks before any other write; the egress guard refuses a recursive `rm` aimed at a root, home or project directory, `kill -1` and killing a peer agent by name, and gates publishing, secrets sent to the network, `git config` keys that run a program, and `git -c`.
- **safe-ai-skill**, which the plugin installs as a dependency: among its gates, a nested `claude` with a policy-weakening flag behind a package runner or named by path, the Read and Grep tools on `gh`'s host file, and the commands inside a `sh -c` or `bash -c` string. In a plugin install it is the only layer for those.

**What is missing**

- **Every permission rule**, so every deny the full install relies on: the git transport overrides, `gh issue delete`, `gh repo delete`, the `git config alias.<name>` deny, `git --config-env`, `git reflog delete` and `drop`, the `git -C` destructive twins, `claude mcp add`, `claude setup-token`, the `rm` rule over the files inside `.git`, and High's fence over `.git/config` and `.git/hooks/`.
- **The tier.** Tier-varying gates read `.claude/security.json`, which a plugin install lacks, so they act as at Relaxed: a publish asks, while force push, `gh pr merge`, High's history-rewrite prompt and a write to devnet, testnet or a local validator stay silent.
- **The MCP tool-name denies.** The hooks still pattern-check `context-mode`'s payloads, but Medium and High's denies on its executors need a permissions block, Playwright's `browser_run_code_unsafe`, `browser_network_request` and `browser_evaluate` are ungated at every tier, and the MCP egress check finds no domain list in `settings.json`, so it stays silent.

**A git-gate inversion to know about.** Two egress-guard passes fire only on the *prefixed* spelling, a destructive subcommand or `--config-env` behind another git-level option, because in a full install a deny rule already covers the plain spelling. In a plugin install that rule is absent, so `git --no-pager clean -fd` and `git -P --config-env=core.pager=X log` are blocked while plain `git clean -fd` and `git --config-env=core.pager=X log` are not. `git -c` does not invert: the hook is its whole gate, so plain `git -c core.pager=x log` is blocked too. Destructive git is broadly open in a plugin install either way; don't read one denial as cover for the other.

## Grok Build

Grok reads Claude Code's `.claude/settings.json` for hooks and maps Claude's tool names, but permission rules and the sandbox don't apply. Per the [Grok Build docs](https://docs.x.ai/build/features/project-rules):

- **Trust the folder first** (`/hooks-trust` or `grok --trust`), or it loads no project instructions and no project skills.
- **Hooks are fail-open.** Grok sends camelCase JSON (`toolInput`) where Claude Code sends `tool_input`. The kit's hooks read both, so the mainnet and egress gates fire under Grok, but a hook that errors or prints malformed output permits rather than blocks.
- **The tier resolves.** A default install ships `.claude/security.json`, so the tier-varying hook gates (publish, force push, `gh pr merge`, High's history-rewrite prompt, the prompt on devnet, testnet and a local validator) use the right tier, unlike a plugin install.
- **The instruction file must not be gitignored.** Grok skips an instruction file that `.gitignore` lists, so neither install mode puts `CLAUDE.md` or `AGENTS.md` in the kit's ignore block, and `/update` takes it out of the block an older install wrote. Skills load either way. CI checks this against a pinned Grok.
- **Check what it loaded:** `grok inspect` (add `--json`) prints the instruction files, skills, hooks and MCP servers it resolved, without starting a session. In an untrusted folder it reports nothing and still exits 0, so check the `Project trusted` line first.
- **Under `--agents`, Grok gets no hooks:** it reads them only from `.claude/settings.json`, and an `--agents` install writes none.

## Codex

- **No file-read gate.** Even with hooks wired up, Codex's PreToolUse coverage is `Bash`, `exec_command` and `apply_patch`. There is no `Read` tool to gate, and Codex's own docs call hooks "a useful guardrail, not a complete enforcement boundary".
- **About 45 skills fit.** Codex splits one shared description budget (about 22,000 characters) across every skill it registers, its built-ins and your user-level skills included, and cuts each description to its share without a marker. Far enough past that it lists bare names and then drops skills, so it can't route to them ([#212](https://github.com/solanabr/ai-kit/issues/212)). The count is of `SKILL.md` files, not packs: a default install registers 8; `helius`, `solana-mobile`, `light-protocol` and `jupiter` together bring it to 42 with every description whole; `sendai` alone ships 49, which takes an install to 57 with 11 cut.
- `skills.sh add`, `/update` and `install.sh --agents` warn once an `--agents` install passes 45. To remove an extension, delete its line from `.agents/skills/extensions.txt` and run `bash .agents/bin/skills.sh prune`.

opencode has no budget and truncates nothing, so every description it finds loads in every session: about 95 KB (~24k tokens) with every extension installed. Install only the extensions a project uses.

**A skill shipped twice in one pack registers once.** Codex and opencode find `SKILL.md` at any depth, and some packs (alchemy, mongodb, redis) ship each skill under both `skills/` and `plugins/<p>/skills/`. In an `--agents` install, `skills.sh add`, `/update` and `install.sh` remove a copy whose files are byte-identical to another copy of that name in the same pack, keeping the one a kit file links to, else the shallowest. Different skills that share a name (`helius` in both the `helius` and `sendai` packs) are kept, and the kit warns about them once, and again only when that set changes; `bash .agents/bin/skills.sh duplicates` lists them.

## safe-ai-skill on Codex and opencode

The kit installs safe-ai-skill only as a Claude Code plugin, but safe-ai-skill also ships an experimental [Codex adapter](https://github.com/solanabr/safe-ai-skill/blob/v1.3.4/docs/adapters.md#codex-cli-adapter-experimental) and [opencode plugin](https://github.com/solanabr/safe-ai-skill/blob/v1.3.4/docs/adapters.md#opencode-plugin-experimental) that run its engine on those agents' tool calls: its on-chain, secrets, exfiltration, download-and-run and MCP gates on shell commands and MCP calls, and under opencode on the read and write tools too.

- Both need its standalone CLI (its own `install.sh`), and every `ask` becomes a deny, because neither agent can prompt from a hook.
- Codex still has no `Read` tool to gate, and opencode's `webfetch` is ungated.
- Neither makes the kit's tier apply: an `--agents` install has no `security.json`, so safe-ai-skill runs at its own tier, Relaxed unless you set another.

To vet an add-on from any agent, use its CLI: `npx @stbr/safe-ai-skill add skill|mcp <source>`.

## Notes on `--agents` installs

- **No `settings.json`, `security.json`, `bin/firewall.sh` or `/firewall`.** Permission rules, the sandbox and the `hooks` block are Claude Code's format, and nothing that reads `.agents/` would enforce them, so a copy there would read as policy in force without being any. `/update` and a re-install delete one an older install wrote, unless `.agents/` is a symlink to `.claude/`, where the file is Claude Code's live one. The guard scripts still land in `.agents/hooks/`; wiring them into Codex's `.codex/hooks.json` is up to you, with the coverage limits above.
- **A regular and an `--agents` install can sit side by side**, and converge to the same files whichever runs first. Only Claude Code sessions are governed: a Codex or opencode session in the same project works on the same repo, keys and clusters under none of the rules. `/doctor` names this when it finds both.
- **Gemini CLI** reads `GEMINI.md` unless you add `AGENTS.md` to `context.fileName` in its `settings.json`.
- **CI** pins Codex and Grok Build and gates every change on both discovering an `--agents` install (`agents-mode-clients` in `.github/workflows/ci.yml`). The other clients read the same files, but nothing proves it on each commit.
