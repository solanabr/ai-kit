---
description: "Update solana-ai-kit to latest version from upstream"
disable-model-invocation: true
---

Pull the agents, commands, skills and `bin/` tooling of the latest kit release (the newest `vX.Y.Z` tag, the one `install.sh` installs) with the bundled update script.

1. Resolve the config dir and run: `BIN=$( [ -d .claude/bin ] && echo .claude/bin || echo .agents/bin ); SOLANA_AI_KIT_BRANCH="$(bash "$BIN/kit-ref.sh" 2>/dev/null)" bash "$BIN/update.sh"` (append `--dry-run` to preview without writing). `kit-ref.sh` prints the release tag, or `main` when there is none yet; a ref the user set in `SOLANA_AI_KIT_BRANCH` passes through unchanged. Run it outside the sandbox from the first call (`dangerouslyDisableSandbox`, which the user approves): it writes `.claude/agents`, `commands`, `skills`, `hooks` and `settings.json`, which Claude Code's sandbox refuses to a sandboxed command, and `security.json` and `.safe-ai-skill/`, which the kit's own `Edit` denies refuse to one.
2. Review the script's change list.
3. Firewall: the update re-applies the tier declared in `.claude/security.json` when the rule set changed, replacing the generated `permissions` block wholesale, and writes that tier into the `tier:` line of `.safe-ai-skill/policy.yaml`, where safe-ai-skill reads it (an older kit kept it in `security.json` alone), so any hand-edit to that block is gone and the change list names the rules added and removed. Claude Code reloads the new rules in the running session; the sandbox block is safe-ai-skill's, in `.claude/settings.local.json`, and the update leaves it alone.
4. If `CLAUDE.md.upstream` (or `AGENTS.md.upstream` in `--agents` installs) was created, diff it against the instruction file and merge the relevant changes.
5. If the kit config is versioned (`/commit-claude-config`), review `git diff` before committing.
