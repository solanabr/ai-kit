#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

# Which env keys are set is the one question about an env file the agent may ask, and
# `safe-ai-skill env keys` answers it: names and presence, never a value. safe-ai-skill
# denies the agent's raw reads of the project's env files from Medium up, so a command
# that reads one itself breaks there. The kit's own helper, env-keys.sh, is retired for
# this channel: safe-ai-skill refuses it at Medium as a raw read. Its own tests live in
# safe-ai-skill's repository; this suite pins the kit's side.
echo "[test_env_keys] Env keys through safe-ai-skill, never a raw read"
echo ""

WORK="$(new_tmp)" || exit 1
trap 'rm -rf "$WORK"' EXIT

# The callers, so a rename has to update them in the same change. /cleanup no longer
# touches .env at all; it prints the copy command for the user to run.
echo "[callers]"
for c in setup-mcp doctor build-app; do
  f="$REPO_ROOT/.claude/commands/$c.md"
  assert_file_contains "$f" "safe-ai-skill env keys" "/$c reads env keys through safe-ai-skill"
done
assert_file_contains "$REPO_ROOT/.claude/skills/skill-packs/SKILL.md" "safe-ai-skill env keys" \
  "the skill-packs skill checks a pack's key through safe-ai-skill"
assert_eq "" "$(cd "$REPO_ROOT" && git grep -n 'env-keys\.sh' -- '.claude/commands' '.claude/skills/*.md' '.claude/skills/skill-packs' 'docs' 'README.md' 'QUICK-START.md' 'CLAUDE-solana.md' 'install.sh' 2>/dev/null || true)" \
  "nothing the kit ships still calls the retired env-keys.sh"
assert_file_not_exists "$REPO_ROOT/.claude/bin/env-keys.sh" "env-keys.sh is retired"

# The inverse, which is the property that actually matters: no command reads .env directly.
echo "[no command reads .env]"
for f in "$REPO_ROOT"/.claude/commands/*.md; do
  BAD="$(grep -nE '(cat|grep|comm|head|tail|source|\.)[[:space:]]+[^|;]*\.env([[:space:]]|$)' "$f" \
    | grep -v '\.env\.example' | grep -v 'safe-ai-skill env' || true)"
  assert_eq "" "$BAD" "$(basename "$f" .md) does not read .env directly"
done

# The varlock schema is the agent-readable twin of .env.example: the same keys in the same
# order, with no values. Order is asserted, not just membership, so a key added to one file
# only, or out of place, fails here. The count guards the producer: two files that both
# stopped matching ^KEY= would otherwise compare equal at zero keys.
echo "[.env.schema mirrors .env.example]"
SCHEMA="$REPO_ROOT/.env.schema"
assert_file_exists "$SCHEMA" ".env.schema ships next to .env.example"
if [ -f "$SCHEMA" ]; then
  EXAMPLE_KEYS="$(grep -oE '^[A-Z_][A-Z0-9_]*=' "$REPO_ROOT/.env.example" | sed 's/=$//' || true)"
  SCHEMA_KEYS="$(grep -oE '^[A-Z_][A-Z0-9_]*=' "$SCHEMA" | sed 's/=$//' || true)"
  KEY_COUNT="$(printf '%s\n' "$EXAMPLE_KEYS" | grep -c . || true)"
  assert_cmd_success "[ $KEY_COUNT -gt 0 ]" ".env.example has KEY= lines to compare ($KEY_COUNT found)"
  assert_eq "$EXAMPLE_KEYS" "$SCHEMA_KEYS" ".env.schema declares exactly .env.example's keys, in the same order"
  assert_eq "" "$(grep -nE '^[A-Z_][A-Z0-9_]*=.' "$SCHEMA" || true)" "...each with an empty value: the schema holds no values"
  # Each key states its own sensitivity and that it is optional, so its block means the
  # same pasted into a schema with other root defaults. As in env-spec, a blank line or a
  # divider ends a block, and plain comment lines may sit between decorator lines.
  UNDECLARED="$(awk '
    /^[[:space:]]*$/ || /^#[[:space:]]*(---|===)/ { dec = ""; next }
    /^#[[:space:]]*@/ { dec = dec " " $0; next }
    /^#/ { next }
    /^[A-Z_][A-Z0-9_]*=/ {
      k = $0; sub(/=.*/, "", k)
      if (dec !~ /@sensitive/) print k " has no @sensitive or @sensitive=false"
      if (dec !~ /@optional/) print k " is not @optional"
      dec = ""
    }' "$SCHEMA")"
  assert_eq "" "$UNDECLARED" "every .env.schema key declares @sensitive (or @sensitive=false) and @optional"
  # install.sh and /update copy a missing key's block as a unit, keyed on its KEY= line,
  # so a block holding two keys would be skipped or duplicated whole.
  SHARED="$(awk '
    /^[[:space:]]*$/ { n = 0; next }
    /^[A-Za-z_][A-Za-z0-9_]*=/ { if (++n == 2) { k = $0; sub(/=.*/, "", k); print k " shares a block with the key above it" } }' "$SCHEMA")"
  assert_eq "" "$SHARED" "every .env.schema block holds one KEY= line"
  # The merge copies only what follows the header's `# ---` line; without exactly one,
  # it would silently append nothing, or the wrong half.
  assert_eq "1" "$(grep -c '^# ---' "$SCHEMA" || true)" ".env.schema has exactly one \`# ---\` line ending its header"
fi

print_summary
