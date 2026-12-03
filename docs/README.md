# Solana AI Kit documentation

The full spec behind the [README](../README.md). It stays in the kit repository: `install.sh` never copies `docs/` into a project. The same files are served at `https://aikit.superteam.codes/docs/<file>`.

**New here?** Start with the README's [quick start](../README.md#quick-start), then [skill-packs.md](skill-packs.md) to add what your project needs.

| Document | Read it for |
|----------|-------------|
| [install.md](install.md) | Every install route, install options, what the install adds to your repo, verifying a release, updating |
| [agents-and-commands.md](agents-and-commands.md) | All 15 agents and the model each runs on, all 54 commands, how the agent workflow chains, the [report and decision pages](agents-and-commands.md#report-and-decision-pages), agent teams |
| [skill-packs.md](skill-packs.md) | Installing packs, what is installed by default, the full catalog with caveats, add-ons the kit does not pin, Anthropic's skills |
| [configuration.md](configuration.md) | MCP servers and the opt-in ones, API keys with varlock, Claude Code plugins and what each costs per session, settings you control |
| [firewall.md](firewall.md) | Each firewall tier in detail, safe-ai-skill's install and policy, which gate stops what, and what the tiers do not do |
| [decisions.md](decisions.md) | The decision record: how your decisions reach every agent, the report check, the write guard |
| [other-agents.md](other-agents.md) | Codex, Grok Build, Cursor, Copilot, Gemini CLI, opencode: what each actually enforces |
| [plugin.md](plugin.md) | The Claude Code plugin route, and why it is not recommended |
| [design.md](design.md) | Why the always-on context is small, and the stack the kit assumes |
| [repo-structure.md](repo-structure.md) | Repository layout, what reaches a project, scripts, the GitHub Action, contribution workflow |
| [disclaimer.md](disclaimer.md) | Warranty, liability, third-party references and maintainer requests |
| [../FIREWALL-SPEC.md](../FIREWALL-SPEC.md) | The verified spec the firewall tiers were built from |
| [../QUICK-START.md](../QUICK-START.md) | Two-minute setup plus usage examples per task |
