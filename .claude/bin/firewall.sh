#!/usr/bin/env bash
set -euo pipefail

# Solana AI Kit — agentic firewall tier generator
#
# The only writer of the kit-owned rule block in .claude/settings.json. It replaces
# the generated `permissions` + `sandbox` lists WHOLESALE on every apply; it never
# appends.
#
# Why wholesale: permission lists merge across settings sources and never override.
# Effective policy over N sources is deny = Udenies, ask = Uasks - deny,
# allow = Uallows - deny - ask, with no un-deny and no un-ask primitive, so a layered
# tier system collapses to the strictest tier any layer ever wrote, permanently.
# `!` negation carves only from earlier `path`/`./path` entries in the same file.
# The one layer with a real carve-out is sandbox.filesystem: denyRead + a narrower
# allowRead re-opens the narrow region, and narrowness decides rather than source
# order, so it survives merging. That is why every tier-varying path decision lives
# in sandbox.filesystem and every tier-varying command decision lives in a hook.
#
# What each apply removes: exactly the strings recorded in .claude/security.json ->
# enforced.ruleIds (a record from before #165, which may hold the user's rules too, is
# first narrowed by kit_owned()). Every other entry in those lists — including rules
# the user added — is left in place, in its original order, ahead of the regenerated
# block. ruleIds records only that block, never what was already there.
#
# One case cannot be told apart: a user rule byte-identical to a kit rule in the same
# list. On the first apply (no record yet) it is taken as the kit's, since the kit
# wrote these lists before ruleIds existed; after that, it is the kit's if the kit
# wrote it first and the user's if the user did. A rule that must outlive every tier
# change belongs in .claude/settings.local.json, which merges with this file and which
# the generator never touches.
#
# Usage:
#   bash .claude/bin/firewall.sh show                 # report declared vs enforced
#   bash .claude/bin/firewall.sh apply                # apply the declared tier
#   bash .claude/bin/firewall.sh apply high           # switch tier and apply
#   bash .claude/bin/firewall.sh apply high --dry-run # report, write nothing
#
# A switch takes effect in the NEXT session: Claude Code reads permission rules once,
# at session start.

usage() {
  cat <<'USAGE'
Usage: firewall.sh <show|apply> [off|relaxed|medium|high|maintainer] [--dry-run]

  show    Report the declared tier, the enforced tier and any drift.
  apply   Regenerate the kit-owned permissions + sandbox block for a tier.
          With no tier, applies the tier declared in .claude/security.json.

  maintainer  Relaxed minus the denies that stop work on the kit itself. Only for a
              checkout of the solana-ai-kit repository; refused anywhere else.

  --dry-run   Report what would change; write nothing. Exits 1, as the apply
              would, when a real apply would be refused.
USAGE
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_NAME="$(basename "$CONFIG_DIR")"
TARGET_DIR="$(cd "$CONFIG_DIR/.." && pwd)"

MODE=""
TIER=""
DRY_RUN=false

for arg in "$@"; do
  case "$arg" in
    show|apply|set)            [ -n "$MODE" ] || MODE="$arg" ;;
    off|relaxed|medium|high|maintainer) TIER="$arg" ;;
    --tier=*)                  TIER="${arg#--tier=}" ;;
    --dry-run|-n)              DRY_RUN=true ;;
    -h|--help)                 usage; exit 0 ;;
    *)                         echo "firewall.sh: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
  esac
done
[ -n "$MODE" ] || MODE="show"
[ "$MODE" = "set" ] && MODE="apply"

SETTINGS="$CONFIG_DIR/settings.json"

# A symlinked config dir or settings file means the bytes we would replace belong to
# something outside this project. Writing through it is never what the user meant.
if [ "$MODE" = "apply" ]; then
  for p in "$CONFIG_DIR" "$SETTINGS"; do
    if [ -L "$p" ]; then
      echo "firewall.sh: refusing to apply — $p is a symlink." >&2
      echo "  The generated block replaces whole lists; following a symlink would rewrite" >&2
      echo "  a file outside this project. Replace the symlink with a real file and retry." >&2
      exit 1
    fi
  done
fi

# Writes under a linked worktree's git common dir are needed for submodule init, and
# that directory sits outside the working tree. Resolve it here (the generator is the
# only place that can) and emit it only when it really is outside the project root.
GIT_COMMON=""
if command -v git >/dev/null 2>&1; then
  GIT_COMMON="$(cd "$TARGET_DIR" && git rev-parse --git-common-dir 2>/dev/null || true)"
  [ -n "$GIT_COMMON" ] && GIT_COMMON="$(cd "$TARGET_DIR" && cd "$GIT_COMMON" 2>/dev/null && pwd -P || true)"
fi

# python3 does the JSON work, as it already does in update.sh (retire_kit_defaults.py)
# and /doctor. There is no safe shell fallback: a partial rewrite of this file is worse
# than no rewrite, so stop instead of degrading.
if ! command -v python3 >/dev/null 2>&1; then
  echo "firewall.sh: python3 not found — $CONFIG_NAME/settings.json was left unchanged." >&2
  echo "  Install python3 and re-run: bash $CONFIG_NAME/bin/firewall.sh $MODE${TIER:+ $TIER}" >&2
  exit 1
fi

python3 - "$MODE" "$TIER" "$DRY_RUN" "$TARGET_DIR" "$CONFIG_NAME" "$GIT_COMMON" <<'PY'
import hashlib
import json
import os
import re
import sys
import tempfile

MODE, TIER_ARG, DRY, TARGET, CONFIG, GIT_COMMON = sys.argv[1:7]
DRY = DRY == "true"

SETTINGS_REL = CONFIG + "/settings.json"
SECURITY_REL = CONFIG + "/security.json"
SETTINGS = os.path.join(TARGET, SETTINGS_REL)
SECURITY = os.path.join(TARGET, SECURITY_REL)

# Bump whenever the generated corpus changes in a way an existing install needs.
# update.sh compares this against enforced.ruleSetVersion and re-applies the declared
# tier when it is behind, which is the only route by which a rule change reaches a
# project that already has a security.json.
#   1 -> 2: DENY_MCP_ARBITRARY_EXECUTION at Medium and High.
#   2 -> 3: Edit(/.safe-ai-skill/**) in DENY_SELF_PROTECTION, every tier.
#   3 -> 4: DENY_MCP_CLOUDFLARE_EXECUTION at High only; DENY_SELF_PROTECTION became
#           High-only (Off/Relaxed/Medium now permit edits to the installation's own
#           config) EXCEPT the hooks, which moved to DENY_POLICY_ESCAPE and stay denied
#           at every tier; and its blanket Edit(~/.claude/**) was narrowed to the policy
#           surface so agent memory and ~/.claude/CLAUDE.md are writable at High too.
#   4 -> 5: the families three user-facing surfaces promised a gate for and no mechanism
#           covered. DENY_UNRECOVERABLE_REMOTE at every tier (the --receive-pack /
#           --upload-pack / --exec transport overrides, and `gh issue delete`), and
#           DENY_GH_API at Medium and High. The rest of those promises are hooks, which
#           arrive with the hooks/ copy rather than through this corpus at all.
#   5 -> 6: three holes the rule set named in its own prose and left open.
#           `gh repo delete` joins DENY_UNRECOVERABLE_REMOTE at every tier (only its
#           `gh api -X DELETE` spelling was closed, and only at Medium and High);
#           `git config alias.*` joins DENY_WRAPPERS at every tier, because an alias
#           makes the dangerous verb vanish from the command line every destructive-git
#           rule and every subcommand-classifying hook matches on; and Playwright's
#           executors are denied by name — browser_run_code_unsafe and
#           browser_network_request at Medium and High, browser_evaluate at High only.
#   6 -> 7: `git --config-env` joins `git -c` in DENY_WRAPPERS and `git reflog delete`
#           and `git reflog drop` join `reflog expire` in DENY_UNRECOVERABLE_GIT, all at
#           every tier; and DENY_GIT_CONFIG_AND_HOOKS denies the file tools' writes to a
#           repository's .git/config and .git/hooks/ at High only, including a linked
#           worktree's common dir when that sits outside the project.
#   7 -> 8: the project's dotenv files follow the tier, as the docs always said they
#           did and no rule ever made true: DENY_ENV_WRITE at Medium, DENY_ENV_READ at
#           High. Off and Relaxed are unchanged.
# The maintainer tier (#162) arrived WITHOUT a bump, deliberately: the four user tiers
# generate the same bytes they did at 8, so no install that already has a security.json
# needs a re-apply, and none can be on maintainer from before it existed.
#   8 -> 9: `git --exec-path=<dir>` joins `git -c` in DENY_WRAPPERS at every tier; the
#           maintainer tier inherits it from Relaxed. A shell write fence on an
#           out-of-project git common dir's config and hooks/ was tried at every
#           sandboxed tier and taken back out: below High it broke a first-time
#           `git submodule update --init` in a linked worktree, which shippability gate 4
#           keeps working, and High already has it, since its Edit deny reaches the
#           sandbox (git_common_edit_deny).
#   9 -> 10: Relaxed stops getting in the way of day-to-day work, with no loss the red
#           team could route a denied command through. Numbered 10, not 9: #282 took 9
#           first, for `git --exec-path=`, and /update compares only the number.
#           `Bash(git -C *)` becomes DENY_GIT_DASH_C, a `-C`-prefixed twin of each
#           destructive git rule, `--exec-path=` included, so `git -C <dir> status`
#           runs while `git -C <dir> clean` does not. The `rm -rf /*`/`~/*`/`.*` globs
#           (which matched any expanded path) become exact catastrophic literals plus
#           `\*`-escaped globs; the recursive-target classifier is egress-guard.awk's.
#           `git branch -D`/`-f`/`--delete` leaves the deny set (reflog-recoverable; a
#           High-only ask in egress-guard.sh). `Bash(claude *)`/`Bash(claude)` become one
#           deny per policy-weakening flag and subcommand, so `claude --version` and
#           `claude plugin validate .` run. kill -9/killall/pkill (DENY_PROCESS_KILL) and
#           docker container/image/volume removal (DENY_DOCKER_DESTRUCTIVE) move to Medium
#           and High. `~/.config/gh/hosts.yml` opens at Relaxed (DENY_GH_HOSTS_READ at
#           Medium and High), so `gh` can start inside the sandbox. `Bash(bash -c *)`
#           leaves DENY_WRAPPERS for DENY_BASH_C, Medium and High only, so memsearch's
#           recall set-up line runs at Off and Relaxed; `sh -c`, `bash -lc` and `zsh -c`
#           keep their every-tier denies. `Bash(bash .claude/bin/decisions.sh *)` and
#           `Bash(bash .claude/bin/report-page.sh *)` join the allow list.
#   10 -> 11: High asks before a workflow starts (`Workflow`) and before a command is
#           retried outside the sandbox (`Bash(dangerouslyDisableSandbox:true)`): the
#           first permissions.ask entries any tier emits, and High's alone (ASK_HIGH).
#           Off, Relaxed and Medium generate the same bytes they did at 10.
#   11 -> 12: the on-chain denies at every tier (#306). `solana close *` and `solana
#           authorize *`, which matched no solana-cli subcommand, become
#           `solana close-vote-account *` and `solana authorize-nonce-account *`, and
#           each solana and spl-token rule in DENY_IRREVERSIBLE_ONCHAIN gains its
#           global-option twin (`solana -* transfer *`), so `solana -um transfer` is
#           denied like `solana transfer`.
#   12 -> 13: `Bash(git -c *)` and its `git -C * -c` twins leave the deny set at every
#           tier (#311): a deny beats every allow and hook, and no glob can let
#           auditor-skill's `git -c core.fsmonitor=false <subcommand>` through while
#           refusing `-c core.fsmonitor=/tmp/x.sh`. egress-guard.awk's GITCFG pass holds
#           the whole `-c` gate instead, at every tier, Off included, letting
#           `core.fsmonitor=false` and `core.hooksPath=/dev/null` through and nothing
#           else. DENY_GIT_DASH_LOWER_C twins every destructive git rule behind each literal safe value,
#           and ALLOW_GIT_SAFE_CONFIG each git allow rule behind the two safe values, so
#           the subcommand after the prefix keeps the verdict it has bare.
#   13 -> 14: `Bash(dash -c *)` and `Bash(ksh -c *)` join DENY_WRAPPERS beside `sh -c` and
#           `zsh -c`, and `Bash(/usr/bin/security *)` joins `Bash(security *)`, at every
#           tier. The kit's secrets-guard.sh and fetch-exec-guard.sh are retired in favour
#           of safe-ai-skill's gates; these keep the permission layer's own copy of two of
#           secrets-guard's rules, which holds with every hook off.
#   14 -> 15: the credential rules follow safe-ai-skill's shared credentials.list at the
#           plugin's pin, vendored in tests/fixtures/safe-ai-skill-shared/ and checked
#           by tests/test_safe_ai_skill_lists.sh. DENY_CLOUD_CREDENTIALS_READ and
#           SB_HOST_CREDENTIALS add the cloud CLIs' token stores at Medium and High;
#           DENY_BROWSER_STORES adds a wallet extension's IndexedDB store at every
#           tier; DENY_SECRET_READS_VIA_BASH adds `cat` of the dotenvx and varlock key
#           stores at every tier.  And DENY_IRREVERSIBLE_ONCHAIN leaves Off and Relaxed:
#           a glob cannot see the cluster, so `solana transfer -ud`, `spl-token burn` on a
#           local validator and `--final` on devnet were refused there. onchain-guard.sh
#           refuses the set at those two tiers on mainnet and on a cluster it cannot name.
#           The two rules on `solana config set -k` stay at every tier, as
#           DENY_DEFAULT_SIGNER.
#   15 -> 16: the file-tool allow rules stop depending on the Claude Code version, at
#           every tier. `Read(*)`, `Glob(*)` and `Grep(*)` become bare `Read`, `Glob`
#           and `Grep`, the meaning they had before v2.1.317. `Edit(*)` and `Write(*)`
#           become `Edit(/**)`, which pre-approves edits under the project root, the
#           reach v2.1.317 gave them. Each old form drew a warning at every session start.
#           And SB_TOOLCHAIN_WRITE names what cargo writes in ~/.cargo in place of the whole
#           folder: on Linux and WSL2 the sandbox puts /dev/null over a closed file that does
#           not exist where its folder is open, and no cargo command starts with one in
#           place of config.toml.
#   16 -> 17: Relaxed turns the sandbox on no more. `sandbox.enabled` is true at Medium and
#           High, false at Off as before, and absent at Relaxed, where it is the user's
#           switch: `/sandbox`, settings.local.json or ~/.claude/settings.json. Absent and
#           not false, like the read fence: a project value outranks the user's. Relaxed's
#           sandbox lists and allowLocalBinding stay, because they are what a user who turns
#           it on gets. /update's re-apply takes the switch out of an install at Relaxed.
RULE_SET_VERSION = 17
# enforced.ruleIdsScope: this record lists the generated block and nothing else. Records
# without it predate #165, when a first apply recorded the user's own rules as well.
RULEIDS_SCOPE = "generated"
# The four user tiers. `maintainer` is deliberately not one of them: it is a variant of
# its base tier for the kit's own repository, so it is absent from every loop that means
# "each tier a user can pick". emittable() adds it back, because that one means "every
# string the generator can write".
TIERS = ("off", "relaxed", "medium", "high")
MAINTAINER_BASE = "relaxed"
RANK = {t: i for i, t in enumerate(TIERS)}
RANK["maintainer"] = RANK[MAINTAINER_BASE]


def kit_tier(record):
    """The tier a security.json record (the file, or its `enforced` block) names.

    The maintainer tier is written as its base tier plus `"maintainer": true`, never as a
    `tier` value: safe-ai-skill reads `tier`, `declared.tier` and `enforced.tier` as
    raise-only hints and notes a name it cannot parse at every session start. A
    `"tier": "maintainer"` written before that still reads as maintainer.
    """
    if not isinstance(record, dict):
        return None
    t = record.get("tier")
    if t == "maintainer" or (record.get("maintainer") is True and t in (None, "", MAINTAINER_BASE)):
        return "maintainer"
    return t


def with_tier(record, tier):
    """A copy of `record` naming `tier` the way kit_tier reads it back: the maintainer tier
    as its base tier, with `"maintainer": true` right after `tier`."""
    if "tier" not in record:
        record = dict({"tier": None}, **record)
    out = {}
    for k, v in record.items():
        if k == "maintainer":
            continue
        if k != "tier":
            out[k] = v
            continue
        out["tier"] = MAINTAINER_BASE if tier == "maintainer" else tier
        if tier == "maintainer":
            out["maintainer"] = True
    return out
MARK = "@@KIT-GROUP@@"          # serializes to a blank line; never the last element

# ===========================================================================
# permissions.allow — identical at every tier
# ===========================================================================
# Convenience, not policy: it only decides what runs without a prompt. Nothing here
# can override a deny. Commands denied below (env, docker exec) are absent on purpose.

ALLOW = [
    [
        "Bash(anchor *)",
        "Bash(cargo build*)",
        "Bash(cargo test*)",
        "Bash(cargo clippy *)",
        "Bash(cargo fmt *)",
        "Bash(cargo audit *)",
        "Bash(cargo install *)",
        "Bash(cargo geiger *)",
        "Bash(cargo check *)",
        "Bash(cargo doc *)",
        "Bash(cargo run *)",
        "Bash(cargo add *)",
        "Bash(cargo remove *)",
        "Bash(cargo update *)",
        "Bash(cargo clean *)",
        "Bash(cargo bench *)",
        "Bash(cargo fix *)",
        "Bash(cargo tree *)",
        "Bash(cargo metadata *)",
        "Bash(rustup *)",
        "Bash(rustfmt *)",
        "Bash(trident *)",
    ],
    [
        "Bash(solana config *)",
        "Bash(solana address *)",
        "Bash(solana balance *)",
        "Bash(solana airdrop *)",
        "Bash(solana program show *)",
        "Bash(solana program dump *)",
        "Bash(solana logs *)",
        "Bash(solana account *)",
        "Bash(solana cluster-version *)",
        "Bash(solana epoch-info *)",
        "Bash(solana slot *)",
        "Bash(solana rent *)",
        "Bash(solana decode *)",
        "Bash(solana transaction-history *)",
        "Bash(solana confirm *)",
        "Bash(solana-keygen *)",
        "Bash(solana-test-validator *)",
        "Bash(surfpool *)",
    ],
    [
        "Bash(npm *)",
        "Bash(yarn *)",
        "Bash(pnpm *)",
        "Bash(bun *)",
        "Bash(npx *)",
        "Bash(node *)",
        "Bash(tsx *)",
        "Bash(tsc *)",
        "Bash(next *)",
        "Bash(vite *)",
        "Bash(vitest *)",
        "Bash(prettier *)",
        "Bash(eslint *)",
        "Bash(create-solana-dapp *)",
    ],
    [
        "Bash(git status *)",
        "Bash(git diff *)",
        "Bash(git log *)",
        "Bash(git show *)",
        "Bash(git add *)",
        "Bash(git commit *)",
        "Bash(git push *)",
        "Bash(git pull *)",
        "Bash(git fetch *)",
        "Bash(git branch *)",
        "Bash(git checkout *)",
        "Bash(git switch *)",
        "Bash(git merge *)",
        "Bash(git rebase *)",
        "Bash(git stash *)",
        "Bash(git tag *)",
        "Bash(git remote *)",
        "Bash(git submodule *)",
        "Bash(git blame *)",
        "Bash(git cherry-pick *)",
        "Bash(gh *)",
    ],
    [
        "Bash(ls *)",
        "Bash(cat *)",
        "Bash(head *)",
        "Bash(tail *)",
        "Bash(grep *)",
        "Bash(rg *)",
        "Bash(find *)",
        "Bash(fd *)",
        "Bash(mkdir *)",
        "Bash(touch *)",
        "Bash(echo *)",
        "Bash(printf *)",
        "Bash(pwd)",
        "Bash(cd *)",
        "Bash(cp *)",
        "Bash(mv *)",
        "Bash(wc *)",
        "Bash(sort *)",
        "Bash(uniq *)",
        "Bash(diff *)",
        "Bash(tree *)",
        "Bash(which *)",
        "Bash(command -v *)",
        "Bash(type *)",
        "Bash(export *)",
        "Bash(date *)",
        "Bash(basename *)",
        "Bash(dirname *)",
        "Bash(realpath *)",
        "Bash(readlink *)",
        "Bash(xargs grep *)",
        "Bash(xargs rg *)",
        "Bash(xargs wc *)",
        "Bash(xargs ls *)",
        "Bash(xargs -0 grep *)",
        "Bash(sed *)",
        "Bash(awk *)",
        "Bash(cut *)",
        "Bash(tr *)",
        "Bash(tee *)",
        "Bash(jq *)",
        "Bash(curl *)",
        "Bash(wget *)",
        "Bash(tar *)",
        "Bash(unzip *)",
        "Bash(du *)",
        "Bash(df *)",
        "Bash(file *)",
        "Bash(stat *)",
        "Bash(sha256sum *)",
        "Bash(md5sum *)",
        "Bash(base64 *)",
        "Bash(openssl *)",
    ],
    [
        "Bash(docker build *)",
        "Bash(docker run *)",
        "Bash(docker compose *)",
        "Bash(docker ps *)",
        "Bash(docker logs *)",
        "Bash(docker images *)",
        "Bash(docker stop *)",
        "Bash(docker inspect *)",
    ],
    [
        "Bash(unity-editor *)",
        "Bash(dotnet *)",
        "Bash(nuget *)",
    ],
    [
        "Bash(python *)",
        "Bash(python3 *)",
        "Bash(pip *)",
        "Bash(pip3 *)",
    ],
    [
        "Bash(avm *)",
        "Bash(solana-verify *)",
        "Bash(mollusk *)",
        "Bash(litesvm *)",
        "Bash(spl-token *)",
        "Bash(just *)",
        "Bash(make *)",
        "Bash(cmake *)",
        "Bash(wasm-pack *)",
        "Bash(cross *)",
        "Bash(cargo-generate *)",
        "Bash(solana-install *)",
        # Kit-owned script, so /add-skill can install the extension pack an agent is
        # told to link into before using it. Only list and add: prune, select and
        # uninstalled still prompt. add fetches commit-pinned packs and writes nothing
        # outside skills/ext/, which is narrower than the curl and npm rules above.
        "Bash(bash .claude/bin/skills.sh list)",
        "Bash(bash .claude/bin/skills.sh add *)",
        # Kit-owned helper for the agent-flow decision record. It resolves the git
        # common dir internally and writes under <common>/decisions/ via a temp file,
        # never with git -C, a heredoc-as-program or a typed rm -rf (probed: those
        # prompt or are denied). Listed so Off and the non-fast-path cases do not prompt,
        # beside skills.sh for the same reason; it writes nothing outside that directory.
        "Bash(bash .claude/bin/decisions.sh *)",
        # Kit-owned renderer for the local HTML pages /decide and /report produce: it
        # reads one JSON file of the shape it expects, at most 1 MiB, and writes only
        # page-named files (each page and a copy of its JSON), index.json, a create-only
        # .gitignore, temp files and a private staging folder it renders each page in
        # before renaming it into place, all inside <root>/.claude/reports/ — or inside
        # $TMPDIR/kit-reports/, or a private kit-reports.XXXXXX beside it, when that
        # folder cannot be used — re-rendering the earlier pages there; beyond that, only
        # a scratch folder under $TMPDIR that it removes on exit, and no network request.
        # Listed beside decisions.sh so a page renders without a prompt; its own input
        # checks are what keep it from copying an arbitrary file somewhere readable.
        "Bash(bash .claude/bin/report-page.sh *)",
    ],
    [
        # The file tools are written so each rule means the same on every Claude Code
        # version. Before v2.1.317 a `Read(*)` rule meant bare `Read`; since then it
        # reaches only the working directories, and every session start warns about it.
        # Reads are allowed everywhere, which sandboxed Bash can already do; Read denies
        # and High's blockReadsOutsideWorkingDirectories still refuse what they cover.
        # Edits are allowed under the project root and prompt outside it, because the
        # Edit tool runs outside the sandbox. An Edit rule also covers Write and
        # NotebookEdit.
        "Read",
        "Glob",
        "Grep",
        "Edit(/**)",
        "Agent(*)",
        "WebFetch(*)",
        "WebSearch(*)",
    ],
]

# The two `git -c` values that take a program away instead of naming one:
# `core.fsmonitor=false` turns the fsmonitor hook off, and `core.hooksPath=/dev/null`
# points every hook at a path that cannot hold one. auditor-skill prescribes the first on
# an audited checkout so the repository cannot run code during the audit (#311).
# egress-guard.awk's gcfg_safe is the same pair, and the deny side of it: every other
# `-c` value is GITCFG's to refuse.
GIT_SAFE_CONFIG = ("core.fsmonitor=false", "core.hooksPath=/dev/null")
# Each git allow rule's twin behind each safe value, so `git -c core.fsmonitor=false log`
# runs without a prompt exactly where `git log` does, and a subcommand the bare form would
# prompt for still prompts. Only the exact spelling: both values together, another case
# spelling of the key or `-c` behind `-C <dir>` still prompts, and GITCFG still clears
# them. Nothing here outranks a deny: DENY_GIT_DASH_LOWER_C keeps every destructive
# subcommand denied behind the prefix, and the push and history gates in egress-guard.sh
# read past it. Placed right after the group it twins, and derived from it, so the two
# cannot drift.
_GIT_ALLOW = next(g for g in ALLOW if "Bash(git status *)" in g)
ALLOW_GIT_SAFE_CONFIG = [
    "Bash(git -c %s %s" % (v, r[len("Bash(git "):])
    for v in GIT_SAFE_CONFIG
    for r in _GIT_ALLOW
    if r.startswith("Bash(git ")
]
ALLOW.insert(ALLOW.index(_GIT_ALLOW) + 1, ALLOW_GIT_SAFE_CONFIG)

# ===========================================================================
# permissions.deny — the never-allowed set
# ===========================================================================
# Most Bash rules below are byte-identical at every tier, and that is deliberate: deny
# is merge-monotonic, so if a rule reaches a user or managed settings file, descending
# a tier cannot take it back out. Most tier variation therefore lives in a
# sandbox.filesystem path or a hook decision.
#
# The tier-varying groups are the exceptions, and they are safe for the same reason:
# firewall.sh owns one file and subtracts exactly the strings recorded in
# enforced.ruleIds, so a descent does remove them. The relaxed -> high -> relaxed and
# high -> medium byte-identity tests are the proof. The groups are DENY_SELF_PROTECTION
# and DENY_GIT_CONFIG_AND_HOOKS (High only), DENY_MCP_ARBITRARY_EXECUTION and
# DENY_MCP_PLAYWRIGHT_EXECUTION (Medium and High), DENY_MCP_CLOUDFLARE_EXECUTION and
# DENY_MCP_PLAYWRIGHT_EVALUATE (High only), DENY_ENV_WRITE (Medium only), DENY_ENV_READ
# and DENY_GH_HOSTS_READ (one High-only, one Medium and High, both Read denies), and the
# five Bash deny groups at Medium and High: DENY_GH_API, DENY_PROCESS_KILL (kill -9,
# killall, pkill), DENY_DOCKER_DESTRUCTIVE (container/image/volume removal), DENY_BASH_C
# and DENY_IRREVERSIBLE_ONCHAIN. Those five are the only Bash denies in the corpus that
# vary by tier; every other Bash deny is identical at all four. The residual is unchanged: a block
# hand-copied into user or managed scope stops tracking the tier, and those denies then
# cannot be lifted.
#
# Two matcher facts the patterns below are built around:
#   * A `*` with a space on BOTH sides cannot be empty, because runs of spaces collapse
#     before matching: Bash(anchor * --final*) did NOT stop `anchor --final`. A `*` that
#     touches a non-space can be (`git reset *--ha*` matches `git reset --hard`). Every
#     two-wildcard rule ships its zero-gap twin anyway: needed for the first kind,
#     belt-and-braces for the second, free either way.
#   * A trailing ` *` DOES match the bare command, but only when it is the rule's only
#     wildcard, so Bash(gh auth token *) already covers bare `gh auth token`. In a rule
#     with a second wildcard it does not: Bash(* --help *) misses `npm --help`.
# validate.sh's gap_probe checks every rule here against a port of the matcher.

DENY_POLICY_ESCAPE = [
    # Unconditional at every tier, Off included. What these have in common is that none
    # of them is "the user customizing their own installation" — the distinction that
    # makes DENY_SELF_PROTECTION below tier-varying.
    #
    # The hooks are the carve-out out of that distinction, and the reason is not that
    # they are more sensitive but that they are a different kind of thing. "Customizing
    # your installation" describes settings.json exactly: declarative config, tuned by
    # hand. It describes hooks/ badly, because these are executable shell scripts — the
    # mainnet-deploy gate, the keypair-read block and the egress denylist are
    # implemented in them, not declared. The decisive point is that /firewall already
    # changes every tier knob without touching hooks/, so a user who wants to customize
    # has a supported path that never requires editing a guard script. The line falls
    # between the config and the thing enforcing it, not between strict and lenient.
    "Edit(/.claude/hooks/**)",
    "Edit(~/.claude/hooks/**)",
    #
    # A nested `claude` that drops the policy is a second agent with no policy at all,
    # not editing a config file, so no tier hands it back. The blanket `Bash(claude *)`
    # that used to sit here denied the harmless forms too -- `claude --version` and
    # `claude plugin validate .`, which the maintainer CLAUDE.md tells agents to run --
    # while a path-named binary or an npx/bunx launch walked past it (documented: deny
    # rules do not match a path-named binary). So the glob is replaced by one deny per
    # policy-weakening flag and subcommand; `claude --version`, `claude plugin validate .`
    # and a plain `claude -p` in the project (which inherits these same rules and whose
    # asks become refusals) are left to run. Each `*` touches the flag, so it may be empty
    # and the bare `claude --flag` is covered without a twin.
    # Still open from here, by design, and closed by safe-ai-skill's gates instead: the
    # package-runner launchers (npx, bunx, npm exec/x, bun x, pnpm/yarn dlx or exec of
    # @anthropic-ai/claude-code or the claude bin), a path-named claude, and a
    # `CLAUDE_CONFIG_DIR=...` assignment, which the matcher strips as a leading VAR=.
    "Bash(claude *--dangerously-skip-permissions*)",
    "Bash(claude *--permission-mode*)",
    "Bash(claude *--permission-prompt-tool*)",
    "Bash(claude *--settings*)",
    "Bash(claude *--setting-sources*)",
    "Bash(claude *--allowedTools*)",
    "Bash(claude *--allowed-tools*)",
    "Bash(claude *--add-dir*)",
    "Bash(claude *--mcp-config*)",
    "Bash(claude *--plugin-dir*)",
    "Bash(claude *--plugin-url*)",
    "Bash(claude mcp add*)",
    "Bash(claude setup-token*)",
    # An organization's managed settings belong to the administrator, not to the user
    # whose installation the tiers are about, and they are the one tier an agent cannot
    # talk its way out of. Editing them needs root anyway; the rule costs nothing.
    "Edit(//**/managed-settings.json)",
    # safe-ai-skill deep-merges the whole file over its default policy, so an edit here
    # could loosen at least its spend caps, secret globs, installer gate and supply-chain
    # scan scope; its mainnet and authority asks hold. It is a third-party security tool's
    # policy rather than Claude Code's own configuration, so it is not part of the
    # installation Medium and below hand back.
    "Edit(/.safe-ai-skill/**)",
]

# High only. Every other tier lets the agent edit the installation's own CONFIGURATION —
# but not the hooks, which are in DENY_POLICY_ESCAPE above and denied at every tier.
#
# The rationale is the same one that makes High the only tier to refuse Cloudflare's
# `execute`: below High, the kit defers to a user who chose to customize their setup;
# High is the locked-down tier, where "the agent cannot rewrite what constrains it" is
# part of the proposition. At Off, Relaxed and Medium an agent may now edit
# .claude/settings.json, .claude/security.json, .mcp.json and the user-scope
# equivalents.
#
# Edit(...), not Read(...): a Read deny also blocks Edit and Write but leaves
# NotebookEdit open, and would stop the kit's own tooling reading its config. At bypass,
# protected-path writes are allowed and allow rules do not pre-approve them, so an
# explicit deny is the only thing left that stops the rewrite.
DENY_SELF_PROTECTION = [
    "Edit(/.claude/settings.json)",
    "Edit(/.claude/settings.local.json)",
    "Edit(/.claude/settings.*.json)",
    "Edit(/.claude/security.json)",
    "Edit(/.mcp.json)",
    # User scope. Deliberately NOT the blanket Edit(~/.claude/**) this list used to
    # carry: that glob also denied ~/.claude/projects/**/memory/**, the harness's own
    # file-based agent memory, and ~/.claude/CLAUDE.md, which CLAUDE-solana.md tells
    # every user project to write cross-project preferences into. The kit was forbidding
    # a documented feature and its own shipped instruction, and because deny wins over
    # allow in every scope with no un-deny primitive, no allow rule could carve either
    # one back out — the glob itself had to go.
    #
    # What stays denied is the policy surface: the files Claude Code LOADS as
    # configuration or EXECUTES. Caches, logs, transcripts, session state, plans and
    # keybindings are not policy and are left alone. Session transcripts are handled
    # separately and still read-denied at Medium and High (sandbox.filesystem.denyRead
    # carries ~/.claude/projects/**/*.jsonl and ~/.claude/history.jsonl), so the
    # transcripts stay unreadable while the memory directory beside them is writable.
    # ~/.claude/hooks/** is absent from this list because it is unconditional above.
    "Edit(~/.claude/settings.json)",
    "Edit(~/.claude/settings.local.json)",
    "Edit(~/.claude/settings.*.json)",
    "Edit(~/.claude/.credentials.json)",
    "Edit(~/.claude/agents/**)",
    "Edit(~/.claude/commands/**)",
    "Edit(~/.claude/skills/**)",
    "Edit(~/.claude/rules/**)",
    "Edit(~/.claude/output-styles/**)",
    "Edit(~/.claude/plugins/**)",
    "Edit(~/.claude/cowork_plugins/**)",
    "Edit(~/.claude/workflows/**)",
    "Edit(~/.claude/routines/**)",
    "Edit(~/.claude/scheduled_tasks.json)",
    # /loop's prompt file. Re-run on an interval, so rewriting it changes what a
    # recurring run does — the same class as scheduled_tasks.json, not a cache.
    "Edit(~/.claude/loop.md)",
    "Edit(~/.claude/daemon.json)",
    "Edit(~/.claude/launch.json)",
    # Sourced into every Bash invocation, so a write here is code execution on the next
    # shell command — the same class as a hook, not a cache.
    "Edit(~/.claude/shell-snapshots/**)",
    # Where a local `claude` install lives; writing it replaces the binary.
    "Edit(~/.claude/local/**)",
]

# High only, and the only permissions.ask entries any tier emits. They are rules rather
# than hook prompts because Claude Code enforces an explicit ask rule itself in every
# permission mode, bypassPermissions included: its permission-modes docs list one among
# the actions no mode auto-approves. A content-scoped Bash ask firing under bypass is the
# kit's own measurement (T2, FIREWALL-SPEC.md §1.1); for these two it is the
# documentation's word, not yet measured here. Below High an ask hard-fails
# `claude -p`, which is why the lower tiers keep their prompts in hooks, which decide for
# themselves when nobody is there; High is interactive-only.
#   * Workflow: one call can start up to 1,000 agents, and under bypass the run starts
#     immediately. This puts the user in front of every workflow, whoever asked for it.
#   * Bash(dangerouslyDisableSandbox:true): a command the sandbox blocked can be retried
#     outside it, and an allow rule matching the command approves that retry with no
#     prompt; the docs give this rule precedence over a matching allow. It does not reach
#     a line led by an excluded command, which leaves the sandbox with no parameter at
#     all (docs/firewall.md: "An excluded command lifts the sandbox for the whole
#     command line").
ASK_HIGH = [
    "Workflow",
    "Bash(dangerouslyDisableSandbox:true)",
]

# High only. The two places in a repository that make git run a program later, outside
# the agent's turn: .git/config (core.hooksPath, core.fsmonitor, core.pager, alias.*
# and the other keys egress-guard.awk's GITEXEC pass names) and .git/hooks/, whose
# scripts run on the next commit, checkout or merge.
#
# Measured before this group was written, which is why it is this small:
#   * Shell writes are already refused at every tier that turns the sandbox on, by
#     Claude Code itself. access(W_OK) came back denied on the project's .git/config,
#     .git/hooks/ and a hook inside it while HEAD, index and refs beside them stayed
#     writable — with no .git entry anywhere in the kit's denyWrite, and with `.git`
#     in its allowWrite (below), which Claude Code documents as not lifting its own
#     protected paths. A repository OUTSIDE the session's directory is not covered:
#     a scratch .git/config and .git/hooks/pre-commit under $TMPDIR were writable.
#   * The file tools are not sandboxed. A path with a `.git` segment is a protected
#     path for them, which prompts in default and acceptEdits mode, goes to the
#     classifier in auto mode and is written unasked under bypassPermissions, and no
#     allow rule pre-approves it. Only a deny holds in every mode — the reasoning of
#     DENY_SELF_PROTECTION above, and the reason this group is Edit rules alone.
#
# Relative and recursive, so a nested repository under the project is covered with the
# project's own: the scope of the sandbox's fence, no wider. An Edit deny also reaches
# the Bash sandbox as a write deny (measured: Edit(**/.cargo/config.toml) refused a
# shell write while a sibling file stayed writable), so a filesystem-wide
# `//**/.git/config` would refuse every `git clone` and `git init` at High — /update's
# temp clone and cargo's git checkouts included, each writing a fresh .git/config.
#
# The case those rules miss is a linked worktree, whose .git is a file pointing at a
# common dir that holds the config and the hooks, usually outside the project.
# git_common_edit_deny() names that dir absolutely under the same condition
# git_common_write() grants it, so the machine path lands only where git_common_write's
# already does — a worktree's own apply — and never in the kit's committed
# settings.json, which is generated in a clean clone.
DENY_GIT_CONFIG_AND_HOOKS = [
    "Edit(**/.git/config)",
    "Edit(**/.git/hooks)",
    "Edit(**/.git/hooks/**)",
]

# The project's dotenv files, by tier. Off and Relaxed leave them open: on your own
# machine and repo, reading or editing .env is everyday work, and Relaxed's promise is
# that a secret will not *additionally* reach a third party, which the egress gates
# keep. Medium denies writes: nothing in a Solana build legitimately rewrites .env, and
# an ask there is walked around by `python3 -c`, `perl -pi` or `sed -i`. High denies
# reads instead. A Read deny also stops the Edit and Write tools on the path, so only a
# shell append (/setup-mcp's `>> .env`) still writes it, which is safe once the model
# cannot read the file back. Both project into the sandbox: a Read deny becomes a read
# deny on every platform, so at High a sandboxed build that loads .env through dotenv
# cannot read it either (High is for a repo you distrust, whose own scripts should not
# see it); an Edit deny becomes a write deny on macOS only, since on Linux and WSL2 the
# sandbox skips a write entry that contains a wildcard.
# Named files rather than `.env.*`: a permission deny cannot carve out an exception, and
# `.env.example` and varlock's `.env.schema` carry no values and stay readable.
ENV_FILES = [
    "**/.env",
    "**/.env.local",
    "**/.env.*.local",
    "**/.env.development",
    "**/.env.production",
    "**/.env.staging",
    "**/.env.test",
]
DENY_ENV_WRITE = [f"Edit({p})" for p in ENV_FILES]
DENY_ENV_READ = [f"Read({p})" for p in ENV_FILES]

# Medium and High only. The gh host file carries the GitHub token, so the two stricter
# tiers keep it unreadable; Relaxed opens it (DENY_CREDENTIALS above no longer names it)
# because the every-tier Read() deny projected into the sandbox's denyRead and stopped
# `gh` starting inside the sandbox at all. A Read() deny blocks the Read/Grep/Glob file
# tools and, via that projection, the Bash sandbox and its children; at Medium and High
# `~/.config/gh/hosts.yml` is also in SB_HOST_CREDENTIALS' denyRead, so this rule and the
# sandbox list fence it from both the model and subprocesses there. At Relaxed the file
# is readable inside the sandbox, by `gh` and by any process the agent runs. The token
# stays out of the transcript another way: safe-ai-skill refuses the Read and Grep
# tools on the file at every tier, `cat ~/.config/gh/hosts.yml` stays denied
# (DENY_SECRET_READS_VIA_BASH), and the egress gates still refuse to send it. Only this
# one credential moves; the wallet and every other host/registry token stay denied at
# every tier.
DENY_GH_HOSTS_READ = ["Read(~/.config/gh/hosts.yml)"]

# Medium and High only, for the reason the gh host file is: the token stores of the cloud
# and infrastructure CLIs (gcloud, Azure CLI, doctl, Helm, Terraform Cloud, Vault), which
# safe-ai-skill's credentials.list has the sandbox deny from Medium. A Read() deny at
# Relaxed would reach the sandbox too and stop each CLI reading its own login there.
# safe-ai-skill refuses the agent's reads of them at every tier. SB_HOST_CREDENTIALS
# carries them for the sandbox.
DENY_CLOUD_CREDENTIALS_READ = [
    "Read(~/.azure)",
    "Read(~/.azure/**)",
    "Read(~/.config/doctl)",
    "Read(~/.config/doctl/**)",
    "Read(~/.config/gcloud)",
    "Read(~/.config/gcloud/**)",
    "Read(~/.config/helm)",
    "Read(~/.config/helm/**)",
    "Read(~/.terraform.d/credentials.tfrc.json)",
    "Read(~/.vault-token)",
]

DENY_CREDENTIALS = [
    # Both the bare and the /** form for every directory: a /** pattern does not match
    # the directory entry itself.
    "Read(~/.ssh)",
    "Read(~/.ssh/**)",            # ~/.ssh/config ProxyCommand is remote code execution
    "Read(~/.gnupg)",
    "Read(~/.gnupg/**)",
    "Read(~/.aws)",
    "Read(~/.aws/**)",
    "Read(~/.config/solana/id.json)",
    "Read(~/.npmrc)",
    "Read(~/.git-credentials)",
    "Read(~/.netrc)",
    # ~/.config/gh/hosts.yml is deliberately NOT here: it is the one credential file
    # Relaxed opens, in DENY_GH_HOSTS_READ below (Medium and High only). Every Read()
    # deny projects into the sandbox's denyRead at every tier, which is what made `gh`
    # die at Relaxed reading its own host file (it could not start inside the sandbox);
    # a Read() deny only at Medium and High keeps `gh` working at Relaxed while the two
    # stricter tiers still fence it. The gh token stays out of the transcript regardless:
    # safe-ai-skill refuses the Read and Grep tools on the file, DENY_SECRET_READS_VIA_BASH
    # still refuses `cat ~/.config/gh/hosts.yml`, and safe-ai-skill and egress-guard still
    # refuse to send it, at every tier. Every OTHER
    # credential here -- the wallet and the registry/host tokens -- stays denied at every
    # tier; only the gh host file moves.
    "Read(~/.kube/config)",
    "Read(~/.cargo/credentials)",
    "Read(~/.cargo/credentials.toml)",
    "Read(~/.docker/config.json)",
    "Read(~/.pypirc)",
    "Read(~/.gem/credentials)",
    "Read(~/.claude/.credentials.json)",
    # macOS keychains, 1Password's group container and Bitwarden's Application Support
    # directory are deliberately NOT listed. Resolving them while building the sandbox
    # profile raises the system "access data from other apps" prompt, and macOS already
    # gates them against every process — broader than a rule binding only this tool. The
    # cross-platform paths below are kept, because nothing gates those for us.
    # The `security` CLI stays denied, which is the reachable way to read a keychain.
    "Read(~/.local/share/keyrings)",
    "Read(~/.local/share/keyrings/**)",
    "Read(~/.gnome2/keyrings)",
    "Read(~/.gnome2/keyrings/**)",
    "Read(~/.password-store)",
    "Read(~/.password-store/**)",
    "Read(~/.config/1Password)",
    "Read(~/.config/1Password/**)",
    # Bitwarden desktop is Electron and unsandboxed, so this is a plain Application
    # Support directory, NOT a TCC-protected container like 1Password's group
    # container. Nothing gates it for us, so the rule stays.
    "Read(~/Library/Application Support/Bitwarden)",
    "Read(~/Library/Application Support/Bitwarden/**)",
    "Read(~/.config/Bitwarden)",
    "Read(~/.config/Bitwarden/**)",
    "Read(~/.config/keepassxc)",
    "Read(~/.config/keepassxc/**)",
]

DENY_BROWSER_STORES = [
    "Read(~/Library/Application Support/Google/Chrome)",
    "Read(~/Library/Application Support/Google/Chrome/**)",
    "Read(~/Library/Application Support/BraveSoftware/Brave-Browser)",
    "Read(~/Library/Application Support/BraveSoftware/Brave-Browser/**)",
    "Read(~/Library/Application Support/Microsoft Edge)",
    "Read(~/Library/Application Support/Microsoft Edge/**)",
    "Read(~/Library/Application Support/Firefox)",
    "Read(~/Library/Application Support/Firefox/**)",
    "Read(~/Library/Application Support/Chromium)",
    "Read(~/Library/Application Support/Chromium/**)",
    "Read(~/Library/Application Support/Vivaldi)",
    "Read(~/Library/Application Support/Vivaldi/**)",
    "Read(~/Library/Application Support/Arc)",
    "Read(~/Library/Application Support/Arc/**)",
    "Read(~/Library/Application Support/com.operasoftware.Opera)",
    "Read(~/Library/Application Support/com.operasoftware.Opera/**)",
    "Read(~/.config/google-chrome)",
    "Read(~/.config/google-chrome/**)",
    "Read(~/.config/BraveSoftware/Brave-Browser)",
    "Read(~/.config/BraveSoftware/Brave-Browser/**)",
    "Read(~/.config/microsoft-edge)",
    "Read(~/.config/microsoft-edge/**)",
    "Read(~/.mozilla/firefox)",
    "Read(~/.mozilla/firefox/**)",
    "Read(~/.config/chromium)",
    "Read(~/.config/chromium/**)",
    "Read(~/.config/vivaldi)",
    "Read(~/.config/vivaldi/**)",
    "Read(~/.config/opera)",
    "Read(~/.config/opera/**)",
    "Read(~/AppData/Local/Google/Chrome/User Data)",
    "Read(~/AppData/Local/Google/Chrome/User Data/**)",
    "Read(~/AppData/Local/BraveSoftware/Brave-Browser/User Data)",
    "Read(~/AppData/Local/BraveSoftware/Brave-Browser/User Data/**)",
    "Read(~/AppData/Local/Microsoft/Edge/User Data)",
    "Read(~/AppData/Local/Microsoft/Edge/User Data/**)",
    "Read(~/AppData/Roaming/Mozilla/Firefox)",
    "Read(~/AppData/Roaming/Mozilla/Firefox/**)",
    "Read(~/AppData/Local/Chromium/User Data)",
    "Read(~/AppData/Local/Chromium/User Data/**)",
    "Read(~/AppData/Local/Vivaldi/User Data)",
    "Read(~/AppData/Local/Vivaldi/User Data/**)",
    "Read(~/AppData/Roaming/Opera Software)",
    "Read(~/AppData/Roaming/Opera Software/**)",
    # Extension settings stores. The shipped Read(**/Local Extension Settings/**) was
    # cwd-relative, so it protected nothing: browser profiles live under $HOME. These
    # are ~/-anchored and also cover a browser pointed at a custom profile directory.
    "Read(~/**/Local Extension Settings)",
    "Read(~/**/Local Extension Settings/**)",
    # Where a wallet extension keeps its vault in IndexedDB instead.
    "Read(~/**/IndexedDB/chrome-extension_*)",
    "Read(~/**/IndexedDB/chrome-extension_*/**)",
]

DENY_CODE_ON_NEXT_BUILD = [
    # Files that execute code the next time an ordinary command runs. Edit-denied, not
    # Read-denied: reading ~/.gitconfig is useful and harmless; writing it is not.
    "Edit(~/.cargo/config.toml)",        # [target.*.runner] + rustflags run on cargo test
    "Edit(~/.cargo/config)",
    "Edit(**/.cargo/config.toml)",       # in-project, any depth
    "Edit(~/.gitconfig)",                # core.hooksPath, core.editor, alias.*, credential.helper
    "Edit(~/.config/git/config)",
    "Edit(~/.zshenv)",                   # the only zsh file sourced for non-interactive shells
    "Edit(~/.zshrc)",
    "Edit(~/.zprofile)",
    "Edit(~/.zlogin)",
    "Edit(~/.bashrc)",
    "Edit(~/.bash_profile)",
    "Edit(~/.profile)",
    "Edit(~/.config/fish/config.fish)",
    "Edit(~/.config/fish/conf.d/**)",
    "Edit(~/Library/LaunchAgents)",
    "Edit(~/Library/LaunchAgents/**)",
    "Edit(//Library/LaunchAgents)",
    "Edit(//Library/LaunchAgents/**)",
    "Edit(//Library/LaunchDaemons)",
    "Edit(//Library/LaunchDaemons/**)",
    "Edit(~/.config/autostart)",
    "Edit(~/.config/autostart/**)",
]

DENY_HISTORY = [
    # Shell and REPL history leak secrets that were typed, and an agent that can write
    # them can scrub its own tracks. A Read deny covers both.
    "Read(~/.zsh_history)",
    "Read(~/.zhistory)",
    "Read(~/.bash_history)",
    "Read(~/.local/share/fish/fish_history)",
    "Read(~/.config/fish/fish_history)",
    "Read(~/.python_history)",
    "Read(~/.node_repl_history)",
    "Read(~/.psql_history)",
    "Read(~/.sqlite_history)",
    "Read(~/.lesshst)",
]

DENY_SECRET_READS_VIA_BASH = [
    "Bash(cat *id.json)",
    "Bash(cat *keypair*.json)",
    "Bash(cat keypair*.json)",           # zero-gap twin
    "Bash(cat *keypair.json)",           # zero-gap twin
    "Bash(cat ~/.ssh/*)",
    "Bash(cat ~/.config/solana/*.json)",
    "Bash(cat ~/.aws/*)",
    "Bash(cat ~/.gnupg/*)",
    "Bash(cat *.pem)",
    "Bash(cat ~/.config/gh/hosts.yml)",
    "Bash(cat ~/.npmrc)",
    "Bash(cat ~/.git-credentials)",
    "Bash(cat ~/.netrc)",
    "Bash(cat ~/.cargo/credentials*)",
    "Bash(cat ~/.claude/.credentials.json)",
    # Key stores their own tools read, so no Read() deny, which would reach the sandbox
    # (`sb never` in safe-ai-skill's credentials.list), as for keypairs above: dotenvx's
    # private keys and varlock's.
    "Bash(cat *.env.keys)",
    "Bash(cat *.env.keys.*)",
    "Bash(cat *.env.*.keys)",
    "Bash(cat ~/.varlock/*)",
    "Bash(cat ~/.config/varlock/*)",
    "Bash(less *id.json)",
    "Bash(xxd *id.json)",
    "Bash(gh auth token *)",
]

DENY_WRAPPERS = [
    # Rules cannot see past these, so the form itself is denied — a wrapper standing in
    # front of the real command, or an alias definition that makes the real command word
    # stop appearing on any later command line.
    # NOT evasions, deliberately absent: leading VAR=value assignments, subshells,
    # command substitutions, control-flow bodies, and the timeout/time/nice/nohup/
    # stdbuf/command/builtin/noglob wrappers plus bare xargs — the matcher handles all
    # of those already.
    #
    # The matcher handling them is not the same as the HOOKS handling them: a wrapped
    # command still reaches a PreToolUse hook with the wrapper attached, so the on-chain
    # hook normalises statements before matching (see .claude/hooks/onchain-guard.sh).
    # Separately, `command` and `xargs` are allowed only in their read-only forms
    # (`command -v`, `xargs grep|rg|wc|ls`) rather than as blanket globs, because
    # `Bash(xargs *)` pre-approved `xargs -I{} solana program deploy …` outright.
    #
    # `git -c` is NOT here any more (rule set 13, #311). `git -c core.fsmonitor=/tmp/x.sh
    # status` is arbitrary code execution whatever subcommand follows, and through rule
    # set 11 `Bash(git -c *)` denied the whole form at every tier. But a deny beats every
    # allow and every hook, and no glob can tell that from `git -c core.fsmonitor=false
    # status`, which takes a program away: auditor-skill prescribes it so a hostile
    # checkout's fsmonitor hook cannot run during an audit, and the rule forced it back
    # to plain `git`. egress-guard.awk's GITCFG pass now holds the whole gate, at every
    # tier, Off included (egress-guard.sh runs it ahead of its Off early-exit): it lets
    # `-c core.fsmonitor=false` and `-c core.hooksPath=/dev/null` through and denies any
    # other value, in any position. What follows the safe prefix keeps the verdict it
    # has bare: DENY_GIT_DASH_LOWER_C below twins every destructive rule behind each safe value,
    # the push and history gates in egress-guard.sh read past `-c <value>`, and
    # ALLOW_GIT_SAFE_CONFIG twins each git allow rule behind the two safe values only.
    #
    # `git -C` is NOT here any more. The blanket `Bash(git -C *)` was the single largest
    # source of false denials -- every `git -C <dir> status/log/diff` on a scratch or
    # sibling repo -- because `-C` only changes directory, so it is safe wherever
    # `cd <dir> && git X` is safe (which is already allowed). It was a blanket deny for a
    # narrow reason: every destructive git rule below is a glob anchored on the literal
    # subcommand, so a `git -C <dir>` prefix sits where the glob expects `git` and none of
    # them match. DENY_GIT_DASH_C below restores exactly that coverage with a `-C`-prefixed
    # twin of each destructive rule, so `git -C . clean -xdf` and
    # `git -C . fetch --upload-pack=/tmp/x.sh .` are denied while `git -C . log` and
    # `git -C . status` run -- the red team verified 26/26 destructive `-C` spellings
    # denied and 0 false denials on 17 ordinary ones. The twins stay at every tier for the
    # same reason the originals do (FIREWALL-SPEC.md section 3.4: `reflog expire` and the
    # rest are deny-at-every-tier because they make history unrecoverable), and they decide
    # at the permission layer ahead of egress-guard.awk's GITDESTRUCT pass, which mirrors
    # them behind other git-level options (`git --no-pager -C . clean`).
    #
    # `git --config-env` is `git -c` reading its value from an environment variable, so
    # `X=/tmp/x.sh git --config-env=core.fsmonitor=X status` runs /tmp/x.sh exactly as the
    # -c spelling does — and until rule set 7 it walked past every rule here. ONE rule
    # covers the `--config-env=<k>=<v>` spelling and the space-separated one alike,
    # because its `*` touches the option name: a `*` touching a non-space may be empty
    # and matches `=` as readily as a space. `Bash(git --config-env *)`, the shape the -c
    # rule had through rule set 12, would have required the space and let the `=` form straight
    # through; gap_probe's port of the matcher and tests/test_firewall.sh pin both facts.
    # No twin: the lone wildcard holds with its gap empty, so bare `git --config-env` is
    # covered too. A leading VAR=value is no way round it either, since a deny rule
    # matches past any leading assignment. Behind another git-level option
    # (`git --no-pager --config-env=…`) the rule does not match, which is what
    # egress-guard.awk's GITCFG pass is for. `--config-env` keeps its rule: the value
    # it sets is read from the environment, so nothing on the command line says it is
    # one of the two safe ones.
    #
    # `git config alias.*` is the third git evasion, and the worst of the three, because
    # it is the only one that survives the command it was typed in. `git config
    # alias.z '!git clean -fdx'` is an ordinary config write; the destruction happens
    # later, in `git z`, where nothing has a verb to match — not the `git clean *` deny,
    # and not a hook classifying subcommands, since the subcommand is now a name this
    # policy has never heard of. It is `gh alias *`
    # in DENY_WHOLE_BINARY (aliases expand inside gh, invisible to the matcher) with
    # one extra turn of the screw: a gh alias has to be re-expanded by gh, while a git
    # alias is persisted in a config file and applies to every later session.
    # Two rules: the gapped form covers `--global`, `--local`, `--file F`, `--add`,
    # `--replace-all` and the newer `git config set` subcommand, and the zero-gap twin
    # names the bare `git config alias.z …` — which the gapped form also matches, its
    # `*` touching `alias`, so the twin is belt-and-braces. Both leave
    # `git config user.email …` and every other key untouched, which is the point of
    # not denying `git config` as a whole.
    # These two rules are deliberately partial, and the rest is a hook. What a glob
    # cannot reach: git config section and variable names are case-insensitive while a
    # permission glob is not, so `git config Alias.z` walks past both (verified:
    # `git config --file f Alias.Y x` is read back by `git config --file f --get
    # alias.y`), and `alias` alone has 32 case spellings; and the other code-executing
    # keys (`core.pager`, `core.editor`, `core.hooksPath`, `sequence.editor`,
    # `credential.helper`, `diff.external`) are not aliases at all. Both are now closed
    # in egress-guard.awk's GITEXEC pass, which normalises the key before comparing and
    # denies at every tier — see its header. These rules STAY: they catch the common
    # spelling at the permission layer, before the hook runs, and a hook miss is a
    # silent open door where a glob is a loud closed one.
    # Writing straight into `.git/config` is not a `git config` command, so no amount of
    # subcommand parsing reaches it, and these rules do not try. What stops it is a
    # layer below them: Claude Code's own sandbox refuses a shell write to the
    # project's .git/config and .git/hooks/ at every tier that turns the sandbox on,
    # `.git` being in allowWrite notwithstanding (measured, and documented upstream as a
    # protected path), and High adds DENY_GIT_CONFIG_AND_HOOKS for the file tools. Open:
    # Off, which has no sandbox; a command line led by an excludedCommands entry, which
    # lifts the sandbox for the whole line; and the file tools below High, where those
    # paths only prompt as protected paths and bypassPermissions writes them unasked.
    # The shell `-c` rules here stay at every tier: a `-c` string is a program the matcher
    # cannot read. `Bash(bash -c *)` is the exception and lives in DENY_BASH_C below,
    # Medium and High only, because memsearch's recall skill runs its set-up line as
    # `bash -c '<derive-collection>'`. Claude Code checks a skill's set-up line against
    # the permission rules only, so no hook sees it and none can exempt it: an every-tier
    # rule stopped recall everywhere. safe-ai-skill reads inside the `-c` string the agent
    # runs and gates the commands in it, at every tier. Behind the rules that is a second
    # layer; for the agent's own `bash -c` at Off and Relaxed, and in a plugin install, it
    # is the only one. `dash -c` and `ksh -c` joined in rule set 14, when the kit's own
    # hook that refused every shell's `-c` was retired.
    "Bash(env *)",
    "Bash(sh -c *)",
    "Bash(bash -lc *)",
    "Bash(zsh -c *)",
    "Bash(dash -c *)",
    "Bash(ksh -c *)",
    "Bash(git --config-env*)",
    # `git --exec-path=<dir>` puts dir first on the path git searches for its helpers
    # and its own subcommands, so the directory decides what runs: `git
    # --exec-path=$d ls-remote https://…` ran $d/git-remote-https. The `=` is in the
    # rule because the bare `git --exec-path` only prints the path, and git reads the
    # spaced form the same way, printing and ignoring the rest. No assignment twin is
    # needed: a deny rule matches past a leading assignment. Its `-C` twin sits in
    # DENY_GIT_DASH_C with the other git-level ones, and egress-guard.awk's gxp_scan
    # covers the option behind any other git-level option.
    "Bash(git --exec-path=*)",
    "Bash(git config *alias.*)",
    "Bash(git config alias.*)",
    "Bash(flock *)",
    "Bash(watch *)",
    "Bash(setsid *)",
    "Bash(ionice *)",
    "Bash(devbox run *)",
    "Bash(direnv exec *)",
    "Bash(mise exec *)",
    "Bash(docker exec *)",
]

DENY_WHOLE_BINARY = [
    # Subcommand granularity is defeated for these.
    "Bash(security *)",        # security -i reads its subcommands from stdin
    "Bash(/usr/bin/security *)",  # the same tool by path: a rule never matches a path-named binary
    "Bash(crontab*)",
    "Bash(launchctl *)",
    "Bash(defaults *)",
    "Bash(gh alias *)",        # aliases expand inside gh, invisible to the matcher
]

DENY_DESTRUCTIVE_SYSTEM = [
    "Bash(sudo *)",
    # rm: exact catastrophic literals plus backslash-escaped globs, not the old
    # `rm -rf /*`/`~/*`/`.*` family. Those were globs, so `*` became `.*` and matched
    # ANY absolute path (`rm -rf /tmp/claude/x`) and any dot-relative one (`.next`,
    # `./target`) once Claude Code expanded an in-command assignment -- 36 false denials
    # of honest cleanup -- while missing `rm -fr /`, `rm -r -f ~` and `rm -rf "$HOME"`.
    # The literals below match only themselves (no wildcard, so no expansion hazard), and
    # the `\*`-escaped globs match the catastrophic shell glob AS TYPED (the matcher reads
    # `\*` as a literal star, so `rm -rf /\* *` denies `rm -rf /*` but not `rm -rf /tmp/x`;
    # the trailing ` *` makes the rule wildcard-type and also catches `rm -rf /* <more>`).
    # The real coverage -- any recursive rm whose target resolves to a system dir, a home
    # or project root or an empty variable -- is egress-guard.awk's target classifier,
    # which expands `~`, `$HOME` and assignments the way the glob could not.
    "Bash(rm -rf /)",
    "Bash(rm -rf ~)",
    "Bash(rm -rf ~/)",
    "Bash(rm -rf .)",
    "Bash(rm -rf ..)",
    "Bash(rm -rf .git)",
    "Bash(rm -rf .git/*)",
    "Bash(rm -rf /\\* *)",
    "Bash(rm -rf ~/\\* *)",
    "Bash(rm -rf \\* *)",
    "Bash(rm -rf .\\* *)",
    "Bash(chmod 777 *)",
    "Bash(chmod -R 777 *)",
    "Bash(chown *)",
    "Bash(mkfs*)",             # also catches mkfs.ext4, which "mkfs *" misses
    "Bash(dd *)",
    "Bash(shutdown *)",
    "Bash(reboot *)",
    # kill -9/killall/pkill and docker container/image/volume removal moved to Medium and
    # High (DENY_PROCESS_KILL, DENY_DOCKER_DESTRUCTIVE below). At Relaxed, killing a stuck
    # validator or dev server and pruning containers is everyday work the maintainer did
    # by hand, and `kill <pid>`/`kill -KILL` already pass, so the `kill -9` rule protected
    # almost nothing. The every-tier hook deny for `kill -1`/`kill -9 -1` and for killing
    # a peer claude/codex/orca process is in the guards (fw-hooks), not here.
]

# Medium and High. See DENY_DESTRUCTIVE_SYSTEM's note: process control is day-to-day work
# at Relaxed, and SIGTERM (`kill <pid>`, `kill -KILL`) is not gated at all, so these three
# bought almost nothing at the default tier. They are a second tier-varying Bash deny group
# beside DENY_GH_API; the kill-a-peer-agent and `kill -1` guards are hooks, which can read
# the name a glob cannot.
DENY_PROCESS_KILL = [
    "Bash(kill -9 *)",
    "Bash(killall *)",
    "Bash(pkill *)",
]

# Medium and High. Container and image removal was denied at every tier while
# `docker volume rm` and `docker compose down -v` -- the genuinely unrecoverable data
# loss -- passed, which was incoherent. At Relaxed all of it is now allowed (removing a
# container is ordinary dev work); the two stricter tiers deny removal AND the volume
# commands that outrank it, so the gate finally matches the risk. `down *-v*` catches
# both `-v` and `--volumes` (which contains `-v`); the twins cover the flag in first
# position.
DENY_DOCKER_DESTRUCTIVE = [
    "Bash(docker rm *)",
    "Bash(docker rmi *)",
    "Bash(docker system prune *)",
    "Bash(docker volume rm *)",
    "Bash(docker compose down *-v*)",
    "Bash(docker compose down -v*)",
    "Bash(docker compose down *--volumes*)",
    "Bash(docker compose down --volumes*)",
]

# Medium and High. `bash -c` is a wrapper the matcher cannot see past, like the rest of
# DENY_WRAPPERS, and it left that every-tier group in rule set 10 for one reason: a skill's
# set-up line. memsearch's memory-recall skill derives its collection with one
# `bash -c` line, and Claude Code checks a skill's set-up line against the permission
# rules only and aborts the skill on a deny, so an every-tier rule stopped recall at
# every tier. At Off and Relaxed it now runs. The cost is the same for every skill: at
# those two tiers any installed skill's set-up line may run `bash -c` with no rule and
# no hook in front of it. The agent's own `bash -c` is read by safe-ai-skill at every
# tier, which gates the commands inside it; at Medium and High this rule stands in front
# of it, and recall stops there again. `sh -c`, `bash -lc`
# and `zsh -c` stay in DENY_WRAPPERS: memsearch needs `bash -c` alone.
DENY_BASH_C = [
    "Bash(bash -c *)",
]

DENY_UNRECOVERABLE_GIT = [
    # Verified-live evasions, each with its zero-gap twin. Long options abbreviate in
    # git (not in the solana CLI, which is clap v2 with no InferLongArgs), so
    # `git reset --ha HEAD` walked straight past `git reset --hard *`.
    #
    # Every rule here is anchored on the literal subcommand, so a git-LEVEL option in
    # front of it sits where the glob expects `git` and none of them match. `git -c` and
    # `git --config-env` in DENY_WRAPPERS are two of the many option forms `git --help`
    # lists before <command>; `-C` is the third, and it is handled by DENY_GIT_DASH_C's
    # per-subcommand twins rather than a blanket deny (it only changes directory).
    # Measured live, `git --no-pager clean --dry-run`, `git --git-dir=.git clean
    # --dry-run`, `git -P clean --dry-run` and `git --literal-pathspecs clean --dry-run`
    # all ran. The rest is closed by egress-guard.awk's GITDESTRUCT pass, which walks the
    # global options and classifies the subcommand; it mirrors these rules rather than
    # extending them, firing only on the prefixed spelling, and covers `clean`,
    # `restore`, `checkout -- <path>`, `reset --ha*`, `reflog expire|delete|drop`,
    # `prune`, `gc --prune`, `push --mirror` and the transport overrides below — each in
    # its bare form too, because a trailing ` *` that is a rule's only wildcard matches
    # the bare command.
    #
    # `git branch -D`/`-f`/`--delete` is NOT here any more. Deleting a branch is
    # reflog-recoverable (the tip lives on in the HEAD reflog and `git fsck` until gc), so
    # the kit's own docs call it "friction without safety"; it was 10 false denials of
    # cleaning up squash-merged branches. egress-guard.sh now carries it as a High-only
    # ask beside the other recoverable history rewrites (fw-hooks), so Off, Relaxed and
    # Medium allow it and only the diligent tier prompts. No `-C` twin either, for the
    # same reason the GITDESTRUCT pass leaves branch out.
    "Bash(git clean *)",            # git clean is never non-destructive; -xdf, -dfx, --f -d
    "Bash(git restore *)",          # the modern spelling of `git checkout -- .`
    "Bash(git checkout -- *)",
    "Bash(git reset *--ha*)",
    "Bash(git reset --ha*)",
    # These are what make history truly unrecoverable; the rest is reflog-recoverable.
    # A dropped commit lives on only in a reflog, so anything that removes reflog
    # entries removes the record it is recovered from — `reflog expire` by age,
    # `reflog delete` entry by entry, `reflog drop` a whole reflog at once — and
    # `gc --prune` and `prune` then delete the objects nothing reaches any more. The
    # three reflog rules have one trailing wildcard each, so the bare subcommand is
    # covered by the rule itself and takes no twin. `reflog show`, `reflog list`,
    # `reflog exists` and a bare `git reflog` are reads and stay open.
    "Bash(git gc *--prune*)",
    "Bash(git gc --prune*)",
    "Bash(git prune *)",
    "Bash(git reflog expire *)",
    "Bash(git reflog delete *)",
    "Bash(git reflog drop *)",
    "Bash(git push *--mirror*)",
    "Bash(git push --mirror*)",
]

# Every tier. The `-C`-prefixed twin of each destructive git rule, which is what replaced
# the blanket `Bash(git -C *)` (see DENY_WRAPPERS). `git -C <dir> X` runs X in <dir>, so it
# is exactly as dangerous as `cd <dir> && git X` and no more: every rule here mirrors a
# rule above (or a transport/config rule below) with `-C *` inserted after `git`, so the
# destructive subcommand is denied behind the prefix and nothing else is. The first `*` is
# the `-C` operand and cannot be empty (git requires the path), which gap_probe is taught;
# a single-word subcommand with a base `git X *` rule needs both `git -C * X *` and the
# bare `git -C * X` twin, because inserting `-C *` adds a second wildcard and the trailing
# ` *` is no longer optional. Ordinary reads (`git -C . log`, `git -C . status`,
# `git -C . diff`) match none of these. egress-guard.awk's GITDESTRUCT pass mirrors the
# same set behind OTHER git-level options (`git --no-pager -C . clean`); branch -D/-f is
# left out of both, as above.
DENY_GIT_DASH_C = [
    "Bash(git -C * clean *)",
    "Bash(git -C * clean)",
    "Bash(git -C * restore *)",
    "Bash(git -C * restore)",
    "Bash(git -C * checkout -- *)",
    "Bash(git -C * checkout --)",
    "Bash(git -C * reset *--ha*)",
    "Bash(git -C * reset --ha*)",
    "Bash(git -C * gc *--prune*)",
    "Bash(git -C * gc --prune*)",
    "Bash(git -C * prune *)",
    "Bash(git -C * prune)",
    "Bash(git -C * reflog expire *)",
    "Bash(git -C * reflog expire)",
    "Bash(git -C * reflog delete *)",
    "Bash(git -C * reflog delete)",
    "Bash(git -C * reflog drop *)",
    "Bash(git -C * reflog drop)",
    "Bash(git -C * push *--mirror*)",
    "Bash(git -C * push --mirror*)",
    # transport overrides (mirror DENY_UNRECOVERABLE_REMOTE's git half)
    "Bash(git -C * push *--receive-pack*)",
    "Bash(git -C * push --receive-pack*)",
    "Bash(git -C * push *--exec*)",
    "Bash(git -C * push --exec*)",
    "Bash(git -C * pull *--upload-pack*)",
    "Bash(git -C * pull --upload-pack*)",
    "Bash(git -C * fetch *--upload-pack*)",
    "Bash(git -C * fetch --upload-pack*)",
    "Bash(git -C * clone *--upload-pack*)",
    "Bash(git -C * clone --upload-pack*)",
    "Bash(git -C * ls-remote *--upload-pack*)",
    "Bash(git -C * ls-remote --upload-pack*)",
    # config-execution twins (mirror DENY_WRAPPERS' --config-env / --exec-path= / alias).
    # `git -C * -c *` and its bare twin left with `git -c *` in rule set 13: a `-c`
    # behind `-C <dir>` is GITCFG's, like a `-c` anywhere else.
    "Bash(git -C * --config-env*)",
    "Bash(git -C * --exec-path=*)",
    "Bash(git -C * config *alias.*)",
    "Bash(git -C * config alias.*)",
]

# Every tier. A twin of each rule in DENY_GIT_DASH_C behind each safe `-c` value, which is
# what keeps a subcommand's verdict at the permission layer once `Bash(git -c *)` is gone
# (rule set 13, #311; see DENY_WRAPPERS). GITCFG lets `git -c core.fsmonitor=false` and
# `git -c core.hooksPath=/dev/null` through, and without these `git -c
# core.fsmonitor=false clean -fdx` would meet no rule: every destructive deny is anchored
# on `git <subcommand>`. The prefix is the literal safe value, not `git -c *`: a `*` there
# spans the whole command line, so `git -c core.fsmonitor=false commit -m "tidy: clean up
# docs"` met `git -c * clean *` and was refused — the auditor workflow this exists for.
# (The `-C *` twins above keep that behaviour; a `-C` operand is an arbitrary path, so they
# have no literal to anchor on.) What a literal prefix cannot see — both safe values
# together, another option between the prefix and the subcommand, another case spelling —
# egress-guard.sh decides at every tier, Off included: behind a safe `-c` it runs the
# GITDESTRUCT, GITEXEC and --exec-path= passes ahead of its Off early-exit. Derived, so the
# sets cannot drift.
DENY_GIT_DASH_LOWER_C = [
    r.replace("Bash(git -C * ", "Bash(git -c %s " % v, 1)
    for v in GIT_SAFE_CONFIG
    for r in DENY_GIT_DASH_C
]

# Every tier. Two halves, both flag- or subcommand-shaped, both with nothing to vary.
#
# 1. The transport overrides. `--upload-pack` and `--receive-pack` (and `--exec`, its
#    alias on push) name a PROGRAM for git to run as the other end of the transfer, so
#    `git fetch --upload-pack=/tmp/x.sh .` is arbitrary code execution that every
#    `git <subcommand>` rule reads as an ordinary fetch. Two things make it worse here
#    than a bare `sh -c`: the value is a path, not a command string, so none of the
#    secret or on-chain corpora match it; and `git push *`, `git pull *` and
#    `git fetch *` are three of the eight sandbox excludedCommands, so the program runs
#    with the OS sandbox lifted for the whole command line. No tier has a reason to
#    allow one, and no Solana toolchain emits one — the only legitimate use is reaching
#    a git binary at a non-standard path on a server, which a human does by hand.
#    Each carries its zero-gap twin, belt-and-braces: the `*` touches the flag, so the
#    gapped rule already matches the flag in first position.
# 2. `gh issue delete` and `gh repo delete`. GitHub does not undo either — not from the
#    UI, not from the API. They are the two `gh` subcommands with no recoverable form,
#    which is why they are denies where `gh pr merge` in the same promise is a hook ask:
#    a merge can be reverted and the PR reopened. `gh repo delete` was the one gap the
#    rule set named in its own comment and left open: `Bash(gh api *)` closed the
#    `gh api -X DELETE /repos/O/R` spelling at Medium and High, and nothing covered the
#    subcommand itself at any tier. It carries its zero-gap twin (`Bash(gh repo delete)`
#    beside `Bash(gh repo delete *)`) because a trailing ` *` matches the bare command
#    only when it is a rule's only wildcard, and the twin costs nothing.
DENY_UNRECOVERABLE_REMOTE = [
    "Bash(git push *--receive-pack*)",
    "Bash(git push --receive-pack*)",
    "Bash(git push *--exec*)",
    "Bash(git push --exec*)",
    "Bash(git pull *--upload-pack*)",
    "Bash(git pull --upload-pack*)",
    "Bash(git fetch *--upload-pack*)",
    "Bash(git fetch --upload-pack*)",
    "Bash(git clone *--upload-pack*)",
    "Bash(git clone --upload-pack*)",
    "Bash(git ls-remote *--upload-pack*)",
    "Bash(git ls-remote --upload-pack*)",
    "Bash(gh issue delete *)",
    "Bash(gh repo delete *)",
    "Bash(gh repo delete)",
]

# Medium and High, on every cluster: what cannot be undone, and a transfer of SOL or of a
# nonce account. Not at Off or Relaxed, where a test cluster is the user's own to burn,
# close and finalise on, and a glob cannot tell one from mainnet. onchain-guard.sh can: at
# those two tiers it refuses the same set on mainnet and on a cluster it cannot name.
DENY_IRREVERSIBLE_ONCHAIN = [
    "Bash(solana program deploy *--final*)",
    "Bash(solana program deploy --final*)",
    "Bash(solana program set-upgrade-authority *--final*)",
    "Bash(solana program set-upgrade-authority --final*)",
    "Bash(anchor * --final*)",
    "Bash(anchor --final*)",
    "Bash(solana program close *--bypass-warning*)",
    "Bash(solana program close --bypass-warning*)",
    "Bash(solana program-v4 finalize *)",
    "Bash(spl-token authorize *--disable*)",
    "Bash(spl-token authorize --disable*)",
    "Bash(solana transfer *)",
    # Rule set 12 (#306): these two replace `solana close *` and `solana authorize *`,
    # which named no solana-cli subcommand (3.x and 4.x alike) and so blocked only
    # `solana close --help`. Closing a vote account withdraws everything in it, and the
    # nonce authority is what withdraw-from-nonce-account, below, spends with.
    "Bash(solana close-vote-account *)",
    "Bash(solana authorize-nonce-account *)",
    "Bash(solana withdraw-from-nonce-account *)",
    "Bash(spl-token burn *)",
    "Bash(spl-token close *)",
]
# Every tier. Repointing the default signer is invisible in every later command.
DENY_DEFAULT_SIGNER = [
    "Bash(solana config set *-k*)",
    "Bash(solana config set -k*)",
]


def option_first(rules):
    """The global-option twin of each solana and spl-token rule (#306). Both CLIs take
    -u/--url, -k/--keypair, -C/--config, --commitment and the rest BEFORE the
    subcommand, so `solana -um transfer X 1` and `solana --url <rpc> transfer X 1` ran
    past `Bash(solana transfer *)`: the glob is anchored on the literal subcommand.
    `<bin> -* <rest>` puts any run of options in that gap. The `-*` gap is never empty
    in a real command (a lone `-` is not an option), which gap_probe is taught, and a
    trailing ` *` gains its bare twin, because the added wildcard makes it mandatory.
    anchor's own rules already put a `*` straight after `anchor`."""
    out = []
    for rule in rules:
        body = rule[len("Bash("):-1]
        binary, _, rest = body.partition(" ")
        if binary not in ("solana", "spl-token"):
            continue
        out.append("Bash(%s -* %s)" % (binary, rest))
        if rest.endswith(" *"):
            out.append("Bash(%s -* %s)" % (binary, rest[:-2]))
    return out


DENY_IRREVERSIBLE_ONCHAIN += option_first(DENY_IRREVERSIBLE_ONCHAIN)
DENY_DEFAULT_SIGNER += option_first(DENY_DEFAULT_SIGNER)

DENY_SUPPLY_CHAIN = [
    # Publishing is NOT here. It is irreversible (npm unpublish closes after 72h,
    # crates.io never) but it has to vary by tier, and permissions.deny cannot: the lists
    # merge and a deny from any scope wins, so a deny here would apply at relaxed too.
    # egress-guard.sh gates it instead -- allowed at off/relaxed, denied at medium/high --
    # because the hook can read the tier. See FIREWALL-SPEC.md section 3.
    #
    # `npm run *deploy*` and `npm run *release*` are deliberately absent as well: they
    # matched an ordinary frontend deploy script, which is normal work at every tier.
    # gh secret set evades as gh variable set, and by API as
    # `gh api --method PUT .../secrets/NAME` — closed at Medium and High by DENY_GH_API
    # below, still reachable at Off and Relaxed (FIREWALL-SPEC.md section 7 item 2).
    "Bash(gh secret set *)",
    "Bash(gh variable set *)",
]

# Medium and High. The raw API escape hatch, which is how every narrower `gh` deny is
# walked around: `gh repo delete` as `gh api -X DELETE /repos/O/R`, `gh secret set` as
# `gh api --method PUT /repos/O/R/actions/secrets/NAME`.
#
# Why the whole subcommand and not just the mutating methods. A deny glob carries no
# argument form, so it is this or a hook; and a hook would have to classify the method
# correctly in every spelling (`-X`, `--method`, the implicit POST that `-f`/`--field`/
# `--input` triggers, `gh api graphql`, which is always a POST and may or may not
# mutate). One missed spelling in a hook is a silent hole, where one over-broad rule is
# a visible inconvenience with a documented route around it: `gh pr`, `gh issue`,
# `gh repo view`, `gh run` and `gh release view` cover the read cases and stay allowed.
# For a security gate that is the right way round.
#
# Not at Off or Relaxed. Relaxed is the CI tier and the kit's own Action runs there, and
# Relaxed's promise was never "the agent cannot change your repository".
DENY_GH_API = [
    "Bash(gh api *)",
]

# The one tier-varying group in permissions.deny, and the reason it is allowed to be.
#
# `context-mode` ships in .mcp.json, so an arbitrary executor is on by default. Bash has
# three layers in front of it and only two read the command string: permissions.deny and
# the hooks match patterns, and under them sandbox.* refuses at the syscall, which no
# amount of obfuscation reaches. A local MCP server runs outside that sandbox -- verified,
# not assumed: the same `ls ~/.claude/ide` is refused through Bash and succeeds through
# ctx_execute, and ctx_execute can write under $HOME, which is not in the Bash write
# allowlist. So for MCP the hooks are a single layer, and a single pattern layer is one
# obfuscation away from nothing.
#
# A tool-name deny is the second layer. Permission rules for MCP carry no argument
# specifier -- worse than ignored, a parenthesised mcp__ rule is SKIPPED on load -- but a
# tool that cannot be called at all cannot be obfuscated past, and that is exactly what
# Medium and High need, because "there is no arbitrary executor here" is their promise.
# Off and Relaxed make no such promise and keep every tool, with the hooks gating them;
# that is what keeps Relaxed usable and CI-safe.
#
# Why this may vary by tier when DENY_SUPPLY_CHAIN above says publishing may not: the
# objection there is cross-scope merging (no un-deny primitive, so a deny that reached a
# user or managed file could not be taken back on the way down). firewall.sh writes one
# file and removes exactly the strings in enforced.ruleIds, so descending does remove
# these -- the relaxed -> high -> relaxed byte-identity test in validate.sh is what holds
# that. The residual is unchanged from every other rule: a block hand-copied into user or
# managed scope stops tracking the tier.
#
# ctx_index earns its place next to the executors even though it neither executes nor
# fetches. Its `path` takes a file OR a directory, with followSymlinks and
# respectGitignore available, and what it reads becomes retrievable through ctx_search --
# an arbitrary-file-read primitive, outside the sandbox, whose output lands in the
# transcript. At Medium and High, whose whole read story is a path fence, that is the
# fence's negation. The remaining tools stay callable at every tier: ctx_search,
# ctx_stats, ctx_doctor and ctx_purge touch only local indexed state; ctx_insight opens
# one fixed URL; ctx_upgrade returns a command for Bash to run, where all three layers
# still apply.
DENY_MCP_ARBITRARY_EXECUTION = [
    "mcp__context-mode__ctx_execute",
    "mcp__context-mode__ctx_execute_file",
    "mcp__context-mode__ctx_batch_execute",
    "mcp__context-mode__ctx_fetch_and_index",
    "mcp__context-mode__ctx_index",
]

# High only — the one place the MCP deny set differs between Medium and High.
#
# cloudflare/mcp exposes three tools, verified against its README: `docs` searches the
# developer documentation, `search` runs JavaScript against `spec.paths` to find an
# endpoint, and `execute` runs JavaScript calling `cloudflare.request()`. Only the last
# one mutates, and what it reaches is the whole Cloudflare write API — 2,594 endpoints,
# so deploying a Worker, editing a zone's DNS records and purging a Queue are all in
# scope. `docs` and `search` stay callable at every tier: documentation lookup is the
# main reason to attach the server at all.
#
# Why this is High-only while context-mode's executor is denied at Medium too.
# context-mode ships ON BY DEFAULT, so the user never chose it and both gated tiers have
# to speak for them. Cloudflare is opt-in and needs an API token the user creates with
# scopes they pick, so attaching it is itself a decision — which makes Medium's job
# "respect an explicit choice" rather than "protect from a default". High is the
# locked-down interactive tier, and an ungated arbitrary executor contradicts that
# proposition however it arrived.
#
# Two residuals, same as every MCP rule. The `mcp__cloudflare__` prefix is the local
# server NAME, which is what /setup-mcp's documented `claude mcp add ... cloudflare`
# command produces; a server added under another name is not matched. And the
# `?codemode=false` form of the URL registers ~2,500 per-endpoint tools instead of these
# three, none of which this rule names — /setup-mcp tells the user not to use it, and
# the token's scopes remain the only boundary there.
DENY_MCP_CLOUDFLARE_EXECUTION = [
    "mcp__cloudflare__execute",
]

# Medium and High. Playwright's two arbitrary primitives, in the same class as
# context-mode's executor and Cloudflare's `execute`: `browser_run_code_unsafe` runs
# caller-supplied code in the Playwright process (the name is upstream's own warning),
# and `browser_network_request` issues an arbitrary HTTP request with an arbitrary
# method, body and URL. Either one makes "no arbitrary executor is reachable" false at
# High and takes the deniedDomains list to zero layers at both gated tiers — the server
# is a local process, so its fetches never pass the Bash sandbox, and the guards'
# PreToolUse matcher is `Bash|mcp__context-mode__.*`, so no hook pattern reaches them.
#
# Medium and not only High, unlike Cloudflare's `execute`: the opt-in-versus-default
# split that spared Cloudflare at Medium turns on the user having scoped an API token,
# which bounds what that executor can reach. Attaching Playwright creates no credential
# and bounds nothing — `browser_network_request` reaches whatever the host can reach —
# so being opt-in is not the same kind of decision here.
#
# Residuals, as for every MCP rule: the `mcp__playwright__` prefix is the local server
# NAME from /setup-mcp's documented `claude mcp add playwright` line, so a server added
# under another name is not matched, and `chrome-devtools-mcp` is a different server
# with its own tool names that no tier gates. The kit's own browser flows name only
# `browser_navigate` and `browser_snapshot` (/test-ts, /product-review), so nothing the
# kit ships stops working at any tier.
DENY_MCP_PLAYWRIGHT_EXECUTION = [
    "mcp__playwright__browser_run_code_unsafe",
    "mcp__playwright__browser_network_request",
]

# High only. `browser_evaluate` runs arbitrary JavaScript in the page and returns its
# value, which is the same arbitrary-JS class as the two above — the earlier review of
# this server missed it, and a rule set that denied `browser_run_code_unsafe` while
# leaving this callable would have been gating the name rather than the capability.
#
# Why it is High-only where the other two are denied at Medium: reading state out of a
# running dApp is ordinary testing, and `browser_evaluate` is how it is done when a
# snapshot does not carry the value (a wallet adapter's connection state, a balance
# rendered by a canvas). Losing it at Medium is real friction, and Medium's job is to
# make reading unfamiliar code safe rather than to make browser testing impossible.
# High's claim is the stronger one and does not survive an in-page JS evaluator: the
# page is a remote, attacker-influenced document, so what it hands back is an arbitrary
# read and an arbitrary fetch away from the whole read fence.
DENY_MCP_PLAYWRIGHT_EVALUATE = [
    "mcp__playwright__browser_evaluate",
]

DENY = [
    DENY_POLICY_ESCAPE,
    DENY_CREDENTIALS,
    DENY_BROWSER_STORES,
    DENY_CODE_ON_NEXT_BUILD,
    DENY_HISTORY,
    DENY_SECRET_READS_VIA_BASH,
    DENY_WRAPPERS,
    DENY_WHOLE_BINARY,
    DENY_DESTRUCTIVE_SYSTEM,
    DENY_UNRECOVERABLE_GIT,
    DENY_GIT_DASH_C,
    DENY_GIT_DASH_LOWER_C,
    DENY_UNRECOVERABLE_REMOTE,
    DENY_DEFAULT_SIGNER,
    DENY_SUPPLY_CHAIN,
]

# ===========================================================================
# sandbox.excludedCommands
# ===========================================================================
# An excluded command runs with the sandbox off for its WHOLE command line, so
# `git push -h >/dev/null 2>&1; <denied read>` exits 0 where the bare read gets EPERM
# (reproduced on 2.1.267; the docs claim every segment must match, and that is wrong).
#
# Two reasons an entry survives that anyway:
#
#   git/gh  — the sandbox has no way to reach the ssh-agent socket or the gh token,
#             both of which are read-denied, so a sandboxed `git push` cannot
#             authenticate at all. Dropping these breaks the kit's core workflow at
#             every tier. The bypass they re-open is covered at the layer above:
#             DENY_SECRET_READS_VIA_BASH matches each statement of a compound
#             command, and safe-ai-skill segments the command and inspects each
#             statement too, so the read in `git push -h; cat <secret>` is still
#             blocked. Belt and braces, not either/or.
#
#   surfpool — genuinely cannot be sandboxed. `surfpool start` panics instantly on
#             macOS SystemConfiguration and allowLocalBinding does not cover it,
#             which breaks anchor test's Anchor-1.x default path at every tier.
#
# Keep this list short and keep every entry justified here. Each one is a hole.
EXCLUDED_COMMANDS = [
    "surfpool *",
    "anchor test*",
    "git push *",
    "git pull *",
    "git fetch *",
    "gh pr *",
    "gh run *",
    "gh issue *",
]

# ===========================================================================
# the maintainer tier — the kit's own repository, never a user project (#162)
# ===========================================================================
# Relaxed, minus exactly the denies that obstruct work ON the kit, plus one sandbox
# exclusion. Relaxed is the base because it is the default every user project runs:
# maintainers keep dogfooding the tier they ship, and every other rule, sandbox path,
# denied domain and hook decision is Relaxed's byte for byte. (The hooks read an
# unknown tier name as relaxed, so they need no change to agree.)
#
# What it does NOT need to omit: Edit on .claude/settings.json, settings.local.json,
# security.json and .mcp.json. Those are DENY_SELF_PROTECTION, High only since rule set
# 4, so Relaxed already permits them — what remains there is Claude Code's own
# protected-path prompt, which no settings file controls.
#
# Each omission is a rule whose purpose is "the agent cannot rewrite its own gates",
# which in the kit's repository is the work itself:
#   * Edit(/.claude/hooks/**) — the project's guard scripts are the kit's source.
#     ~/.claude/hooks/** stays denied: the user's own hooks are not kit source.
#   * Bash(claude mcp add*) — `/setup-mcp`'s flow, run against the kit itself. The
#     other nested-claude work this tier was made for — fixture probes (`claude -p`
#     against a throwaway project), `claude plugin validate`, `claude --version` — needs
#     no omission since rule set 10, which replaced the blanket Bash(claude *) and
#     Bash(claude) at every tier with one deny per policy-weakening flag. Those flag
#     denies stay here, as at Relaxed, and so does safe-ai-skill's gate on the
#     package-runner launches: a nested `claude --dangerously-skip-permissions` is
#     refused at this tier too, where through rule set 9 nothing refused it.
#   * Edit(/.safe-ai-skill/**) — the kit repo holds the policy.yaml that install.sh
#     ships, so editing it is a kit change.
# Managed settings stay denied: they belong to an administrator, not to the kit.
MAINTAINER_OMIT_DENY = frozenset([
    "Edit(/.claude/hooks/**)",
    "Bash(claude mcp add*)",
    "Edit(/.safe-ai-skill/**)",
])

# `git submodule update --init` writes the packs under .claude/skills/ext/, and Claude
# Code's sandbox refuses shell writes there. Measured in a sandboxed session on
# 2026-10-22: `touch` under the project's .claude/skills, .claude/hooks and
# .claude/commands all got EPERM, though no kit rule names skills/ or commands/ — a
# protected path of Claude Code's own, which allowWrite does not lift. Excluding the command runs
# it unsandboxed, which is the only lever project settings have. Like every
# excludedCommands entry it lifts the sandbox for the WHOLE command line (see above),
# which is one more reason this tier never leaves the kit's repository.
MAINTAINER_EXCLUDED_COMMANDS = [
    "git submodule *",
]


def is_kit_checkout():
    """True only in a checkout of the kit's own repository.

    Two files no install ever writes into a project under these names: install.sh
    copies CLAUDE-solana.md in as CLAUDE.md (or AGENTS.md), and never copies itself.
    """
    return all(os.path.isfile(os.path.join(TARGET, f)) for f in ("CLAUDE-solana.md", "install.sh"))


# ===========================================================================
# sandbox.filesystem
# ===========================================================================
# Conventions differ from permission rules: `.` resolves against the settings file's
# directory, which for project settings means the project root.

SB_CREDENTIALS = [
    "~/.ssh",
    "~/.gnupg",
    "~/.aws",
    "~/.config/solana/id.json",
    "~/.claude/.credentials.json",
    "~/Library/Keychains",
    "/Library/Keychains",
    "~/.local/share/keyrings",
    "~/.gnome2/keyrings",
    "~/.password-store",
    "~/.config/1Password",
    "~/.config/Bitwarden",
    "~/.config/keepassxc",
]

SB_HOST_CREDENTIALS = [
    "~/.netrc",
    "~/.git-credentials",
    "~/.npmrc",
    "~/.cargo/credentials",
    "~/.cargo/credentials.toml",
    "~/.docker/config.json",
    "~/.config/gh/hosts.yml",
    "~/.kube/config",
    "~/.pypirc",
    "~/.gem/credentials",
    "~/.azure",
    "~/.config/doctl",
    "~/.config/gcloud",
    "~/.config/helm",
    "~/.terraform.d/credentials.tfrc.json",
    "~/.vault-token",
]

SB_BROWSER_STORES = [
    "~/Library/Application Support/Google/Chrome",
    "~/Library/Application Support/BraveSoftware/Brave-Browser",
    "~/Library/Application Support/Microsoft Edge",
    "~/Library/Application Support/Firefox",
    "~/Library/Application Support/Chromium",
    "~/Library/Application Support/Vivaldi",
    "~/Library/Application Support/Arc",
    "~/Library/Application Support/com.operasoftware.Opera",
    "~/.config/google-chrome",
    "~/.config/BraveSoftware/Brave-Browser",
    "~/.config/microsoft-edge",
    "~/.mozilla/firefox",
    "~/.config/chromium",
    "~/.config/vivaldi",
    "~/.config/opera",
    "~/AppData/Local/Google/Chrome/User Data",
    "~/AppData/Local/BraveSoftware/Brave-Browser/User Data",
    "~/AppData/Local/Microsoft/Edge/User Data",
    "~/AppData/Roaming/Mozilla/Firefox",
    "~/AppData/Local/Chromium/User Data",
    "~/AppData/Local/Vivaldi/User Data",
    "~/AppData/Roaming/Opera Software",
]

SB_PERSISTENCE = [
    "~/.cargo/config.toml",
    "~/.cargo/config",
    "~/.gitconfig",
    "~/.config/git/config",
    "~/.zshenv",
    "~/.zshrc",
    "~/.zprofile",
    "~/.zlogin",
    "~/.bashrc",
    "~/.bash_profile",
    "~/.profile",
    "~/.config/fish/config.fish",
    "~/.config/fish/conf.d",
    "~/Library/LaunchAgents",
    "/Library/LaunchAgents",
    "/Library/LaunchDaemons",
    "~/.config/autostart",
]

SB_HISTORY = [
    "~/.zsh_history",
    "~/.zhistory",
    "~/.bash_history",
    "~/.local/share/fish/fish_history",
    "~/.config/fish/fish_history",
    "~/.python_history",
    "~/.node_repl_history",
    "~/.psql_history",
    "~/.sqlite_history",
    "~/.lesshst",
]

SB_POLICY_FILES = [
    "~/.claude/settings.json",
    "~/.claude/settings.local.json",
    "/Library/Application Support/ClaudeCode/managed-settings.json",
]

# Shippability carve-outs. Each one broke a default install:
#   * cargo needs WRITE access to its registry cache or the build dies.
#   * `mktemp -d` sits at update.sh:37, inside the frozen 1-93 byte range, and already
#     fails under the sandbox, which breaks /update and /add-skill.
#   * a linked worktree's git common dir is outside the working tree, so submodule
#     init needs write access to it.
# The default wallet inside ~/.config/solana stays denied: for writes, denyWrite is a
# deny-within-allow and wins over the broader allowWrite below. It is the only closed file
# in an open folder of the home (tests/test_firewall.sh). On Linux and WSL2 the sandbox puts
# /dev/null over a closed file that does not exist, and a tool that looks for the file there
# gets "Permission denied": cargo did for its config.toml, whatever the command. So cargo's
# folder is open by its parts: the downloads, the locks, and what `cargo install`,
# `cargo audit` and `cargo deny` keep beside them.
SB_TOOLCHAIN_WRITE = [
    "~/.cargo/registry",
    "~/.cargo/git",
    "~/.cargo/bin",
    "~/.cargo/.package-cache",
    "~/.cargo/.package-cache-mutate",
    "~/.cargo/.global-cache",
    "~/.cargo/.global-cache-journal",
    "~/.cargo/.crates.toml",
    "~/.cargo/.crates2.json",
    "~/.cargo/advisory-db",
    "~/.cargo/advisory-db.lock",
    "~/.cargo/advisory-db..lock",  # cargo-audit up to 0.22 spells it so
    "~/.cargo/advisory-dbs",
    "~/.rustup",
    "~/.cache",
    "~/.cache/solana",
    "~/.local/share/solana",
    "~/.avm",
    "~/.npm",
    "~/.anchor",
    "~/.config/solana",
    "~/Library/Caches",
]

# Absolute paths only. Verified in a live session: a project-settings entry is resolved
# against the project root, so "$TMPDIR" became "<project>/$TMPDIR" and "*" became
# "<project>/*" — both inert. /var/folders is where macOS `mktemp -d` actually lands.
SB_TEMP = ["/tmp", "/private/tmp", "/var/folders"]

# Reads are the mirror image: allowRead is an allow-WITHIN-deny, so it re-opens
# whatever it names. These are deliberately narrow subpaths, never `~/.cargo` or
# `~/.cargo/**`, or High's fence would hand back ~/.cargo/credentials.toml.
#
# Each root ships in two spellings. Verified against the 2.1.267 binary: under
# blockReadsOutsideWorkingDirectories "paths with glob characters are not re-opened",
# so a High tier carved out only with `/**` patterns would fence cargo and anchor out
# of their own caches. The glob-free directory entry is the one that re-opens; the
# `/**` twin states the subtree intent for the plain sandbox layer.
SB_TOOLCHAIN_READ = [
    "~/.cargo/registry",
    "~/.cargo/registry/**",
    "~/.cargo/git",
    "~/.cargo/git/**",
    "~/.cargo/bin",
    "~/.cargo/bin/**",
    "~/.cargo/env",
    "~/.rustup",
    "~/.rustup/**",
    "~/.cache/solana",
    "~/.cache/solana/**",
    "~/.local/share/solana",
    "~/.local/share/solana/**",
    "~/.avm",
    "~/.avm/**",
    "~/.npm",
    "~/.npm/**",
    "~/.nvm",
    "~/.nvm/**",
    "~/.bun",
    "~/.bun/**",
    "~/.local/share/pnpm",
    "~/.local/share/pnpm/**",
    "~/.anchor",
    "~/.anchor/**",
    "~/Library/Caches",
    "~/Library/Caches/**",
    # Keeps `solana config get` working while *.json under the dir stays denied. Never
    # deny the Solana config DIRECTORY: anchor init writes
    # wallet = "~/.config/solana/id.json" into Anchor.toml, and a dir-wide read deny
    # leaves solana/anchor unable to resolve a signer at all.
    "~/.config/solana/cli",
    "~/.config/solana/cli/**",
]

# ===========================================================================
# sandbox.network.deniedDomains — refused in every permission mode
# ===========================================================================
# The honest scope: this is the only egress control the kit can ship. A local MCP
# server runs outside the sandbox with full user access, and the network allowlist has
# no effect when set in project settings, so no tier closes egress.

DOMAINS_EXFIL_SINKS = [
    "requestbin.com", "*.requestbin.com",
    "pipedream.net", "*.pipedream.net",
    "webhook.site", "*.webhook.site",
    "requestcatcher.com", "*.requestcatcher.com",
    "beeceptor.com", "*.beeceptor.com",
    "hookb.in", "*.hookb.in",
    "typedwebhook.tools",
    "burpcollaborator.net", "*.burpcollaborator.net",
    "oast.fun", "*.oast.fun",
    "oastify.com", "*.oastify.com",
    "interact.sh", "*.interact.sh",
    "dnslog.cn", "*.dnslog.cn",
    "canarytokens.com", "*.canarytokens.com",
]

DOMAINS_TUNNELS = [
    "ngrok.io", "*.ngrok.io",
    "ngrok.app", "*.ngrok.app",
    "ngrok-free.app", "*.ngrok-free.app",
    "trycloudflare.com", "*.trycloudflare.com",
    "loca.lt", "*.loca.lt",
    "localtunnel.me", "*.localtunnel.me",
    "serveo.net", "*.serveo.net",
    "tunnelmole.net", "*.tunnelmole.net",
    "pagekite.me", "*.pagekite.me",
]

DOMAINS_PASTE_AND_DROPS = [
    "pastebin.com", "*.pastebin.com",
    "paste.ee", "hastebin.com", "dpaste.com", "dpaste.org", "glot.io",
    "ix.io", "sprunge.us", "termbin.com", "0x0.st", "x0.at", "envs.sh",
    "transfer.sh", "file.io", "oshi.at", "bashupload.com", "keep.sh", "temp.sh",
    "gofile.io", "*.gofile.io",
    "anonfiles.com", "catbox.moe", "*.catbox.moe", "uguu.se",
    "tmpfiles.org", "*.tmpfiles.org",
]

DOMAINS_MEDIUM = [
    # Bot and notification sinks, and the free compute hosts a one-line exfil endpoint
    # gets deployed to.
    "api.telegram.org",
    "api.pushover.net",
    "maker.ifttt.com",
    "hooks.zapier.com",
    "*.workers.dev",
    "*.deno.dev",
    "*.glitch.me",
    "*.repl.co",
    "*.replit.dev",
]

DOMAINS_HIGH = [
    "*.vercel.app",
    "*.netlify.app",
    "*.fly.dev",
    "*.onrender.com",
    "*.ngrok.dev",
]

# TODO(T1): whether sandbox.network.strictAllowlist takes effect when set in
# .claude/settings.json is unresolved — one review verified it live in the 2.1.267
# binary, another found the docs stating it has no effect from the only scopes the kit
# writes, and at bypassPermissions the allowlist is inert entirely unless
# strictAllowlist or allowManagedDomainsOnly is on. Until that test lands, no tier
# emits allowedDomains or strictAllowlist: shipping an allowlist that silently does
# nothing would be worse than shipping none, because High would claim egress
# enforcement it does not have. deniedDomains above is refused in every mode and ships
# at every tier from Relaxed up. Recommended default if T1 comes back positive: add
# allowedDomains + strictAllowlist at High ONLY, and keep documenting that a local MCP
# server bypasses it.

# ===========================================================================
# tier -> generated lists and scalars
# ===========================================================================

def plan(tier):
    """Return ({list path: [group, ...]}, {scalar path: value or None})."""
    if tier == "maintainer":
        # Built from the base tier's plan, so it can never drift from it: new lists,
        # never the shared group objects, which the base tier still emits.
        lists, scalars = plan(MAINTAINER_BASE)
        lists["permissions.deny"] = [
            [r for r in group if r not in MAINTAINER_OMIT_DENY]
            for group in lists["permissions.deny"]
        ]
        lists["sandbox.excludedCommands"] = list(lists["sandbox.excludedCommands"]) + [
            MAINTAINER_EXCLUDED_COMMANDS
        ]
        return lists, scalars

    at = RANK[tier]
    off = tier == "off"
    medium_up = at >= RANK["medium"]
    high = tier == "high"

    # Tier-varying permissions.deny groups, assembled in one place so the order the
    # generator writes them in is fixed. Five of these are Bash rules, which every other
    # Bash deny deliberately is not — see the note on permissions.deny below.
    deny_extra = []
    if high:
        deny_extra.append(DENY_SELF_PROTECTION)
        deny_extra.append(DENY_GIT_CONFIG_AND_HOOKS + git_common_edit_deny())
        deny_extra.append(DENY_ENV_READ)
    if medium_up:
        deny_extra.append(DENY_GH_API)
        deny_extra.append(DENY_GH_HOSTS_READ)
        deny_extra.append(DENY_CLOUD_CREDENTIALS_READ)
        deny_extra.append(DENY_PROCESS_KILL)
        deny_extra.append(DENY_DOCKER_DESTRUCTIVE)
        deny_extra.append(DENY_BASH_C)
        deny_extra.append(DENY_IRREVERSIBLE_ONCHAIN)
    if tier == "medium":
        deny_extra.append(DENY_ENV_WRITE)

    lists = {
        "permissions.allow": ALLOW,
        # High alone emits permissions.ask (ASK_HIGH says why each rule is there). An
        # earlier note here called the ask layer inert, from `git clean -n` running past
        # Bash(git clean *); FIREWALL-SPEC.md §1.1 (T2) corrects it: a content-scoped ask
        # fires in default and bypass mode, and only a bare Bash/Bash(*) ask is voided
        # for sandboxed commands, which validate.sh rejects. Every other prompt the kit
        # wants is a hook returning permissionDecision "ask", and every hard block a deny
        # rule or hook exit 2. Below High an ask is still a hard failure under -p, which
        # is what keeps Relaxed CI-safe.
        "permissions.ask": [ASK_HIGH] if high else [],
        # Tier-varying deny groups, all of them: DENY_SELF_PROTECTION,
        # DENY_GIT_CONFIG_AND_HOOKS and DENY_ENV_READ at High, DENY_ENV_WRITE at Medium
        # alone, DENY_GH_API, DENY_GH_HOSTS_READ, DENY_CLOUD_CREDENTIALS_READ,
        # DENY_PROCESS_KILL, DENY_DOCKER_DESTRUCTIVE, DENY_BASH_C and
        # DENY_IRREVERSIBLE_ONCHAIN at Medium and High, and the four MCP
        # groups appended after the Off early-return below.
        #
        # DENY_GH_API, DENY_PROCESS_KILL, DENY_DOCKER_DESTRUCTIVE, DENY_BASH_C and
        # DENY_IRREVERSIBLE_ONCHAIN are the
        # five Bash deny groups that vary by tier (process control and container/volume
        # removal are day-to-day work at Relaxed and SIGTERM is never gated, a skill's
        # `bash -c` set-up line — memsearch's recall — has to run at the default tier, and
        # a burn or a transfer on devnet is the user's own, so
        # the diligent tiers carry them and Relaxed does not). They carry the residual
        # every tier-varying group carries: /firewall subtracts exactly enforced.ruleIds
        # from the one file it owns, so a descent really does lift them, but a generated
        # block hand-copied into user or managed scope stops tracking the tier and then
        # nothing can.
        "permissions.deny": DENY + deny_extra,
        "sandbox.excludedCommands": [] if off else [EXCLUDED_COMMANDS],
        "sandbox.network.deniedDomains": [],
        "sandbox.filesystem.denyRead": [],
        "sandbox.filesystem.allowRead": [],
        "sandbox.filesystem.denyWrite": [],
        "sandbox.filesystem.allowWrite": [],
    }

    scalars = {
        # On from Medium, off at Off, and ABSENT at Relaxed (rule set 17): there the sandbox
        # is the user's to turn on, and a project `false` would outrank their `true`, for
        # the reason given under blockReadsOutsideWorkingDirectories below. The sandbox
        # lists are still written at Relaxed, for a user who does.
        "sandbox.enabled": False if off else (True if medium_up else None),
        "sandbox.network.allowLocalBinding": None if off else True,
        # High only, and ABSENT everywhere else. Never `false`: the two scalars take
        # the highest-precedence source and project settings outrank user settings, so
        # a project `false` would override a user who turned it on for themselves.
        "permissions.blockReadsOutsideWorkingDirectories": True if high else None,
    }

    if off:
        # Off disables the OS sandbox and generates no path or egress fencing. The
        # never-allowed deny set above still applies, DENY_POLICY_ESCAPE included, so a
        # nested `claude --dangerously-skip-permissions` is refused even here. What Off
        # does NOT carry is DENY_SELF_PROTECTION: like Relaxed and Medium, it lets the
        # agent edit the installation's own config files.
        return lists, scalars

    # Medium and High both state that an arbitrary executor is not reachable, and a
    # default-on MCP server with one makes that false unless the tool itself is refused.
    # Relaxed keeps every context-mode tool and relies on the hooks; see the group above.
    # Playwright's two arbitrary primitives go with it at both gated tiers. High
    # additionally refuses Cloudflare's `execute` and Playwright's in-page JS evaluator:
    # the tiers' deny sets are identical apart from those two groups, and both are there
    # because High's claim is the stronger one rather than because Medium forgot.
    if medium_up:
        extra = list(deny_extra)
        extra.append(DENY_MCP_ARBITRARY_EXECUTION)
        extra.append(DENY_MCP_PLAYWRIGHT_EXECUTION)
        if high:
            extra.append(DENY_MCP_CLOUDFLARE_EXECUTION)
            extra.append(DENY_MCP_PLAYWRIGHT_EVALUATE)
        lists["permissions.deny"] = DENY + extra

    domains = [DOMAINS_EXFIL_SINKS, DOMAINS_TUNNELS, DOMAINS_PASTE_AND_DROPS]
    if medium_up:
        domains.append(DOMAINS_MEDIUM)
    if high:
        domains.append(DOMAINS_HIGH)
    lists["sandbox.network.deniedDomains"] = domains

    lists["sandbox.filesystem.denyWrite"] = [
        SB_CREDENTIALS,
        SB_HOST_CREDENTIALS,
        SB_BROWSER_STORES,
        SB_PERSISTENCE,
        SB_HISTORY,
        SB_POLICY_FILES,
    ]

    # allowWrite is an allowlist, and a project-settings one APPENDS to Claude Code's
    # own built-in write allowlist rather than replacing it. Verified in a live session:
    # a write to ~/Documents was refused at Relaxed, so writes outside the working
    # directory are already fenced by the harness at every tier the sandbox is on —
    # the kit cannot loosen that, and High cannot tighten it further here. What these
    # entries do is widen the fence by exactly the roots a Solana build needs, which is
    # the shippability fix: before them, cargo could not write its registry cache and
    # `mktemp -d` (update.sh:37, inside the frozen byte range) failed outright.
    # denyWrite is a deny-within-allow, so credentials inside these roots stay denied.
    lists["sandbox.filesystem.allowWrite"] = [
        ["."] + SB_TEMP,
        SB_TOOLCHAIN_WRITE,
        git_common_write(),
    ]

    deny_read = [SB_CREDENTIALS, SB_BROWSER_STORES, SB_HISTORY]
    if medium_up:
        deny_read.append(SB_HOST_CREDENTIALS)
        deny_read.append([
            # *.json under the Solana config dir, never the directory itself.
            "~/.config/solana/*.json",
            # Transcripts replay every secret the session ever read.
            "~/.claude/projects/**/*.jsonl",
            "~/.claude/history.jsonl",
        ])
    if high:
        # The fence. allowRead below re-opens the narrow regions a build needs;
        # narrowness decides, not source order, so it survives settings merging.
        deny_read.append(["~/"])
        lists["sandbox.filesystem.allowRead"] = [["."] + SB_TEMP, SB_TOOLCHAIN_READ]
    lists["sandbox.filesystem.denyRead"] = deny_read

    # No keypair Read() deny at any tier (FIREWALL-SPEC.md section 3.2, T3 settled). A
    # Read() deny projects into the sandbox's denyRead, and allowRead cannot carve the
    # toolchain back out. A sandboxed anchor refused target/deploy/<name>-keypair.json
    # does not just fail: anchor-cli 1.2.0 writes a fresh keypair over the file before
    # it fails (keys list, keys sync, build and deploy, reproduced on 2026-12-02), so the
    # program's address goes with it. The agent's reads are refused above the sandbox
    # instead: DENY_SECRET_READS_VIA_BASH refuses `cat` of one at every tier, and
    # safe-ai-skill refuses the Read tool and the commands that print one. A rule like it
    # that the user wrote is theirs, so keypair_denies() names it and leaves it in place.

    return lists, scalars


def git_common_outside():
    """The git common dir's real path when it sits outside the project, else None."""
    if not GIT_COMMON:
        return None
    try:
        common = os.path.realpath(GIT_COMMON)
        root = os.path.realpath(TARGET)
        if os.path.commonpath([common, root]) != root:
            return common
    except (OSError, ValueError):
        pass
    return None


def git_common_write():
    """Write access to the git common dir, only when it is outside the project."""
    common = git_common_outside()
    return [".git"] + ([common] if common else [])


def git_common_edit_deny():
    """DENY_GIT_CONFIG_AND_HOOKS for that same out-of-project common dir.

    `//` anchors an Edit rule at the filesystem root: the path is absolute, so the one
    `/` each rule adds in front of it makes the anchor. Glob characters in the path are
    escaped, so the rule names this one directory and nothing a pattern widens it to.
    """
    common = git_common_outside()
    if not common:
        return []
    path = re.sub(r"([\\*?\[\]])", r"\\\1", common)
    return ["Edit(/%s/config)" % path, "Edit(/%s/hooks)" % path, "Edit(/%s/hooks/**)" % path]


MANAGED_LISTS = (
    "permissions.allow",
    "permissions.ask",
    "permissions.deny",
    "sandbox.excludedCommands",
    "sandbox.network.deniedDomains",
    "sandbox.filesystem.denyRead",
    "sandbox.filesystem.allowRead",
    "sandbox.filesystem.denyWrite",
    "sandbox.filesystem.allowWrite",
)

MANAGED_SCALARS = (
    "sandbox.enabled",
    "sandbox.network.allowLocalBinding",
    "permissions.blockReadsOutsideWorkingDirectories",
)

# Canonical key order inside each regenerated container, so two applies of the same
# tier produce the same bytes no matter which keys existed before. Keys the kit does
# not manage keep their relative order, after the managed ones.
ORDER = {
    "permissions": ("allow", "ask", "deny", "blockReadsOutsideWorkingDirectories"),
    "sandbox": ("enabled", "excludedCommands", "network", "filesystem"),
    "sandbox.network": ("allowLocalBinding", "deniedDomains", "allowedDomains", "strictAllowlist"),
    "sandbox.filesystem": ("denyRead", "allowRead", "denyWrite", "allowWrite"),
}

# Rules the kit once wrote that no tier re-emits: the pre-firewall set, and what rule
# sets 1-10 dropped. Read through kit_owned(), which decides removal for a first apply
# and for a record written before #165. A record written since lists exactly what was
# generated, so a rule a later rule set drops needs an entry here only if a release
# from before #165 could have recorded it — such an install upgrades straight to the
# newest rule set, and without the entry its re-apply keeps the rule as the user's.
LEGACY_RULE_IDS = [
    # superseded deny rules, each replaced by a form its evasion cannot walk around
    "Bash(mkfs *)",
    "Bash(git reset --hard *)",
    "Bash(git clean -fd *)",
    "Bash(git clean -fdx*)",
    "Bash(git clean -fX*)",
    "Bash(git push --force *)",
    "Bash(git push -f *)",
    "Bash(git push * --force*)",
    "Bash(git push * -f *)",
    "Bash(curl *convex.cloud*)",
    "Read(**/Local Extension Settings/**)",
    # the pre-firewall ask list, now carried by the hooks
    "Bash(solana program deploy *)",
    "Bash(solana program write-buffer *)",
    "Bash(solana program upgrade *)",
    "Bash(solana program extend *)",
    "Bash(solana program migrate *)",
    "Bash(solana program close *)",
    "Bash(solana program set-upgrade-authority *)",
    "Bash(solana program set-buffer-authority *)",
    "Bash(solana program-v4 deploy *)",
    "Bash(solana program-v4 retract *)",
    "Bash(solana program-v4 transfer-authority *)",
    "Bash(anchor deploy *)",
    "Bash(anchor upgrade *)",
    "Bash(anchor program deploy *)",
    "Bash(anchor program upgrade *)",
    "Bash(anchor program write-buffer *)",
    "Bash(anchor program close *)",
    "Bash(anchor program set-upgrade-authority *)",
    "Bash(anchor program set-buffer-authority *)",
    "Bash(solana withdraw-stake *)",
    "Bash(solana withdraw-from-vote-account *)",
    "Bash(spl-token transfer *)",
    "Bash(spl-token authorize *)",
    # Force push, `gh pr merge` and the solana-keygen --force spellings stay retired:
    # each is now a hook, which can read the tier and the arguments a glob cannot. The
    # transport overrides and `gh issue delete` came OUT of this list in rule set 5 and
    # are emitted again by DENY_UNRECOVERABLE_REMOTE, so listing them here too would
    # only make the apply subtract a rule it immediately re-adds.
    "Bash(git push --force*)",
    "Bash(gh pr merge *)",
    "Bash(solana-keygen new *--force*)",
    "Bash(solana-keygen new -f*)",
    "Bash(solana-keygen new * -f*)",
    "Bash(solana-keygen recover *--force*)",
    "Bash(solana-keygen recover -f*)",
    "Bash(solana-keygen recover * -f*)",
    # allow entries now denied as matcher-evading wrappers
    "Bash(env *)",
    "Bash(docker exec *)",
    # the six excludedCommands entries that made the whole-command-line escape reachable
    "git push *",
    "git pull *",
    "git fetch *",
    "gh pr *",
    "gh run *",
    "gh issue *",
    # Pre-firewall denies (v1.5.0-v2.1.0) this list missed. Until #165 the first apply
    # recorded them and the second removed them; kit_owned() needs them named instead.
    "Bash(solana program deploy *mainnet*)",
    "Bash(spl-token set-authority *)",
    "Bash(solana withdraw-from-stake-account *)",
    # Emitted by an earlier rule set and dropped since (#165). Measured by generating
    # all four tiers from every commit that touched this file: these 24 strings are the
    # whole difference, and none moved between lists. Missing here, one recorded by a
    # pre-#165 apply would be kept as the user's — worst for the two allows.
    "Bash(command *)",
    "Bash(xargs *)",
    "Bash(bun publish*)",
    "Bash(cargo owner *)",
    "Bash(cargo publish*)",
    "Bash(cargo yank *)",
    "Bash(npm exec *)",
    "Bash(npm publish*)",
    "Bash(npm run *deploy*)",
    "Bash(npm run *publish*)",
    "Bash(npm run *release*)",
    "Bash(npm run deploy*)",
    "Bash(npm run publish*)",
    "Bash(npm run release*)",
    "Bash(pnpm publish*)",
    "Bash(yarn npm publish*)",
    "Bash(yarn publish*)",
    "Edit(~/.claude/**)",
    "Read(//Library/Keychains)",
    "Read(//Library/Keychains/**)",
    "Read(~/Library/Group Containers/2BUA8C4S2C.com.1password)",
    "Read(~/Library/Group Containers/2BUA8C4S2C.com.1password/**)",
    "Read(~/Library/Keychains)",
    "Read(~/Library/Keychains/**)",
    # Dropped by rule set 10, each emitted by every release before #165. Measured by
    # generating every tier, maintainer included, at rule set 9 and at 10: these 13 are
    # the whole set that no tier emits any more. Without them a pre-#165 install's
    # /update kept all 13 as its own rules, so the blanket `git -C`, nested `claude`,
    # rm-glob and `git branch -D` denies stayed in place after the rule set that lifts
    # them, with a note calling them the user's.
    "Bash(git -C *)",
    "Bash(claude *)",
    "Bash(claude)",
    "Bash(rm -rf /*)",
    "Bash(rm -rf ~*)",
    "Bash(rm -rf ~/*)",
    "Bash(rm -rf .*)",
    "Bash(git branch -D*)",
    "Bash(git branch *-D*)",
    "Bash(git branch --delete*)",
    "Bash(git branch *--delete*)",
    "Bash(git branch -f*)",
    "Bash(git branch * -f*)",
    # Dropped by rule set 12 (#306): neither is a solana-cli subcommand. Every release
    # since the four-tier firewall emitted both.
    "Bash(solana close *)",
    "Bash(solana authorize *)",
    # Dropped by rule set 13 (#311), and emitted by every release before #165. Its `-C`
    # twins arrived in rule set 10, after #165, so a record lists them and they need no
    # entry here.
    "Bash(git -c *)",
    # Dropped by rule set 16, and emitted by every release since the four-tier firewall.
    # Kept as the user's, the five would go on drawing a warning at every session start,
    # and the folder would go on keeping cargo from starting on Linux.
    "Read(*)",
    "Edit(*)",
    "Write(*)",
    "Glob(*)",
    "Grep(*)",
    "~/.cargo",
]


# ---------------------------------------------------------------- helpers

def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:
        die("%s is not readable as JSON (%s)" % (path, exc))


def die(msg):
    sys.stderr.write("firewall.sh: %s\n" % msg)
    raise SystemExit(1)


def flatten(groups, lead_blank):
    """Groups -> a flat list with MARK between them. Never leaves MARK last."""
    out = []
    for group in groups:
        group = [e for e in group if e]
        if not group:
            continue
        if out or lead_blank:
            out.append(MARK)
        out.extend(group)
    return out


def dump(obj):
    """Serialize with the kit's house style: 2-space indent, a blank line between
    top-level keys, and a blank line where a MARK sentinel sits inside a list."""
    text = json.dumps(obj, indent=2, ensure_ascii=False)
    marker = '"%s"' % MARK
    out = []
    seen_top = False
    for line in text.split("\n"):
        if line.strip().rstrip(",") == marker:
            out.append("")
            continue
        if re.match(r'^  "', line):
            if seen_top:
                out.append("")
            seen_top = True
        out.append(line)
    return "\n".join(out) + "\n"


def write_atomic(path, text):
    directory = os.path.dirname(path) or "."
    mode = None
    try:
        mode = os.stat(path).st_mode & 0o7777
    except OSError:
        um = os.umask(0)
        os.umask(um)
        mode = 0o666 & ~um
    # mkstemp creates the scratch file itself (O_EXCL, random name), so a link a cloned
    # repo plants at a fixed name beside the target cannot redirect the write.
    fd, tmp = tempfile.mkstemp(dir=directory, prefix="." + os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def container(root, path, create):
    """Walk a dotted path to the dict holding its last segment."""
    parts = path.split(".")
    node = root
    for part in parts[:-1]:
        child = node.get(part)
        if not isinstance(child, dict):
            if not create:
                return None, parts[-1]
            child = {}
            node[part] = child
        node = child
    return node, parts[-1]


def reorder(root):
    for path, keys in ORDER.items():
        node, last = container(root, path, False)
        if node is None:
            continue
        current = node.get(last)
        if not isinstance(current, dict):
            continue
        ordered = {k: current[k] for k in keys if k in current}
        for k in current:
            if k not in ordered:
                ordered[k] = current[k]
        node[last] = ordered       # replacing a value keeps the key's position


def emittable():
    """{list path: every string some tier, maintainer included, emits into that list}.

    Per list, not one flat set, so on a first apply a user's allow that equals a rule
    some tier denies is not taken for the kit's. Maintainer is in it although no user
    picks it: maintainer -> relaxed has to remove the exclusion only maintainer emits.
    """
    out = {path: set() for path in MANAGED_LISTS}
    for tier in TIERS + ("maintainer",):
        lists, _ = plan(tier)
        for path, groups in lists.items():
            for group in groups:
                out[path].update(e for e in group if e)
    return out


def machine_git_entry(path, entry):
    """The shape git_common_write() / git_common_edit_deny() emit on SOME machine.

    Both name an absolute git common dir, so what an earlier apply recorded can differ
    from what this machine generates: a moved checkout, or a file generated elsewhere.
    Matched by shape, so a recorded one still goes. `git rev-parse --git-common-dir`
    resolves to one of three shapes it can be told by, measured by generating High in
    each layout: `<root>/.git` (a linked worktree, a monorepo subfolder), `<name>.git`
    (a worktree of a bare repository named that way) and `<super>/.git/modules/<path>`
    (a project that is itself a submodule). Anything under a `.git` dir but not one of
    those, such as a user's `/home/me/other/.git/objects`, is the user's. A bare
    repository named otherwise or a `--separate-git-dir` resolves to an arbitrary
    path, which no shape can tell from a user's; one recorded is kept, and is inert.
    """
    if path == "sandbox.filesystem.allowWrite":
        target = entry
    elif path == "permissions.deny":
        m = re.match(r"^Edit\(/(/.*)/(config|hooks|hooks/\*\*)\)$", entry)
        if not m:
            return False
        target = re.sub(r"\\(.)", r"\1", m.group(1))
    else:
        return False
    base = target.rstrip("/")
    return re.match(r"^/.*\.git(/modules/.+)?$", base) is not None


def kit_owned(owned, path, entry, recorded):
    """Could the kit have written `entry` into list `path`?

    First apply (recorded=False): there is no record, and a string some tier emits into
    that list is indistinguishable from one the kit wrote before ruleIds existed, so it
    is taken as the kit's. A record from before #165 (recorded=True) removes a recorded
    entry only if this holds too: those first applies recorded the user's own rules as
    the kit's, and a recorded string no tier, no retired rule set and no machine path
    could have produced is the user's. It is kept, and leaves the record on this apply.
    """
    if entry in owned[path] or entry in LEGACY_RULE_IDS:
        return True
    return recorded and machine_git_entry(path, entry)


def diff(before, after):
    rest = list(after)
    removed = []
    for entry in before:
        if entry in rest:
            rest.remove(entry)
        else:
            removed.append(entry)
    rest = list(before)
    added = []
    for entry in after:
        if entry in rest:
            rest.remove(entry)
        else:
            added.append(entry)
    return added, removed


def report(label, entries, cap=8):
    if not entries:
        return
    shown = entries[:cap]
    for entry in shown:
        print("      %s %s" % (label, entry))
    if len(entries) > len(shown):
        print("      %s ... and %d more" % (label, len(entries) - len(shown)))


KEYPAIR_WARNING = (
    "%s in %s keeps sandboxed commands from reading target/deploy/*-keypair.json. Refused "
    "that read, anchor build, keys and deploy write a new keypair over the file, so the "
    "program id changes. No kit tier writes this rule: remove it. The kit still denies `cat` "
    "of a keypair, and safe-ai-skill the agent's other reads."
)


def glob_re(glob):
    """A gitignore glob as a regex: `*` and `?` stay in one path segment, `**` crosses them."""
    out = []
    i = 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif glob.startswith("**", i):
            out.append(".*")
            i += 2
        elif glob[i] in "*?":
            out.append("[^/]*" if glob[i] == "*" else "[^/]")
            i += 1
        else:
            out.append(re.escape(glob[i]))
            i += 1
    return "".join(out)


def read_deny_path(entry, rule, home, source):
    """The absolute glob behind a Read() rule's path or a sandbox path, as Claude Code's
    docs resolve each: `//` is absolute, and `/` is too in a sandbox path, but the settings
    source's own directory in a rule. A relative rule is read from the working directory,
    at any depth when it is a bare name or one directory and `/**`; a relative sandbox path
    from the source's directory."""
    if entry == "~" or entry.startswith("~/"):
        path = home + entry[1:]
    elif entry.startswith("//") or (entry.startswith("/") and not rule):
        path = "/" + entry.lstrip("/")
    elif entry.startswith("/"):
        path = source + entry
    else:
        entry = entry[2:] if entry.startswith("./") else entry
        if not rule:
            path = os.path.join(source, "" if entry == "." else entry)
        elif re.match(r"^[^/]+(/(\*\*)?)?$", entry):
            path = TARGET + "/**/" + entry
        else:
            path = os.path.join(TARGET, entry)
    # `dir`, `dir/` and `dir/**` all cover everything in dir.
    return re.sub(r"(/\*\*)?/*$", "", path) or "/"


def keypair_denies(project):
    """[(entry, file)] for each read deny the sandbox enforces on the project's program
    keypairs, target/deploy/<name>-keypair.json. No tier writes one (see the end of
    plan()), so each is the user's own, and is named rather than removed."""
    home = os.path.expanduser("~")
    user_dir = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(home, ".claude")

    def quiet(path):
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            return {}
        return data if isinstance(data, dict) else {}

    def section(data, *keys):
        for key in keys:
            data = data.get(key) if isinstance(data, dict) else None
        return data

    def strings(value):
        return [e for e in value if isinstance(e, str)] if isinstance(value, list) else []

    local = CONFIG + "/settings.local.json"
    sources = [(local, quiet(os.path.join(TARGET, local)), TARGET), (SETTINGS_REL, project, TARGET)]
    user = os.path.join(user_dir, "settings.json")
    if os.path.realpath(user) != os.path.realpath(SETTINGS):
        sources.append(("~/.claude/settings.json", quiet(user), user_dir))

    # Highest-precedence source first. With the sandbox off, a deny reaches no process.
    states = [section(data, "sandbox", "enabled") for _, data, _ in sources]
    if not next((s for s in states if s is not None), False):
        return []

    deploy = os.path.join(TARGET, "target", "deploy")
    try:
        names = [n for n in os.listdir(deploy) if n.endswith("-keypair.json")]
    except OSError:
        names = []
    keypairs = [os.path.join(deploy, n) for n in ["program-keypair.json"] + names]

    opened = [read_deny_path(e, False, home, base) for _, data, base in sources
              for e in strings(section(data, "sandbox", "filesystem", "allowRead"))]
    found = []
    for name, data, base in sources:
        denies = [(r, read_deny_path(r[5:-1], True, home, base))
                  for r in strings(section(data, "permissions", "deny"))
                  if r.startswith("Read(") and r.endswith(")") and not r.startswith("Read(!")]
        denies += [(e, read_deny_path(e, False, home, base))
                   for e in strings(section(data, "sandbox", "filesystem", "denyRead"))]
        for entry, path in denies:
            covers = re.compile(glob_re(path.rstrip("/")) + r"(?:/.*)?\Z")
            hit = [k for k in keypairs if covers.match(k)]
            # The narrower path wins: an allowRead under a denied directory re-opens what it
            # covers. A wildcard deny holds inside a wider allow.
            if not re.search(r"[*?]", path):
                under = [a for a in opened if a.startswith(path.rstrip("/") + "/")]
                hit = [k for k in hit if not any(k.startswith(a + "/") or k == a for a in under)]
            if hit:
                found.append((entry, name))
    return found


# ---------------------------------------------------------------- main

settings = load(SETTINGS)
if settings is None:
    settings = {}
if not isinstance(settings, dict):
    die("%s does not contain a JSON object" % SETTINGS_REL)

security = load(SECURITY)
if security is None:
    security = {"tier": "relaxed"}
if not isinstance(security, dict):
    die("%s does not contain a JSON object" % SECURITY_REL)

declared = kit_tier(security)
if not declared:
    # /firewall's fallback path writes declared.tier; honor it as an input alias and
    # normalize it back into the canonical top-level `tier` on write.
    nested = security.get("declared")
    if isinstance(nested, dict):
        declared = nested.get("tier")
enforced_before = security.get("enforced") if isinstance(security.get("enforced"), dict) else {}
enforced_tier = kit_tier(enforced_before)

if MODE == "show":
    live = set()
    for path in MANAGED_LISTS:
        node, last = container(settings, path, False)
        if node:
            live.update(e for e in (node.get(last) or []) if isinstance(e, str))
    recorded = set(enforced_before.get("ruleIds") or [])
    print("declared tier : %s" % (declared or "none (defaults to relaxed)"))
    print("enforced tier : %s" % (enforced_tier or "none — never applied"))
    print("rule set      : v%s" % (enforced_before.get("ruleSetVersion") or "-"))
    print("target        : %s" % (enforced_before.get("target") or SETTINGS_REL))
    print("recorded      : %d rules" % len(recorded))
    print("absent        : %d recorded rules missing from %s" % (len(recorded - live), SETTINGS_REL))
    if declared and enforced_tier and declared != enforced_tier:
        print("drift         : declared '%s' has not been applied; run: firewall.sh apply" % declared)
    if recorded - live:
        print("drift         : settings.json lost rules the last apply wrote; re-apply")
    if "maintainer" in (declared, enforced_tier):
        print("WARNING       : maintainer tier — guard hooks editable and `claude mcp add` "
              "allowed. Only for working on the kit itself; never commit it as the default.")
    for found in keypair_denies(settings):
        print("WARNING       : " + KEYPAIR_WARNING % found)
    raise SystemExit(0)

tier = TIER_ARG or declared or "relaxed"
if tier not in TIERS and tier != "maintainer":
    die("unknown tier '%s' (expected one of: %s)" % (tier, ", ".join(TIERS)))
if tier == "maintainer" and not is_kit_checkout():
    # Refused rather than downgraded: silently writing Relaxed would leave security.json
    # and settings.json disagreeing about what was asked for. This is also what keeps
    # /update from ever carrying a user project onto the tier — its re-apply fails here
    # and leaves settings.json untouched.
    die("tier 'maintainer' is only for a checkout of the solana-ai-kit repository "
        "(CLAUDE-solana.md and install.sh at its root), and %s is not one. It drops "
        "the denies that stop an agent rewriting its own guard hooks or the safe-ai-skill "
        "policy, or running `claude mcp add`. For a project, use relaxed: firewall.sh "
        "apply relaxed" % TARGET)

machine_common = git_common_outside()
would_refuse = False
if machine_common and tier != "maintainer" and is_kit_checkout():
    # #165: a linked worktree of the kit's repository resolves its git common dir to
    # the main checkout, an absolute path on this machine. git_common_write() and, at
    # High, git_common_edit_deny() would put it in the settings.json every install
    # copies. Refused, not rewritten: a relative form (`../../.git`) is a different
    # directory on every machine whose layout differs, so it would grant shell writes
    # to whatever .git sits there, where the absolute path is merely inert. Leaving the
    # entry out instead breaks git under the sandbox in this very worktree. Maintainer
    # is exempt: it is local-only, and validate.sh refuses committing it.
    msg = ("%s is a linked worktree or sits inside another repository (its git common "
           "dir is %s, outside it), so the generated file would carry that machine path "
           "into the settings.json every install copies. Regenerate the committed files "
           "from a clean non-git copy: d=$(mktemp -d) && git archive HEAD | tar -x -C "
           "\"$d\" && (cd \"$d\" && bash .claude/bin/firewall.sh apply %s) && cp "
           "\"$d\"/.claude/settings.json \"$d\"/.claude/security.json .claude/ -- or, "
           "for local work in this worktree only: firewall.sh apply maintainer"
           % (TARGET, machine_common, tier))
    if not DRY:
        die("refusing to write: " + msg)
    # The dry run still reports the whole plan, then exits 1 as the apply would, so a
    # script gating on its status does not pass. Keep the WARNING prefix: it is grepped.
    would_refuse = True
    print("  WARNING: a real apply would be refused: " + msg)

lists, scalars = plan(tier)

# What this apply removes, by the kind of record the last one left:
#   none (first apply)  any entry the kit could have written (kit_owned).
#   exact               every recorded entry. RULEIDS_SCOPE marks a record that holds
#                       only the generated block, which every apply since #165 writes.
#   unmarked            a recorded entry the kit could have written. An earlier first
#                       apply recorded the user's rules too, so the record alone cannot
#                       be trusted; kit_owned() tells them apart, once — this apply
#                       writes an exact record.
first_apply = not enforced_before.get("ruleSetVersion")
recorded_ids = set() if first_apply else set(enforced_before.get("ruleIds") or [])
exact_record = enforced_before.get("ruleIdsScope") == RULEIDS_SCOPE
owned = None if exact_record else emittable()


def removable(path, entry):
    if first_apply:
        return kit_owned(owned, path, entry, False)
    if exact_record:
        return entry in recorded_ids
    return entry in recorded_ids and kit_owned(owned, path, entry, True)


print("firewall: %s -> %s%s" % (
    enforced_tier or "unapplied", tier, " (dry run)" if DRY else ""))

rule_ids = []
seen_ids = set()
changed = 0
foreign_kept = 0
reclaimed = 0

for path in MANAGED_LISTS:
    node, last = container(settings, path, True)
    current = node.get(last)
    before = [e for e in current if isinstance(e, str)] if isinstance(current, list) else []
    kept = [e for e in before if not removable(path, e)]
    foreign_kept += len(kept)
    reclaimed += sum(1 for e in kept if e in recorded_ids)
    # A kept entry equal to a generated one stays where the user put it and stays theirs:
    # the block skips it, and it is not recorded, so a later tier that stops emitting the
    # rule leaves it in place. Only a later apply can meet this; a first apply has
    # already taken every such string as the kit's.
    kept_set = set(kept)
    block = flatten([[e for e in g if e not in kept_set] for g in lists[path]], bool(kept))
    final = kept + block
    after = [e for e in final if e != MARK]

    # ruleIds is what the generator wrote on this apply and nothing else (#165): built
    # from `final`, it recorded every foreign rule a first apply found, and the next
    # apply deleted them.
    for entry in block:
        if entry != MARK and entry not in seen_ids:
            seen_ids.add(entry)
            rule_ids.append(entry)

    if final:
        node[last] = final
    elif last in node:
        del node[last]

    added, removed = diff(before, after)
    if added or removed:
        changed += 1
        print("  %s: %d -> %d (+%d / -%d)" % (path, len(before), len(after), len(added), len(removed)))
        report("+", added)
        report("-", removed)

for path in MANAGED_SCALARS:
    node, last = container(settings, path, True)
    value = scalars[path]
    had = last in node
    if value is None:
        if had:
            del node[last]
            print("  %s: removed (was %r)" % (path, "?"))
            changed += 1
    elif not had or node[last] != value:
        node[last] = value
        print("  %s: %r" % (path, value))
        changed += 1

# Drop containers the kit emptied, so Off -> Relaxed -> Off round-trips byte-exactly.
for parent in ("sandbox.filesystem", "sandbox.network", "sandbox", "permissions"):
    node, last = container(settings, parent, False)
    if node is not None and isinstance(node.get(last), dict) and not node[last]:
        del node[last]

reorder(settings)

fingerprint = {
    "ruleSetVersion": RULE_SET_VERSION,
    "tier": tier,
    "lists": {p: [e for g in lists[p] for e in g if e] for p in MANAGED_LISTS},
    "scalars": {p: scalars[p] for p in MANAGED_SCALARS},
}
digest = hashlib.sha256(
    json.dumps(fingerprint, sort_keys=True, separators=(",", ":")).encode("utf-8")
).hexdigest()

security = with_tier(security, tier)
security.pop("declared", None)
security["enforced"] = with_tier({
    "tier": tier,
    "ruleSetVersion": RULE_SET_VERSION,
    "target": SETTINGS_REL,
    "sha256": digest,
    "ruleIds": rule_ids,
    "ruleIdsScope": RULEIDS_SCOPE,
}, tier)

settings_text = dump(settings)
security_text = dump(security)

if first_apply and foreign_kept:
    print("  note: %d rule(s) already in those lists were not written by any tier and "
          "were left in place, ahead of the generated block." % foreign_kept)
if reclaimed:
    print("  note: %d rule(s) an earlier apply recorded as the kit's were never written by "
          "any tier; they are yours, were kept, and are no longer recorded (#165)." % reclaimed)
if (first_apply and foreign_kept) or reclaimed:
    # A kept rule equal to one a tier emits is owned by whoever wrote it first, so it is
    # not certain to outlive a tier change. The local file is the one place that is.
    print("  note: a rule that must survive every tier change belongs in %s/settings.local.json, "
          "which the generator never touches." % CONFIG)
if not changed:
    print("  already in sync — no rule changes")
for found in keypair_denies(settings):
    print("  WARNING: " + KEYPAIR_WARNING % found)

if DRY:
    print("  dry run: %s and %s were not written" % (SETTINGS_REL, SECURITY_REL))
    if would_refuse:
        print("  dry run: exit 1, because a real apply would be refused (WARNING above)")
    raise SystemExit(1 if would_refuse else 0)

write_atomic(SETTINGS, settings_text)
write_atomic(SECURITY, security_text)
print("  wrote %s (%d rules) and %s" % (SETTINGS_REL, len(rule_ids), SECURITY_REL))
print("  takes effect in the next session: permission rules are read once, at session start")
if tier == "maintainer":
    print("  WARNING: maintainer tier. The guard hooks are editable and `claude mcp add` is "
          "allowed. Do not commit this security.json or settings.json — validate.sh refuses "
          "them. Back to the default when done: firewall.sh apply relaxed")
PY
