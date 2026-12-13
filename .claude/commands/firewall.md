---
description: "Show or switch the agentic firewall tier (off, relaxed, medium, high)"
disable-model-invocation: true
---

Show or change the agentic firewall tier. `off`, `relaxed` (default), `medium`, `high`.

safe-ai-skill is the firewall: its hooks gate every command, file and MCP call, and it writes Claude Code's sandbox into `.claude/settings.local.json`. The kit's tier is recorded in `.claude/security.json`, and `firewall.sh apply` writes it into safe-ai-skill's own setting, the `tier:` line of `.safe-ai-skill/policy.yaml`, a floor safe-ai-skill raises its own tier to for this project. safe-ai-skill reads no kit file. The kit itself writes only its allow list and a few denies into `.claude/settings.json`. Every gate, tier by tier, is in the kit's `docs/firewall.md`.

**When a switch takes effect.** safe-ai-skill follows a raise as soon as the apply writes the policy, its sandbox block included; it lowers its sandbox block only once the user confirms with the code it shows. Claude Code reloads its settings files when they change, so the kit's own permission rules apply in the running session too. Say this when you report a switch.

## Show — bare `/firewall`

```bash
bash .claude/bin/firewall.sh show
```

Report the declared tier, the enforced tier, whether they agree, the recorded rule count and the `safe-ai-skill` line. `absent` above zero means the file lost rules the last apply wrote; the script names the fix. Pass on any `WARNING` line as it is. **If the `safe-ai-skill` line says it is not installed or not enabled, lead with that:** the project then has no sandbox and no guard at all, only the kit's few rules, whatever the tier says. For local overrides and the plugin case, run `/doctor` (checks 9 and 11).

## Switch — `/firewall <tier>`

1. `bash .claude/bin/firewall.sh apply <tier>` — it records the tier in `.claude/security.json`, writes it into the `tier:` line of `.safe-ai-skill/policy.yaml` (the only command that lowers that line; install and `/update` keep a higher one), and replaces the kit's generated `permissions` block in `.claude/settings.json`. Run it outside the sandbox from the first call (`dangerouslyDisableSandbox`, which the user approves): Claude Code's sandbox refuses a sandboxed command's write to `.claude/settings.json`, and the kit's own `Edit` denies refuse its writes to `security.json` and `.safe-ai-skill/`. Write none of these files yourself: from `relaxed` up the kit refuses edits of `security.json` and `.safe-ai-skill/`, safe-ai-skill asks before a write that lowers the project's tier, and at `high` the settings files are locked.
2. Report the script's change list and any `note:` or `WARNING:` lines, and say when each half takes effect (above).

## Guardrails

- **A kit tier only raises safe-ai-skill.** `/firewall off` or a step down leaves it at the tier the user set for it with `safe-ai-skill tier` (Relaxed unless they changed it). Say so when switching down. Turning the firewall itself off takes two steps, since safe-ai-skill keeps the policy's `tier:` line as a floor over the user's own Off: `/firewall off`, which takes that line out, then `safe-ai-skill tier off --project` in the user's own terminal, which needs their confirmation code. Never suggest it unless they ask.
- **What the kit adds per tier:** at every tier, Off included, a deny on edits to `.claude/hooks/**` and `~/.claude/hooks/**`; from `relaxed` up, denies on `chmod 777`, `chown`, `defaults` and edits of `.safe-ai-skill/**`; at `medium` and `high`, a deny on writes to the kit's own scripts in `.claude/bin/**`, by the file tools and, per Claude Code's sandbox reference, by sandboxed commands (`/update` runs outside the sandbox and still replaces them); at `medium`, a `bash -c` deny, which also stops a skill whose set-up line runs one (memsearch's recall); at `high`, denies on the file tools' writes to a repository's `.git/config` and `.git/hooks/`. Everything else is safe-ai-skill's, per its tier.
- **Switching up** to `medium`: the project's `.env` becomes unreadable to the agent, publishes are denied, force push and `gh pr merge` ask, the MCP code executors (`context-mode`'s, Playwright's) are refused by name, and kills and container removal are denied. To `high`: reads are fenced to the project and the toolchain, the settings files and `.mcp.json` are locked, mainnet writes, force push and `gh pr merge` are denied, every write on a test cluster asks, and starting a workflow or retrying a command outside the sandbox asks.
- `maintainer` is not a user tier: it is for a checkout of the solana-ai-kit repository itself, and `firewall.sh` refuses it anywhere else. It is Relaxed without the deny on `.claude/hooks/**` and `.safe-ai-skill/**`. Never suggest it for a project, and never switch to it unless the user asks by name while working on the kit. Remind them to return with `/firewall relaxed` before committing — `validate.sh` fails on a committed maintainer tier.
- **Headless** (`claude -p`, the Agent SDK, CI), nobody can answer a prompt. At `relaxed` safe-ai-skill leaves a routine ask (a command on a test cluster it names, a CI checkout's discard) to Claude Code's own permissions and denies every other ask; `medium` denies routine asks too, and `high` denies them all. `CONFIRM_MAINNET=1` in the run's own environment lets a plain mainnet command through below `high`, never a SOL transfer. CI runs `relaxed` or `off`.
- No tier closes egress for a local MCP server, which runs outside the sandbox. State that rather than implying `high` closes it.
