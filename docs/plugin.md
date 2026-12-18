# Install as a Claude Code plugin (not recommended)

This page is about installing **the kit itself** as a plugin. For other people's plugins, and what each costs per session, see [configuration.md](configuration.md#claude-code-plugins-worth-installing).

## Why not

- **No firewall tier, and no Solana rules until you turn them on.** The plugin installs safe-ai-skill, which runs at your own tier, but a kit tier and the `solana: on` that turns safe-ai-skill's Solana rules on live in the project's `.safe-ai-skill/policy.yaml` (`tier:`, `solana:`), which a full install writes and the plugin does not. [What a plugin install still enforces](other-agents.md#claude-code-plugin-install-what-is-enforced).
- **No skill packs.** A plugin cannot fetch submodules, so none of the `ext/` packs arrive, the core ones included.
- **No project `CLAUDE.md`, decision record or report pages.** Details [below](#what-it-cannot-carry).
- **A wider supply chain.** A plugin runs with your user permissions: its hooks run shell commands and its stdio MCP servers run as local processes, outside Claude Code's sandbox, and it can add executables to the PATH of Claude's shell and instructions to Claude's context. A marketplace fetches all of it from a remote repository, and with auto-update on, a plugin changes on disk after you reviewed it. Every marketplace you add is one more publisher, and one more account that can be compromised. The [installer](install.md#installer) ships hooks too, but as plain files in your project that change only when you run `/update`.

The full install uses the plugin mechanism for exactly one plugin, [safe-ai-skill](firewall.md#safe-ai-skill-install-policy-and-opting-out). Its `.claude/settings.json` registers this repository's `stbr` marketplace (default branch, not pinned) and enables `safe-ai-skill@stbr`. Claude Code registers the marketplace only after you trust the folder, and fetches the plugin, at the commit the marketplace pins, only when someone runs `claude plugin install safe-ai-skill@stbr --scope project`, which `install.sh` does for you.

## If you use it anyway

Keep the exposure small:

1. Add the marketplace pinned to a release tag instead of the default branch. Replace `v2.4.0` with the newest tag on the [tags page](https://github.com/solanabr/ai-kit/tags):

   ```text
   /plugin marketplace add solanabr/ai-kit#v2.4.0
   ```

2. Read what it runs at that tag: the hooks in [`plugin/hooks/hooks.json`](../plugin/hooks/hooks.json) and the MCP servers in [`.mcp.json`](../.mcp.json).
3. Install it for one project and only for you (local scope, recorded in that project's `.claude/settings.local.json`). From the project's root:

   ```bash
   cd your-project
   ```

   ```bash
   claude plugin install solana-ai-kit@stbr --scope local
   ```

4. List the hooks, MCP servers, agents and commands it installed:

   ```bash
   claude plugin details solana-ai-kit
   ```

5. Keep auto-update off. It is off by default for third-party marketplaces such as `stbr`; `/plugin` → **Marketplaces** → `stbr` shows the toggle. Update on purpose, after reading what changed upstream:

   ```bash
   claude plugin marketplace update stbr
   ```

   ```bash
   claude plugin update solana-ai-kit@stbr --scope local
   ```

Don't enable the plugin and the full install in the same project: both load the same commands, hooks and MCP servers, and `/doctor` warns about it.

## What it ships

The plugin ships the **core kit**: the 15 agents, 54 commands, the local token-extensions and solana-mobile-qa skills and the flat reference files the agents and commands link to (such as `deployment.md` and `backend-async.md`), the 4 default MCP servers, and the hooks: the session banner and the four decision hooks ([which installs get what](decisions.md#which-installs-get-what)). The firewall is safe-ai-skill, the plugin's dependency ([the gates](firewall.md#permissions-and-safety-gates)). What the plugin cannot carry is listed next.

- Installing it also installs safe-ai-skill, which it declares as a dependency.
- Commands and skills are namespaced: `/deploy` becomes `/solana-ai-kit:deploy`.
- `/firewall` is included, but a plugin install has no tier for it to set.

## What it cannot carry

Plugins are plain git clones: they can't fetch submodules or ship a permissions or sandbox policy. So these come only with the full install:

- **The project `CLAUDE.md`**, with the house rules and the line that has Claude run a `/name(...)` call written into a plain message. In a plugin install, start such a message with a command instead ([how calls work](agents-and-commands.md#stacking-and-calls-inside-a-message)).
- **That file's subagent line**, which asks the kit's agents to end each report with five labelled lines. Without it, the plugin's [report check](decisions.md#the-report-check) still holds an agent whose brief named the labels, as the agent-workflow commands write them, and no other agent. To hold every kit agent, copy the line naming the five labels from [`CLAUDE-solana.md`](../CLAUDE-solana.md) into your own `CLAUDE.md`.
- **The permissions allowlist and the [firewall tier](firewall.md)**, with what the tier turns on in safe-ai-skill: its sandbox at the project's tier.
- **The safe-ai-skill project policy** (`.safe-ai-skill/policy.yaml`), with its `solana: on`, the project's tier (`tier:`), the download-and-run deny and the extra secret globs. For the Solana rules, put `solana: on` in `~/.safe-ai-skill/policy.yaml`. A plugin's `settings` object honors only `agent` and `subagentStatusLine`.
- **The skill packs**, core and extensions, and the `skill-packs` skill, which is left out on purpose: its install commands (`skills.sh add`, `/add-skill`), its key check (`safe-ai-skill env keys`) and the packs it offers all need the full install. The agents and commands still link into packs and sometimes name `bash .claude/bin/skills.sh add <id>`; the plugin's own hub (the `solana-ai-kit` skill) then sends the agent to the solana-dev MCP, the same file on the [no-install route](install.md#no-install-read-the-kit-from-aikitsuperteamcodes), or the pack's upstream repository.
- **`.claude/bin/`**, so no decision record (`decisions.sh`) and no report pages (`report-page.sh`). The agent-workflow commands say so and work from the conversation, so nothing they decide is recorded for later sessions or other worktrees.

Before running the agent-workflow commands in a plugin install, add `.claude/context/` and `.claude/worktrees/` to your `.gitignore`. They write plans, review sheets and handoffs to the first and worktrees to the second; a handoff can carry private decisions, and `git add -A` stages a worktree as an embedded gitlink.

For pack depth, use the full install or the [no-install route](install.md#no-install-read-the-kit-from-aikitsuperteamcodes) rather than adding each pack's own marketplace (`sendaifun/skills`, `cloudflare/skills`, …): every marketplace is one more publisher to trust.
