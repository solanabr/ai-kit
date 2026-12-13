#!/usr/bin/env bash
set -euo pipefail

# Solana AI Kit — agentic firewall tier generator
#
# The only writer of the kit-owned rule block in .claude/settings.json, and of the tier
# in .claude/security.json. It replaces the generated `permissions` lists WHOLESALE on
# every apply; it never appends.
#
# safe-ai-skill is the firewall: its hooks gate every tool call at the tier this file
# names (raise-only: the kit cannot lower the user's own safe-ai-skill tier), its Solana
# rules are on through the kit's .safe-ai-skill/policy.yaml (solana: on), and it writes
# the Claude Code sandbox into
# .claude/settings.local.json. What the kit writes here is its allow list and the few
# denies safe-ai-skill has no counterpart for (see permissions.deny below). Since rule set
# 17 the kit writes no sandbox key; an apply removes the ones an earlier rule set wrote.
#
# Why wholesale: permission lists merge across settings sources and never override.
# Effective policy over N sources is deny = Udenies, ask = Uasks - deny,
# allow = Uallows - deny - ask, with no un-deny and no un-ask primitive, so a layered
# tier system collapses to the strictest tier any layer ever wrote, permanently.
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
# this generator never touches (safe-ai-skill keeps every rule there it did not write).
#
# Usage:
#   bash .claude/bin/firewall.sh show                 # report declared vs enforced
#   bash .claude/bin/firewall.sh apply                # apply the declared tier
#   bash .claude/bin/firewall.sh apply high           # switch tier and apply
#   bash .claude/bin/firewall.sh apply high --dry-run # report, write nothing
#
# Claude Code reloads its settings files when they change, so a switch applies in the
# running session. It writes .claude/settings.json, which Claude Code's sandbox refuses to
# a sandboxed command, so run it outside the sandbox.

usage() {
  cat <<'USAGE'
Usage: firewall.sh <show|apply|policy> [off|relaxed|medium|high|maintainer] [--dry-run]

  show    Report the declared tier, the enforced tier and any drift.
  apply   Regenerate the kit-owned permissions block for a tier, record it in
          .claude/security.json, and write it into safe-ai-skill's own setting, the
          tier: line of .safe-ai-skill/policy.yaml.
          With no tier, applies the tier declared in .claude/security.json, and keeps
          a higher tier the policy names: only an apply that names its tier lowers it.
  policy  Write the declared tier into .safe-ai-skill/policy.yaml only, with the kit's
          solana: on where the file sets no solana (/update and install.sh run it).
          Keeps a higher tier the file names. Takes no tier. Exits 3 when it could
          not write the file (WARNING).

  maintainer  Relaxed minus the denies that stop work on the kit itself. Only for a
              checkout of the solana-ai-kit repository; refused anywhere else.

  --dry-run   Report what would change; write nothing. Exits 1, as the apply
              would, when a real apply would be refused.
  --no-policy apply only: leave .safe-ai-skill/policy.yaml alone (/update refreshes
              that file first, then runs policy).
USAGE
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_NAME="$(basename "$CONFIG_DIR")"
TARGET_DIR="$(cd "$CONFIG_DIR/.." && pwd)"

MODE=""
TIER=""
DRY_RUN=false
NO_POLICY=false

for arg in "$@"; do
  case "$arg" in
    show|apply|set|policy)     [ -n "$MODE" ] || MODE="$arg" ;;
    off|relaxed|medium|high|maintainer) TIER="$arg" ;;
    --tier=*)                  TIER="${arg#--tier=}" ;;
    --dry-run|-n)              DRY_RUN=true ;;
    --no-policy)               NO_POLICY=true ;;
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

python3 - "$MODE" "$TIER" "$DRY_RUN" "$TARGET_DIR" "$CONFIG_NAME" "$GIT_COMMON" "$NO_POLICY" <<'PY'
import hashlib
import json
import os
import re
import stat
import sys
import tempfile

MODE, TIER_ARG, DRY, TARGET, CONFIG, GIT_COMMON, NO_POLICY = sys.argv[1:8]
DRY = DRY == "true"
NO_POLICY = NO_POLICY == "true"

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
#   16 -> 17: safe-ai-skill is the firewall, and the kit stops duplicating it. The kit
#           writes no sandbox key (lists or scalars) and drops every deny and ask
#           safe-ai-skill holds, so a verdict chosen there (an ask, or no opinion at Off)
#           is not overridden by a stricter kit rule. What it still writes: the allow
#           list; DENY_OWN_HOOKS at every tier; DENY_KIT (chmod 777, chown, defaults,
#           .safe-ai-skill/, .claude/security.json) from Relaxed up; DENY_BASH_C at
#           Medium; DENY_GIT_CONFIG_AND_HOOKS at High. The 655 strings rule set 16 could
#           emit and 17 does not join LEGACY_RULE_IDS; the three scalars leave once
#           (RETIRED_SCALARS). apply also writes the tier into safe-ai-skill's own setting,
#           the tier: line of .safe-ai-skill/policy.yaml: safe-ai-skill reads no kit file.
#   17 -> 18: DENY_KIT_SCRIPTS at Medium and High: the file tools' writes to the kit's
#           own scripts in .claude/bin, which Claude Code also applies to sandboxed
#           commands. Off and Relaxed generate the same bytes they did at 17.
RULE_SET_VERSION = 18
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
    `tier` value: safe-ai-skill up to 1.3.7 read `tier`, `declared.tier` and
    `enforced.tier` as raise-only hints and noted a name it could not parse at every
    session start (it reads no kit file since 1.3.8). A `"tier": "maintainer"` written
    before that still reads as maintainer.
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
# safe-ai-skill's git guard judges every other `-c` value.
GIT_SAFE_CONFIG = ("core.fsmonitor=false", "core.hooksPath=/dev/null")
# Each git allow rule's twin behind each safe value, so `git -c core.fsmonitor=false log`
# runs without a prompt exactly where `git log` does, and a subcommand the bare form would
# prompt for still prompts. Only the exact spelling: both values together, another case
# spelling of the key or `-c` behind `-C <dir>` still prompts. An allow outranks no
# hook: safe-ai-skill reads past the prefix and gives a destructive subcommand the verdict
# it has bare. Placed right after the group it twins, and derived from it, so the two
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
# permissions.deny — what the kit still writes itself
# ===========================================================================
# safe-ai-skill is the firewall. Its hooks gate every command, file and MCP call, and it
# writes the Claude Code sandbox and its own permission rules into the project's
# .claude/settings.local.json; the kit's .safe-ai-skill/policy.yaml turns its Solana
# rules on (solana: on). Since rule set 17 the kit writes no sandbox key and none of the
# denies safe-ai-skill holds (credentials, histories, wrappers, destructive git, gh,
# publishes, on-chain, MCP executors, the High asks), so a verdict the user chose there —
# an ask, or no opinion at Off — is not overridden here by a stricter kit rule: a deny
# beats every ask and allow, from whichever file it comes.
#
# What is left has no counterpart in safe-ai-skill, so it stays the kit's:
#   * the kit's own hook scripts, at every tier (DENY_OWN_HOOKS);
#   * a few blunt rules from Relaxed up (DENY_KIT);
#   * the kit's own scripts in .claude/bin at Medium and High (DENY_KIT_SCRIPTS);
#   * `bash -c` at Medium (safe-ai-skill denies it at High itself);
#   * a repository's .git/config and .git/hooks/ by the file tools at High.
# Off writes DENY_OWN_HOOKS and the allow list alone: at Off the firewall is off, and
# only a tool's own files stay protected.
#
# Two matcher facts the patterns below are built around:
#   * A `*` with a space on BOTH sides cannot be empty, because runs of spaces collapse
#     before matching. A `*` that touches a non-space can be.
#   * A trailing ` *` DOES match the bare command, but only when it is the rule's only
#     wildcard.
# validate.sh's gap_probe checks every rule here against a port of the matcher.

# Every tier, Off included. The decision-record hooks are executable scripts, and
# /firewall changes every tier knob without touching them, so a user who wants to
# customize never needs to edit one. The user's own hooks under ~/.claude/hooks are
# protected the same way.
DENY_OWN_HOOKS = [
    "Edit(/.claude/hooks/**)",
    "Edit(~/.claude/hooks/**)",
]

# Relaxed, Medium and High. safe-ai-skill has no rule for any of these:
#   * chmod 777 and chown: a world-writable tree or a file handed to another owner.
#   * defaults: macOS preferences, among them a LaunchAgent plist written by path.
#   * .safe-ai-skill/: the kit's configuration of safe-ai-skill (its Solana rules, the
#     project's tier, its download-and-run deny, its extra secret globs). safe-ai-skill
#     asks before a write that loosens it; the kit refuses every write.
#   * .claude/security.json: the kit's tier, which apply copies into that policy.
#     safe-ai-skill reads no kit file, so it does not guard this one.
# The maintainer tier omits the last two: in the kit's repository editing them is a kit
# change.
DENY_KIT = [
    "Bash(chmod 777 *)",
    "Bash(chmod -R 777 *)",
    "Bash(chown *)",
    "Bash(defaults *)",
    "Edit(/.safe-ai-skill/**)",
    "Edit(/.claude/security.json)",
]

# Medium and High. The kit's own scripts: /update, /firewall and /add-skill run them,
# outside the sandbox, with the user's approval. Claude Code's sandbox reference lists Edit
# deny rules among those it applies to sandboxed commands' writes, as well as to the file
# tools, so from Medium nothing the agent runs changes them; /update itself runs outside
# the sandbox and still replaces them. An --agents install's .agents/bin has no Claude
# Code rules to carry this.
# Relaxed and the maintainer tier leave them writable: in the kit's repository editing them
# is how the kit is developed, and Relaxed writes no ask or deny for work in the project.
DENY_KIT_SCRIPTS = [
    "Edit(/.claude/bin/**)",
]

# Medium only. safe-ai-skill reads a `bash -c` string at every tier and gates the commands
# in it, and writes this same rule at High; at Medium the kit stands in front of it, which
# stops a skill's set-up line (memsearch's recall) there too.
DENY_BASH_C = [
    "Bash(bash -c *)",
]

# High only. The two places in a repository that make git run a program later, outside
# the agent's turn: .git/config (core.hooksPath, core.fsmonitor, core.pager, alias.* and
# the other keys that name a program) and .git/hooks/, whose scripts run on the next
# commit, checkout or merge. safe-ai-skill asks when a write names a program; High
# refuses every such write by the file tools, which a path with a `.git` segment
# otherwise only prompts for, and which bypassPermissions writes unasked.
#
# Relative and recursive, so a nested repository under the project is covered with the
# project's own, and no wider: a filesystem-wide `//**/.git/config` would also reach the
# sandbox as a write deny and refuse every `git clone` and `git init` at High.
#
# The case those rules miss is a linked worktree, whose .git is a file pointing at a
# common dir that holds the config and the hooks, usually outside the project.
# git_common_edit_deny() names that dir absolutely, on the machine that applies — never
# in the kit's committed settings.json (see the refusal in main).
DENY_GIT_CONFIG_AND_HOOKS = [
    "Edit(**/.git/config)",
    "Edit(**/.git/hooks)",
    "Edit(**/.git/hooks/**)",
]

# ===========================================================================
# the maintainer tier — the kit's own repository, never a user project (#162)
# ===========================================================================
# Relaxed, minus the denies that obstruct work ON the kit: the project's hook scripts are
# the kit's source, and the kit repo holds the policy.yaml and security.json install.sh
# ships.
# ~/.claude/hooks/** stays denied: the user's own hooks are not kit source.
MAINTAINER_OMIT_DENY = frozenset([
    "Edit(/.claude/hooks/**)",
    "Edit(/.safe-ai-skill/**)",
    "Edit(/.claude/security.json)",
])


def is_kit_checkout():
    """True only in a checkout of the kit's own repository.

    Two files no install ever writes into a project under these names: install.sh
    copies CLAUDE-solana.md in as CLAUDE.md (or AGENTS.md), and never copies itself.
    """
    return all(os.path.isfile(os.path.join(TARGET, f)) for f in ("CLAUDE-solana.md", "install.sh"))


# ===========================================================================
# tier -> generated lists
# ===========================================================================

def plan(tier):
    """Return ({list path: [group, ...]}, {scalar path: value or None})."""
    if tier == "maintainer":
        # Built from the base tier's plan, so it can never drift from it.
        lists, scalars = plan(MAINTAINER_BASE)
        lists["permissions.deny"] = [
            [r for r in group if r not in MAINTAINER_OMIT_DENY]
            for group in lists["permissions.deny"]
        ]
        return lists, scalars

    deny = [DENY_OWN_HOOKS]
    if tier != "off":
        deny.append(DENY_KIT)
    if tier in ("medium", "high"):
        deny.append(DENY_KIT_SCRIPTS)
    if tier == "medium":
        deny.append(DENY_BASH_C)
    if tier == "high":
        deny.append(DENY_GIT_CONFIG_AND_HOOKS + git_common_edit_deny())

    lists = {path: [] for path in MANAGED_LISTS}
    lists["permissions.allow"] = ALLOW
    lists["permissions.deny"] = deny
    # The kit writes no sandbox key and no scalar any more: safe-ai-skill writes the
    # sandbox. The lists stay managed so an apply removes what an earlier rule set
    # recorded writing; RETIRED_SCALARS does the same for the scalars, once.
    return lists, {}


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

# The scalars rule sets 1-16 wrote, with what they wrote. The kit writes none since rule
# set 17; an apply on a record from before it removes each one still holding a value the
# kit wrote, once. A value the user set since stays theirs, and so does every one after.
RETIRED_SCALARS = {
    "sandbox.enabled": (True, False),
    "sandbox.network.allowLocalBinding": (True,),
    "permissions.blockReadsOutsideWorkingDirectories": (True,),
}

# Canonical key order inside each regenerated container, so two applies of the same
# tier produce the same bytes no matter which keys existed before. Keys the kit does
# not manage keep their relative order, after the managed ones.
ORDER = {
    "permissions": ("allow", "ask", "deny"),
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


# Dropped by rule set 17, and emitted by an earlier one: safe-ai-skill holds each of these
# now, and the kit writes no sandbox key. Generated from every tier of rule set 16. Every
# install from before 17 has some of them unrecorded: the committed settings.json carried
# the `git -c core.fsmonitor=false` / `core.hooksPath=/dev/null` twins that its record left
# out, so each install kept them as its own. The first apply of rule set 17 removes them
# whatever the record says (removable below); a user rule byte-identical to one of these
# goes with them, which is the one case the record cannot tell apart anyway.
RULE_SET_17_DROPPED = [
    "Bash(dangerouslyDisableSandbox:true)",
    "Workflow",
    "Bash(/usr/bin/security *)",
    "Bash(anchor * --final*)",
    "Bash(anchor --final*)",
    "Bash(bash -lc *)",
    "Bash(cat *.env.*.keys)",
    "Bash(cat *.env.keys)",
    "Bash(cat *.env.keys.*)",
    "Bash(cat *.pem)",
    "Bash(cat *id.json)",
    "Bash(cat *keypair*.json)",
    "Bash(cat *keypair.json)",
    "Bash(cat keypair*.json)",
    "Bash(cat ~/.aws/*)",
    "Bash(cat ~/.cargo/credentials*)",
    "Bash(cat ~/.claude/.credentials.json)",
    "Bash(cat ~/.config/gh/hosts.yml)",
    "Bash(cat ~/.config/solana/*.json)",
    "Bash(cat ~/.config/varlock/*)",
    "Bash(cat ~/.git-credentials)",
    "Bash(cat ~/.gnupg/*)",
    "Bash(cat ~/.netrc)",
    "Bash(cat ~/.npmrc)",
    "Bash(cat ~/.ssh/*)",
    "Bash(cat ~/.varlock/*)",
    "Bash(claude *--add-dir*)",
    "Bash(claude *--allowed-tools*)",
    "Bash(claude *--allowedTools*)",
    "Bash(claude *--dangerously-skip-permissions*)",
    "Bash(claude *--mcp-config*)",
    "Bash(claude *--permission-mode*)",
    "Bash(claude *--permission-prompt-tool*)",
    "Bash(claude *--plugin-dir*)",
    "Bash(claude *--plugin-url*)",
    "Bash(claude *--setting-sources*)",
    "Bash(claude *--settings*)",
    "Bash(claude mcp add*)",
    "Bash(claude setup-token*)",
    "Bash(crontab*)",
    "Bash(dash -c *)",
    "Bash(dd *)",
    "Bash(devbox run *)",
    "Bash(direnv exec *)",
    "Bash(docker compose down *--volumes*)",
    "Bash(docker compose down *-v*)",
    "Bash(docker compose down --volumes*)",
    "Bash(docker compose down -v*)",
    "Bash(docker rm *)",
    "Bash(docker rmi *)",
    "Bash(docker system prune *)",
    "Bash(docker volume rm *)",
    "Bash(flock *)",
    "Bash(gh alias *)",
    "Bash(gh api *)",
    "Bash(gh auth token *)",
    "Bash(gh issue delete *)",
    "Bash(gh repo delete *)",
    "Bash(gh repo delete)",
    "Bash(gh secret set *)",
    "Bash(gh variable set *)",
    "Bash(git --config-env*)",
    "Bash(git --exec-path=*)",
    "Bash(git -C * --config-env*)",
    "Bash(git -C * --exec-path=*)",
    "Bash(git -C * checkout -- *)",
    "Bash(git -C * checkout --)",
    "Bash(git -C * clean *)",
    "Bash(git -C * clean)",
    "Bash(git -C * clone *--upload-pack*)",
    "Bash(git -C * clone --upload-pack*)",
    "Bash(git -C * config *alias.*)",
    "Bash(git -C * config alias.*)",
    "Bash(git -C * fetch *--upload-pack*)",
    "Bash(git -C * fetch --upload-pack*)",
    "Bash(git -C * gc *--prune*)",
    "Bash(git -C * gc --prune*)",
    "Bash(git -C * ls-remote *--upload-pack*)",
    "Bash(git -C * ls-remote --upload-pack*)",
    "Bash(git -C * prune *)",
    "Bash(git -C * prune)",
    "Bash(git -C * pull *--upload-pack*)",
    "Bash(git -C * pull --upload-pack*)",
    "Bash(git -C * push *--exec*)",
    "Bash(git -C * push *--mirror*)",
    "Bash(git -C * push *--receive-pack*)",
    "Bash(git -C * push --exec*)",
    "Bash(git -C * push --mirror*)",
    "Bash(git -C * push --receive-pack*)",
    "Bash(git -C * reflog delete *)",
    "Bash(git -C * reflog delete)",
    "Bash(git -C * reflog drop *)",
    "Bash(git -C * reflog drop)",
    "Bash(git -C * reflog expire *)",
    "Bash(git -C * reflog expire)",
    "Bash(git -C * reset *--ha*)",
    "Bash(git -C * reset --ha*)",
    "Bash(git -C * restore *)",
    "Bash(git -C * restore)",
    "Bash(git -c core.fsmonitor=false --config-env*)",
    "Bash(git -c core.fsmonitor=false --exec-path=*)",
    "Bash(git -c core.fsmonitor=false checkout -- *)",
    "Bash(git -c core.fsmonitor=false checkout --)",
    "Bash(git -c core.fsmonitor=false clean *)",
    "Bash(git -c core.fsmonitor=false clean)",
    "Bash(git -c core.fsmonitor=false clone *--upload-pack*)",
    "Bash(git -c core.fsmonitor=false clone --upload-pack*)",
    "Bash(git -c core.fsmonitor=false config *alias.*)",
    "Bash(git -c core.fsmonitor=false config alias.*)",
    "Bash(git -c core.fsmonitor=false fetch *--upload-pack*)",
    "Bash(git -c core.fsmonitor=false fetch --upload-pack*)",
    "Bash(git -c core.fsmonitor=false gc *--prune*)",
    "Bash(git -c core.fsmonitor=false gc --prune*)",
    "Bash(git -c core.fsmonitor=false ls-remote *--upload-pack*)",
    "Bash(git -c core.fsmonitor=false ls-remote --upload-pack*)",
    "Bash(git -c core.fsmonitor=false prune *)",
    "Bash(git -c core.fsmonitor=false prune)",
    "Bash(git -c core.fsmonitor=false pull *--upload-pack*)",
    "Bash(git -c core.fsmonitor=false pull --upload-pack*)",
    "Bash(git -c core.fsmonitor=false push *--exec*)",
    "Bash(git -c core.fsmonitor=false push *--mirror*)",
    "Bash(git -c core.fsmonitor=false push *--receive-pack*)",
    "Bash(git -c core.fsmonitor=false push --exec*)",
    "Bash(git -c core.fsmonitor=false push --mirror*)",
    "Bash(git -c core.fsmonitor=false push --receive-pack*)",
    "Bash(git -c core.fsmonitor=false reflog delete *)",
    "Bash(git -c core.fsmonitor=false reflog delete)",
    "Bash(git -c core.fsmonitor=false reflog drop *)",
    "Bash(git -c core.fsmonitor=false reflog drop)",
    "Bash(git -c core.fsmonitor=false reflog expire *)",
    "Bash(git -c core.fsmonitor=false reflog expire)",
    "Bash(git -c core.fsmonitor=false reset *--ha*)",
    "Bash(git -c core.fsmonitor=false reset --ha*)",
    "Bash(git -c core.fsmonitor=false restore *)",
    "Bash(git -c core.fsmonitor=false restore)",
    "Bash(git -c core.hooksPath=/dev/null --config-env*)",
    "Bash(git -c core.hooksPath=/dev/null --exec-path=*)",
    "Bash(git -c core.hooksPath=/dev/null checkout -- *)",
    "Bash(git -c core.hooksPath=/dev/null checkout --)",
    "Bash(git -c core.hooksPath=/dev/null clean *)",
    "Bash(git -c core.hooksPath=/dev/null clean)",
    "Bash(git -c core.hooksPath=/dev/null clone *--upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null clone --upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null config *alias.*)",
    "Bash(git -c core.hooksPath=/dev/null config alias.*)",
    "Bash(git -c core.hooksPath=/dev/null fetch *--upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null fetch --upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null gc *--prune*)",
    "Bash(git -c core.hooksPath=/dev/null gc --prune*)",
    "Bash(git -c core.hooksPath=/dev/null ls-remote *--upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null ls-remote --upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null prune *)",
    "Bash(git -c core.hooksPath=/dev/null prune)",
    "Bash(git -c core.hooksPath=/dev/null pull *--upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null pull --upload-pack*)",
    "Bash(git -c core.hooksPath=/dev/null push *--exec*)",
    "Bash(git -c core.hooksPath=/dev/null push *--mirror*)",
    "Bash(git -c core.hooksPath=/dev/null push *--receive-pack*)",
    "Bash(git -c core.hooksPath=/dev/null push --exec*)",
    "Bash(git -c core.hooksPath=/dev/null push --mirror*)",
    "Bash(git -c core.hooksPath=/dev/null push --receive-pack*)",
    "Bash(git -c core.hooksPath=/dev/null reflog delete *)",
    "Bash(git -c core.hooksPath=/dev/null reflog delete)",
    "Bash(git -c core.hooksPath=/dev/null reflog drop *)",
    "Bash(git -c core.hooksPath=/dev/null reflog drop)",
    "Bash(git -c core.hooksPath=/dev/null reflog expire *)",
    "Bash(git -c core.hooksPath=/dev/null reflog expire)",
    "Bash(git -c core.hooksPath=/dev/null reset *--ha*)",
    "Bash(git -c core.hooksPath=/dev/null reset --ha*)",
    "Bash(git -c core.hooksPath=/dev/null restore *)",
    "Bash(git -c core.hooksPath=/dev/null restore)",
    "Bash(git checkout -- *)",
    "Bash(git clean *)",
    "Bash(git clone *--upload-pack*)",
    "Bash(git clone --upload-pack*)",
    "Bash(git config *alias.*)",
    "Bash(git config alias.*)",
    "Bash(git fetch *--upload-pack*)",
    "Bash(git fetch --upload-pack*)",
    "Bash(git gc *--prune*)",
    "Bash(git gc --prune*)",
    "Bash(git ls-remote *--upload-pack*)",
    "Bash(git ls-remote --upload-pack*)",
    "Bash(git prune *)",
    "Bash(git pull *--upload-pack*)",
    "Bash(git pull --upload-pack*)",
    "Bash(git push *--exec*)",
    "Bash(git push *--mirror*)",
    "Bash(git push *--receive-pack*)",
    "Bash(git push --exec*)",
    "Bash(git push --mirror*)",
    "Bash(git push --receive-pack*)",
    "Bash(git reflog delete *)",
    "Bash(git reflog drop *)",
    "Bash(git reflog expire *)",
    "Bash(git reset *--ha*)",
    "Bash(git reset --ha*)",
    "Bash(git restore *)",
    "Bash(ionice *)",
    "Bash(kill -9 *)",
    "Bash(killall *)",
    "Bash(ksh -c *)",
    "Bash(launchctl *)",
    "Bash(less *id.json)",
    "Bash(mise exec *)",
    "Bash(mkfs*)",
    "Bash(pkill *)",
    "Bash(reboot *)",
    "Bash(rm -rf .)",
    "Bash(rm -rf ..)",
    "Bash(rm -rf .\\* *)",
    "Bash(rm -rf .git)",
    "Bash(rm -rf .git/*)",
    "Bash(rm -rf /)",
    "Bash(rm -rf /\\* *)",
    "Bash(rm -rf \\* *)",
    "Bash(rm -rf ~)",
    "Bash(rm -rf ~/)",
    "Bash(rm -rf ~/\\* *)",
    "Bash(security *)",
    "Bash(setsid *)",
    "Bash(sh -c *)",
    "Bash(shutdown *)",
    "Bash(solana -* authorize-nonce-account *)",
    "Bash(solana -* authorize-nonce-account)",
    "Bash(solana -* close-vote-account *)",
    "Bash(solana -* close-vote-account)",
    "Bash(solana -* config set *-k*)",
    "Bash(solana -* config set -k*)",
    "Bash(solana -* program close *--bypass-warning*)",
    "Bash(solana -* program close --bypass-warning*)",
    "Bash(solana -* program deploy *--final*)",
    "Bash(solana -* program deploy --final*)",
    "Bash(solana -* program set-upgrade-authority *--final*)",
    "Bash(solana -* program set-upgrade-authority --final*)",
    "Bash(solana -* program-v4 finalize *)",
    "Bash(solana -* program-v4 finalize)",
    "Bash(solana -* transfer *)",
    "Bash(solana -* transfer)",
    "Bash(solana -* withdraw-from-nonce-account *)",
    "Bash(solana -* withdraw-from-nonce-account)",
    "Bash(solana authorize-nonce-account *)",
    "Bash(solana close-vote-account *)",
    "Bash(solana config set *-k*)",
    "Bash(solana config set -k*)",
    "Bash(solana program close *--bypass-warning*)",
    "Bash(solana program close --bypass-warning*)",
    "Bash(solana program deploy *--final*)",
    "Bash(solana program deploy --final*)",
    "Bash(solana program set-upgrade-authority *--final*)",
    "Bash(solana program set-upgrade-authority --final*)",
    "Bash(solana program-v4 finalize *)",
    "Bash(solana transfer *)",
    "Bash(solana withdraw-from-nonce-account *)",
    "Bash(spl-token -* authorize *--disable*)",
    "Bash(spl-token -* authorize --disable*)",
    "Bash(spl-token -* burn *)",
    "Bash(spl-token -* burn)",
    "Bash(spl-token -* close *)",
    "Bash(spl-token -* close)",
    "Bash(spl-token authorize *--disable*)",
    "Bash(spl-token authorize --disable*)",
    "Bash(spl-token burn *)",
    "Bash(spl-token close *)",
    "Bash(sudo *)",
    "Bash(watch *)",
    "Bash(xxd *id.json)",
    "Bash(zsh -c *)",
    "Edit(**/.cargo/config.toml)",
    "Edit(**/.env)",
    "Edit(**/.env.*.local)",
    "Edit(**/.env.development)",
    "Edit(**/.env.local)",
    "Edit(**/.env.production)",
    "Edit(**/.env.staging)",
    "Edit(**/.env.test)",
    "Edit(/.claude/settings.*.json)",
    "Edit(/.claude/settings.json)",
    "Edit(/.claude/settings.local.json)",
    "Edit(/.mcp.json)",
    "Edit(//**/managed-settings.json)",
    "Edit(//Library/LaunchAgents)",
    "Edit(//Library/LaunchAgents/**)",
    "Edit(//Library/LaunchDaemons)",
    "Edit(//Library/LaunchDaemons/**)",
    "Edit(~/.bash_profile)",
    "Edit(~/.bashrc)",
    "Edit(~/.cargo/config)",
    "Edit(~/.cargo/config.toml)",
    "Edit(~/.claude/.credentials.json)",
    "Edit(~/.claude/agents/**)",
    "Edit(~/.claude/commands/**)",
    "Edit(~/.claude/cowork_plugins/**)",
    "Edit(~/.claude/daemon.json)",
    "Edit(~/.claude/launch.json)",
    "Edit(~/.claude/local/**)",
    "Edit(~/.claude/loop.md)",
    "Edit(~/.claude/output-styles/**)",
    "Edit(~/.claude/plugins/**)",
    "Edit(~/.claude/routines/**)",
    "Edit(~/.claude/rules/**)",
    "Edit(~/.claude/scheduled_tasks.json)",
    "Edit(~/.claude/settings.*.json)",
    "Edit(~/.claude/settings.json)",
    "Edit(~/.claude/settings.local.json)",
    "Edit(~/.claude/shell-snapshots/**)",
    "Edit(~/.claude/skills/**)",
    "Edit(~/.claude/workflows/**)",
    "Edit(~/.config/autostart)",
    "Edit(~/.config/autostart/**)",
    "Edit(~/.config/fish/conf.d/**)",
    "Edit(~/.config/fish/config.fish)",
    "Edit(~/.config/git/config)",
    "Edit(~/.gitconfig)",
    "Edit(~/.profile)",
    "Edit(~/.zlogin)",
    "Edit(~/.zprofile)",
    "Edit(~/.zshenv)",
    "Edit(~/.zshrc)",
    "Edit(~/Library/LaunchAgents)",
    "Edit(~/Library/LaunchAgents/**)",
    "Read(**/.env)",
    "Read(**/.env.*.local)",
    "Read(**/.env.development)",
    "Read(**/.env.local)",
    "Read(**/.env.production)",
    "Read(**/.env.staging)",
    "Read(**/.env.test)",
    "Read(~/**/IndexedDB/chrome-extension_*)",
    "Read(~/**/IndexedDB/chrome-extension_*/**)",
    "Read(~/**/Local Extension Settings)",
    "Read(~/**/Local Extension Settings/**)",
    "Read(~/.aws)",
    "Read(~/.aws/**)",
    "Read(~/.azure)",
    "Read(~/.azure/**)",
    "Read(~/.bash_history)",
    "Read(~/.cargo/credentials)",
    "Read(~/.cargo/credentials.toml)",
    "Read(~/.claude/.credentials.json)",
    "Read(~/.config/1Password)",
    "Read(~/.config/1Password/**)",
    "Read(~/.config/Bitwarden)",
    "Read(~/.config/Bitwarden/**)",
    "Read(~/.config/BraveSoftware/Brave-Browser)",
    "Read(~/.config/BraveSoftware/Brave-Browser/**)",
    "Read(~/.config/chromium)",
    "Read(~/.config/chromium/**)",
    "Read(~/.config/doctl)",
    "Read(~/.config/doctl/**)",
    "Read(~/.config/fish/fish_history)",
    "Read(~/.config/gcloud)",
    "Read(~/.config/gcloud/**)",
    "Read(~/.config/gh/hosts.yml)",
    "Read(~/.config/google-chrome)",
    "Read(~/.config/google-chrome/**)",
    "Read(~/.config/helm)",
    "Read(~/.config/helm/**)",
    "Read(~/.config/keepassxc)",
    "Read(~/.config/keepassxc/**)",
    "Read(~/.config/microsoft-edge)",
    "Read(~/.config/microsoft-edge/**)",
    "Read(~/.config/opera)",
    "Read(~/.config/opera/**)",
    "Read(~/.config/solana/id.json)",
    "Read(~/.config/vivaldi)",
    "Read(~/.config/vivaldi/**)",
    "Read(~/.docker/config.json)",
    "Read(~/.gem/credentials)",
    "Read(~/.git-credentials)",
    "Read(~/.gnome2/keyrings)",
    "Read(~/.gnome2/keyrings/**)",
    "Read(~/.gnupg)",
    "Read(~/.gnupg/**)",
    "Read(~/.kube/config)",
    "Read(~/.lesshst)",
    "Read(~/.local/share/fish/fish_history)",
    "Read(~/.local/share/keyrings)",
    "Read(~/.local/share/keyrings/**)",
    "Read(~/.mozilla/firefox)",
    "Read(~/.mozilla/firefox/**)",
    "Read(~/.netrc)",
    "Read(~/.node_repl_history)",
    "Read(~/.npmrc)",
    "Read(~/.password-store)",
    "Read(~/.password-store/**)",
    "Read(~/.psql_history)",
    "Read(~/.pypirc)",
    "Read(~/.python_history)",
    "Read(~/.sqlite_history)",
    "Read(~/.ssh)",
    "Read(~/.ssh/**)",
    "Read(~/.terraform.d/credentials.tfrc.json)",
    "Read(~/.vault-token)",
    "Read(~/.zhistory)",
    "Read(~/.zsh_history)",
    "Read(~/AppData/Local/BraveSoftware/Brave-Browser/User Data)",
    "Read(~/AppData/Local/BraveSoftware/Brave-Browser/User Data/**)",
    "Read(~/AppData/Local/Chromium/User Data)",
    "Read(~/AppData/Local/Chromium/User Data/**)",
    "Read(~/AppData/Local/Google/Chrome/User Data)",
    "Read(~/AppData/Local/Google/Chrome/User Data/**)",
    "Read(~/AppData/Local/Microsoft/Edge/User Data)",
    "Read(~/AppData/Local/Microsoft/Edge/User Data/**)",
    "Read(~/AppData/Local/Vivaldi/User Data)",
    "Read(~/AppData/Local/Vivaldi/User Data/**)",
    "Read(~/AppData/Roaming/Mozilla/Firefox)",
    "Read(~/AppData/Roaming/Mozilla/Firefox/**)",
    "Read(~/AppData/Roaming/Opera Software)",
    "Read(~/AppData/Roaming/Opera Software/**)",
    "Read(~/Library/Application Support/Arc)",
    "Read(~/Library/Application Support/Arc/**)",
    "Read(~/Library/Application Support/Bitwarden)",
    "Read(~/Library/Application Support/Bitwarden/**)",
    "Read(~/Library/Application Support/BraveSoftware/Brave-Browser)",
    "Read(~/Library/Application Support/BraveSoftware/Brave-Browser/**)",
    "Read(~/Library/Application Support/Chromium)",
    "Read(~/Library/Application Support/Chromium/**)",
    "Read(~/Library/Application Support/Firefox)",
    "Read(~/Library/Application Support/Firefox/**)",
    "Read(~/Library/Application Support/Google/Chrome)",
    "Read(~/Library/Application Support/Google/Chrome/**)",
    "Read(~/Library/Application Support/Microsoft Edge)",
    "Read(~/Library/Application Support/Microsoft Edge/**)",
    "Read(~/Library/Application Support/Vivaldi)",
    "Read(~/Library/Application Support/Vivaldi/**)",
    "Read(~/Library/Application Support/com.operasoftware.Opera)",
    "Read(~/Library/Application Support/com.operasoftware.Opera/**)",
    "mcp__cloudflare__execute",
    "mcp__context-mode__ctx_batch_execute",
    "mcp__context-mode__ctx_execute",
    "mcp__context-mode__ctx_execute_file",
    "mcp__context-mode__ctx_fetch_and_index",
    "mcp__context-mode__ctx_index",
    "mcp__playwright__browser_evaluate",
    "mcp__playwright__browser_network_request",
    "mcp__playwright__browser_run_code_unsafe",
    "anchor test*",
    "git submodule *",
    "surfpool *",
    "*.beeceptor.com",
    "*.burpcollaborator.net",
    "*.canarytokens.com",
    "*.catbox.moe",
    "*.deno.dev",
    "*.dnslog.cn",
    "*.fly.dev",
    "*.glitch.me",
    "*.gofile.io",
    "*.hookb.in",
    "*.interact.sh",
    "*.loca.lt",
    "*.localtunnel.me",
    "*.netlify.app",
    "*.ngrok-free.app",
    "*.ngrok.app",
    "*.ngrok.dev",
    "*.ngrok.io",
    "*.oast.fun",
    "*.oastify.com",
    "*.onrender.com",
    "*.pagekite.me",
    "*.pastebin.com",
    "*.pipedream.net",
    "*.repl.co",
    "*.replit.dev",
    "*.requestbin.com",
    "*.requestcatcher.com",
    "*.serveo.net",
    "*.tmpfiles.org",
    "*.trycloudflare.com",
    "*.tunnelmole.net",
    "*.vercel.app",
    "*.webhook.site",
    "*.workers.dev",
    "0x0.st",
    "anonfiles.com",
    "api.pushover.net",
    "api.telegram.org",
    "bashupload.com",
    "beeceptor.com",
    "burpcollaborator.net",
    "canarytokens.com",
    "catbox.moe",
    "dnslog.cn",
    "dpaste.com",
    "dpaste.org",
    "envs.sh",
    "file.io",
    "glot.io",
    "gofile.io",
    "hastebin.com",
    "hookb.in",
    "hooks.zapier.com",
    "interact.sh",
    "ix.io",
    "keep.sh",
    "loca.lt",
    "localtunnel.me",
    "maker.ifttt.com",
    "ngrok-free.app",
    "ngrok.app",
    "ngrok.io",
    "oast.fun",
    "oastify.com",
    "oshi.at",
    "pagekite.me",
    "paste.ee",
    "pastebin.com",
    "pipedream.net",
    "requestbin.com",
    "requestcatcher.com",
    "serveo.net",
    "sprunge.us",
    "temp.sh",
    "termbin.com",
    "tmpfiles.org",
    "transfer.sh",
    "trycloudflare.com",
    "tunnelmole.net",
    "typedwebhook.tools",
    "uguu.se",
    "webhook.site",
    "x0.at",
    "/Library/Keychains",
    "~/",
    "~/.aws",
    "~/.azure",
    "~/.bash_history",
    "~/.cargo/credentials",
    "~/.cargo/credentials.toml",
    "~/.claude/.credentials.json",
    "~/.claude/history.jsonl",
    "~/.claude/projects/**/*.jsonl",
    "~/.config/1Password",
    "~/.config/Bitwarden",
    "~/.config/BraveSoftware/Brave-Browser",
    "~/.config/chromium",
    "~/.config/doctl",
    "~/.config/fish/fish_history",
    "~/.config/gcloud",
    "~/.config/gh/hosts.yml",
    "~/.config/google-chrome",
    "~/.config/helm",
    "~/.config/keepassxc",
    "~/.config/microsoft-edge",
    "~/.config/opera",
    "~/.config/solana/*.json",
    "~/.config/solana/id.json",
    "~/.config/vivaldi",
    "~/.docker/config.json",
    "~/.gem/credentials",
    "~/.git-credentials",
    "~/.gnome2/keyrings",
    "~/.gnupg",
    "~/.kube/config",
    "~/.lesshst",
    "~/.local/share/fish/fish_history",
    "~/.local/share/keyrings",
    "~/.mozilla/firefox",
    "~/.netrc",
    "~/.node_repl_history",
    "~/.npmrc",
    "~/.password-store",
    "~/.psql_history",
    "~/.pypirc",
    "~/.python_history",
    "~/.sqlite_history",
    "~/.ssh",
    "~/.terraform.d/credentials.tfrc.json",
    "~/.vault-token",
    "~/.zhistory",
    "~/.zsh_history",
    "~/AppData/Local/BraveSoftware/Brave-Browser/User Data",
    "~/AppData/Local/Chromium/User Data",
    "~/AppData/Local/Google/Chrome/User Data",
    "~/AppData/Local/Microsoft/Edge/User Data",
    "~/AppData/Local/Vivaldi/User Data",
    "~/AppData/Roaming/Mozilla/Firefox",
    "~/AppData/Roaming/Opera Software",
    "~/Library/Application Support/Arc",
    "~/Library/Application Support/BraveSoftware/Brave-Browser",
    "~/Library/Application Support/Chromium",
    "~/Library/Application Support/Firefox",
    "~/Library/Application Support/Google/Chrome",
    "~/Library/Application Support/Microsoft Edge",
    "~/Library/Application Support/Vivaldi",
    "~/Library/Application Support/com.operasoftware.Opera",
    "~/Library/Keychains",
    ".",
    "/private/tmp",
    "/tmp",
    "/var/folders",
    "~/.anchor",
    "~/.anchor/**",
    "~/.avm",
    "~/.avm/**",
    "~/.bun",
    "~/.bun/**",
    "~/.cache/solana",
    "~/.cache/solana/**",
    "~/.cargo/bin",
    "~/.cargo/bin/**",
    "~/.cargo/env",
    "~/.cargo/git",
    "~/.cargo/git/**",
    "~/.cargo/registry",
    "~/.cargo/registry/**",
    "~/.config/solana/cli",
    "~/.config/solana/cli/**",
    "~/.local/share/pnpm",
    "~/.local/share/pnpm/**",
    "~/.local/share/solana",
    "~/.local/share/solana/**",
    "~/.npm",
    "~/.npm/**",
    "~/.nvm",
    "~/.nvm/**",
    "~/.rustup",
    "~/.rustup/**",
    "~/Library/Caches",
    "~/Library/Caches/**",
    "/Library/Application Support/ClaudeCode/managed-settings.json",
    "/Library/LaunchAgents",
    "/Library/LaunchDaemons",
    "~/.bash_profile",
    "~/.bashrc",
    "~/.cargo/config",
    "~/.cargo/config.toml",
    "~/.claude/settings.json",
    "~/.claude/settings.local.json",
    "~/.config/autostart",
    "~/.config/fish/conf.d",
    "~/.config/fish/config.fish",
    "~/.config/git/config",
    "~/.gitconfig",
    "~/.profile",
    "~/.zlogin",
    "~/.zprofile",
    "~/.zshenv",
    "~/.zshrc",
    "~/Library/LaunchAgents",
    ".git",
    "~/.cache",
    "~/.cargo/.crates.toml",
    "~/.cargo/.crates2.json",
    "~/.cargo/.global-cache",
    "~/.cargo/.global-cache-journal",
    "~/.cargo/.package-cache",
    "~/.cargo/.package-cache-mutate",
    "~/.cargo/advisory-db",
    "~/.cargo/advisory-db..lock",
    "~/.cargo/advisory-db.lock",
    "~/.cargo/advisory-dbs",
    "~/.config/solana",
]
LEGACY_RULE_IDS += RULE_SET_17_DROPPED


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
    """The shape git_common_write() (rule sets up to 16) or git_common_edit_deny() emit on SOME machine.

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


SAS = "safe-ai-skill@stbr"


def sas_state():
    """safe-ai-skill in this project: ("installed", scope), ("missing", None),
    ("disabled", None) or ("unknown", None). The same reading /update's sas_state makes:
    enabledPlugins from the local file, else the project's; then Claude Code's install list
    for a user-scope install or one for this project."""
    def enabled(path):
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            return None
        plugins = data.get("enabledPlugins") if isinstance(data, dict) else None
        return plugins.get(SAS) if isinstance(plugins, dict) else None

    on = enabled(os.path.join(TARGET, CONFIG, "settings.local.json"))
    if on is None:
        on = enabled(SETTINGS)
    if on is not True:
        return "disabled", None
    cfg = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    try:
        with open(os.path.join(cfg, "plugins", "installed_plugins.json"), encoding="utf-8") as f:
            recs = (json.load(f).get("plugins") or {}).get(SAS) or []
    except FileNotFoundError:
        recs = []
    except (OSError, ValueError, AttributeError):
        return "unknown", None
    here = os.path.realpath(TARGET)
    for scope in ("project", "user"):
        for r in recs:
            if not isinstance(r, dict) or r.get("scope", "project") != scope:
                continue
            if scope == "user" or os.path.realpath(r.get("projectPath") or "/nonexistent") == here:
                return "installed", scope
    return "missing", None


SAS_NOTE = {
    "installed": "installed and enabled (%s scope)",
    "missing": ("enabled but not installed: there is no sandbox and no guard here until it is. "
                "Run: claude plugin marketplace update stbr || claude plugin marketplace add "
                "https://github.com/solanabr/ai-kit.git; claude plugin install safe-ai-skill@stbr --scope project"),
    "disabled": ("not enabled in this project: there is no sandbox and no guard here, only the "
                 "kit's few rules. Enable safe-ai-skill@stbr under enabledPlugins"),
    "unknown": "could not read Claude Code's plugin list; run /doctor (check 11)",
}


def sas_line():
    state, scope = sas_state()
    return state, SAS_NOTE[state] % scope if state == "installed" else SAS_NOTE[state]


# ---------------------------------------------------------------- safe-ai-skill's tier

# safe-ai-skill takes a project's tier from its own setting, the top-level `tier:` of the
# project's .safe-ai-skill/policy.yaml, and reads no kit file. apply writes the kit's tier
# there (the maintainer tier as relaxed, Off as no line), changing that line alone: the rest
# of the file is install.sh's and /update's, but for the solana: on that policy mode adds
# where the file sets no solana. safe-ai-skill takes the tier as a floor for its hooks (raise
# only) and sets Claude Code's sandbox at it, lowering that only with the user's code.
POLICY_REL = ".safe-ai-skill/policy.yaml"
POLICY = os.path.join(TARGET, POLICY_REL)


def top_key_re(name):
    """A top-level key as YAML reads it: at column 0, plain or quoted."""
    return re.compile(r"""^(?:%s|"%s"|'%s')[ \t]*:(?=[ \t]|$)""" % (name, name, name))


POLICY_TIER_LINE = top_key_re("tier")
POLICY_SOLANA_LINE = top_key_re("solana")
# Any top-level key line of a block mapping. A column-0 line that is not one of these, a
# comment or blank is a form the kit does not edit line by line (a flow mapping, a list,
# a document marker, a directive): safe-ai-skill drops the whole file over a duplicate key
# or a second document, Solana switch and all, so the kit writes nothing into it.
TOP_KEY = re.compile(r"""^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[A-Za-z0-9_][^#:]*?)[ \t]*:(?=[ \t]|$)""")
DOC_MARKER = re.compile(r"^(---|\.\.\.)([ \t]|$)")
# safe-ai-skill's tier words, its old profile names included.
TIER_WORDS = {"off": "off", "relaxed": "relaxed", "strict": "relaxed", "autopilot": "relaxed",
              "medium": "medium", "high": "high", "paranoid": "high"}
OFF_NOTE = "the kit's tier is off: safe-ai-skill keeps its own tier, relaxed or above"
# What apply writes where the policy is missing. /update takes it for a kit copy and puts the
# kit's full policy back, keeping the tier (update.sh lists its blob, the tier line left out).
POLICY_MISSING = (
    "# safe-ai-skill project policy. /firewall wrote it because the kit's copy was missing;\n"
    "# /update puts the kit's copy back and keeps the tier below.\n"
    "solana: on\n"
)


def sas_tier(tier):
    return "relaxed" if tier == "maintainer" else tier


def policy_tier(tier):
    """The tier: line's value for a kit tier, None for none. safe-ai-skill never goes below
    relaxed, and notes a `tier: off` it ignores at every session start, so Off writes none."""
    t = sas_tier(tier)
    return None if t == "off" else t


def policy_linked():
    return os.path.islink(POLICY) or os.path.islink(os.path.dirname(POLICY))


def read_policy():
    """(text, None) for the policy as a regular UTF-8 file, else (None, why not). Opened
    without blocking, so a FIFO planted there fails at once, as it does in safe-ai-skill."""
    try:
        fd = os.open(POLICY, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0))
    except FileNotFoundError:
        return None, "is missing"
    except OSError as exc:
        return None, "could not be read (%s)" % (exc.strerror or exc)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None, "is not a regular file"
        chunks = []
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
    except OSError as exc:
        return None, "could not be read (%s)" % (exc.strerror or exc)
    finally:
        os.close(fd)
    try:
        return b"".join(chunks).decode("utf-8"), None
    except UnicodeDecodeError:
        return None, "is not UTF-8 text"


def policy_shape(text):
    """None when `text` is a block mapping the kit can edit line by line, else why not."""
    for line in text.splitlines():
        if not line.strip() or line[0] in " \t#":
            continue
        if DOC_MARKER.match(line):
            return "holds a YAML document marker (%s)" % line[:3]
        if not TOP_KEY.match(line):
            return "is not in the block form the kit edits (one top-level key: per line)"
    return None


def top_keys(text):
    keys = []
    for line in text.splitlines():
        m = TOP_KEY.match(line)
        if m:
            key = m.group(1)
            keys.append(key[1:-1] if key[:1] in "\"'" else key.strip())
    return keys


def value_after(lines, i):
    """The scalar a top-level key on lines[i] holds: on its line, or on the indented line
    after it (a block value)."""
    rest = lines[i].split(":", 1)[1].split("#", 1)[0].strip()
    if not rest:
        for line in lines[i + 1:]:
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if line[0] not in " \t":
                break
            rest = line.split("#", 1)[0].strip()
            break
    return rest.strip("'\"").strip().lower()


def policy_named():
    """(the tier the policy names, None) as safe-ai-skill reads it, or (None, why it gets
    none from the file). A tier word safe-ai-skill does not know comes back as written."""
    text, why = read_policy()
    if text is None:
        return None, (None if why == "is missing" else why)
    shape = policy_shape(text)
    if shape:
        return None, shape
    lines = text.splitlines()
    at = [i for i, line in enumerate(lines) if POLICY_TIER_LINE.match(line)]
    if len(at) > 1:
        return None, ("has %d top-level tier keys, so safe-ai-skill ignores the whole file "
                      "(the Solana switch too)" % len(at))
    if not at:
        return None, None
    word = value_after(lines, at[0])
    return TIER_WORDS.get(word, word or None), None


# safe-ai-skill's tiers in order. It never runs below relaxed, so the kit's Off (no line)
# ranks as relaxed, and removing a tier: relaxed at Off lowers nothing. A word it does not
# know ranks lowest.
TIER_RANK = {"relaxed": 1, "medium": 2, "high": 3}


def rank(tier):
    return 1 if tier is None else TIER_RANK.get(tier, 0)


def choose_tier(named, want, lower):
    """The tier the policy ends with: the kit's, or a higher one the file already names.
    Only an apply that names its tier (/firewall <tier>) moves the line down: install,
    /update and a bare apply never lower safe-ai-skill's tier, so a team's tier: high or
    one the user set by hand outlives them, and so does a security.json lowered behind
    the user's back."""
    if lower or rank(want) >= rank(named):
        return want
    return named


def kept_note(named, tier):
    return ("%s keeps tier %s, above the kit's %s. Only firewall.sh apply %s lowers it"
            % (POLICY_REL, named, tier, tier))


def policy_plan(tier, add_solana=False, lower=False):
    """(new text or None, what to say or None) for writing `tier` into the policy, and
    solana: on where the file sets no solana when `add_solana`. A higher tier the file
    names stays, line and all, unless `lower`. What to say starts with a verb in the past
    tense (policy_dry() turns it into a plan) or with WARNING: when the kit cannot write
    the file; then the text is None."""
    want = policy_tier(tier)
    fix = ("set tier: %s in it yourself" % want) if want else "remove its tier: line yourself"
    if policy_linked():
        return None, ("WARNING: %s or its directory is a link, which the kit never writes "
                      "through, so safe-ai-skill does not get this tier until it is a file of "
                      "this project: replace the link with a file, then run /firewall %s"
                      % (POLICY_REL, tier))
    if not os.path.lexists(POLICY):
        if want:
            return (POLICY_MISSING + "tier: %s\n" % want,
                    "created %s with tier: %s (/update puts the kit's full copy back)"
                    % (POLICY_REL, want))
        return POLICY_MISSING, ("created %s without a tier (%s; /update puts the kit's full "
                                "copy back)" % (POLICY_REL, OFF_NOTE))
    text, why = read_policy()
    if text is None:
        return None, "WARNING: %s %s, so the kit wrote no tier there; %s" % (POLICY_REL, why, fix)
    shape = policy_shape(text)
    if shape:
        return None, "WARNING: %s %s, so the kit wrote no tier there; %s" % (POLICY_REL, shape, fix)
    named = policy_named()[0]
    target = choose_tier(named, want, lower)
    keep = target != want
    eol = "\r\n" if "\r\n" in text else "\n"
    out, found, cont, held = [], False, False, []
    for line in text.splitlines(True):
        body = line.rstrip("\r\n")
        if cont:
            # The lines a replaced tier key held (a value on the next line) go with it.
            if not body.strip():
                held.append(line)
                continue
            if body[0] in " \t":
                held = []
                continue
            cont = False
        out.extend(held)
        held = []
        if POLICY_TIER_LINE.match(body):
            if keep:
                # The higher tier stays as the file spells it: policy_named() found one key.
                out.append(line)
                found = True
                continue
            # One top-level key: a second tier line would make safe-ai-skill drop the file.
            if target and not found:
                out.append("tier: %s" % target + line[len(body):])
            found = cont = True
            continue
        out.append(line)
    out.extend(held)

    def add(line):
        if out and not out[-1].endswith("\n"):
            out[-1] += eol
        out.append(line + eol)

    if target and not found:
        add("tier: %s" % target)
    tier_changed = "".join(out) != text
    solana_added = add_solana and not any(POLICY_SOLANA_LINE.match(line) for line in out)
    if solana_added:
        add("solana: on")
    new = "".join(out)
    if new == text:
        return None, (kept_note(named, tier) if keep else None)
    before, after = top_keys(text), top_keys(new)
    if ([k for k in after if k not in ("tier", "solana")] != [k for k in before if k not in ("tier", "solana")]
            or after.count("tier") != (1 if target else 0)
            or after.count("solana") != before.count("solana") + (1 if solana_added else 0)):
        return None, ("WARNING: %s did not come out with exactly one top-level tier, so the kit "
                      "wrote nothing there; %s" % (POLICY_REL, fix))
    wrote = (["tier: %s" % target] if target and tier_changed else []) + (["solana: on"] if solana_added else [])
    removed = tier_changed and not target
    if wrote:
        note = "wrote %s into %s" % (" and ".join(wrote), POLICY_REL)
        if keep:
            # No "tier: <word>" here: /update reads that as a tier it set.
            return new, note + " (its tier stays %s, above the kit's %s)" % (named, tier)
        return new, note + (" and removed its tier (%s)" % OFF_NOTE if removed else "")
    return new, "removed the tier from %s (%s)" % (POLICY_REL, OFF_NOTE)


def policy_dry(note):
    """`note` as what an apply would do."""
    verbs = {"created": "create", "wrote": "write", "removed": "remove"}
    return "would " + re.sub(r"\b(created|wrote|removed)\b", lambda m: verbs[m.group(1)], note)


def policy_unwritable():
    """Why the policy could not be written here, or None."""
    d = os.path.dirname(POLICY)
    if os.path.lexists(d) and not os.path.isdir(d):
        return "a file named .safe-ai-skill is where its directory belongs"
    if not os.access(d if os.path.isdir(d) else TARGET, os.W_OK):
        return "its directory is not writable"
    return None


def write_policy(text):
    """None when written, else a WARNING note."""
    try:
        os.makedirs(os.path.dirname(POLICY), exist_ok=True)
        write_atomic(POLICY, text)
    except OSError as exc:
        return ("WARNING: %s could not be written (%s), so safe-ai-skill does not get the kit's "
                "tier from it" % (POLICY_REL, exc.strerror or exc))
    return None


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
    print("safe-ai-skill : %s" % sas_line()[1])
    named, problem = policy_named()
    if named:
        print("its tier      : %s (%s): a floor; safe-ai-skill keeps its own tier when that "
              "is higher" % (named, POLICY_REL))
    else:
        print("its tier      : none: %s %s" % (POLICY_REL, problem or "names no tier"))
    print("absent        : %d recorded rules missing from %s" % (len(recorded - live), SETTINGS_REL))
    if declared and enforced_tier and declared != enforced_tier:
        print("drift         : declared '%s' has not been applied; run: firewall.sh apply" % declared)
    if recorded - live:
        print("drift         : settings.json lost rules the last apply wrote; re-apply")
    higher = not problem and named is not None and rank(named) > rank(policy_tier(declared))
    if declared and higher:
        print("note          : %s" % kept_note(named, declared))
    elif declared and (problem or named != policy_tier(declared)):
        _, plan_note = policy_plan(declared, add_solana=True)
        how = (plan_note[len("WARNING: "):] if plan_note and plan_note.startswith("WARNING: ")
               else "run: firewall.sh policy")
        print("drift         : safe-ai-skill does not have the declared tier in %s; %s"
              % (POLICY_REL, how))
    if "maintainer" in (declared, enforced_tier):
        print("WARNING       : maintainer tier — hook scripts and the safe-ai-skill policy "
              "editable. Only for working on the kit itself; never commit it as the default.")
    for found in keypair_denies(settings):
        print("WARNING       : " + KEYPAIR_WARNING % found)
    raise SystemExit(0)

tier = TIER_ARG or declared or "relaxed"
if tier not in TIERS and tier != "maintainer":
    die("unknown tier '%s' (expected one of: %s)" % (tier, ", ".join(TIERS)))

if MODE == "policy":
    # The declared tier only: an argument here would put a tier in safe-ai-skill's setting
    # that security.json and settings.json do not have.
    if TIER_ARG:
        sys.stderr.write("firewall.sh: policy takes no tier: it writes the one %s declares. "
                         "To change the tier: firewall.sh apply <tier>\n" % SECURITY_REL)
        raise SystemExit(2)
    text, note = policy_plan(tier, add_solana=True)
    if text is not None and policy_unwritable():
        text, note = None, ("WARNING: %s cannot be written: %s; fix that, then run /firewall %s"
                            % (POLICY_REL, policy_unwritable(), tier))
    if text is not None and not DRY:
        note = write_policy(text) or note
    if note and note.startswith("WARNING: "):
        print("policy: %s" % note)
        raise SystemExit(3)
    if text is None:
        want = policy_tier(tier)
        print("policy: %s" % (note or ("%s already has tier: %s" % (POLICY_REL, want) if want
                                       else "%s has no tier (%s)" % (POLICY_REL, OFF_NOTE))))
    else:
        print("policy: %s" % (policy_dry(note) if DRY else note))
    raise SystemExit(0)
if tier == "maintainer" and not is_kit_checkout():
    # Refused rather than downgraded: silently writing Relaxed would leave security.json
    # and settings.json disagreeing about what was asked for. This is also what keeps
    # /update from ever carrying a user project onto the tier — its re-apply fails here
    # and leaves settings.json untouched.
    die("tier 'maintainer' is only for a checkout of the solana-ai-kit repository "
        "(CLAUDE-solana.md and install.sh at its root), and %s is not one. It drops "
        "the denies that stop an agent rewriting the project's hook scripts or the "
        "safe-ai-skill policy. For a project, use relaxed: firewall.sh "
        "apply relaxed" % TARGET)

machine_common = git_common_outside()
would_refuse = False
if machine_common and tier == "high" and is_kit_checkout():
    # #165: a linked worktree of the kit's repository resolves its git common dir to
    # the main checkout, an absolute path on this machine. At High, git_common_edit_deny()
    # would put it in the settings.json every install copies. Refused, not rewritten: a
    # relative form (`../../.git`) is a different directory on every machine whose layout
    # differs. The other tiers emit no machine path.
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


upgrade_to_17 = not first_apply and (enforced_before.get("ruleSetVersion") or 0) < 17
dropped_17 = frozenset(RULE_SET_17_DROPPED)


def removable(path, entry):
    if first_apply:
        return kit_owned(owned, path, entry, False)
    if upgrade_to_17 and entry in dropped_17:
        return True
    if exact_record:
        return entry in recorded_ids
    return entry in recorded_ids and kit_owned(owned, path, entry, True)


# An apply that names its tier is the user's /firewall <tier>, the one way to lower the
# policy's tier. install.sh passes its tier with --no-policy and then runs policy.
policy_text, policy_note = (None, None) if NO_POLICY else policy_plan(tier, lower=bool(TIER_ARG))
# Checked before anything is written, so a policy that cannot take the tier leaves
# settings.json, security.json and the policy as they were, not two of them moved.
if policy_text is not None and not DRY and policy_unwritable():
    die("%s cannot be written: %s. Nothing was written: %s, %s and the policy stay as "
        "they were. Fix that, then run: firewall.sh apply %s"
        % (POLICY_REL, policy_unwritable(), SETTINGS_REL, SECURITY_REL, tier))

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

# The scalars an earlier rule set wrote leave once, on the first apply of this one, and
# only while they still hold a value the kit wrote.
if first_apply or upgrade_to_17:
    for path, wrote in RETIRED_SCALARS.items():
        node, last = container(settings, path, False)
        if node is None or last not in node:
            continue
        value = node[last]
        if isinstance(value, bool) and value in wrote:
            del node[last]
            print("  %s: removed (was %r; safe-ai-skill writes the sandbox)" % (path, value))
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
    if policy_text is not None:
        print("  dry run: policy: %s" % policy_dry(policy_note))
    elif policy_note:
        print("  dry run: policy: %s" % policy_note)
    print("  dry run: %s and %s were not written" % (SETTINGS_REL, SECURITY_REL))
    if would_refuse:
        print("  dry run: exit 1, because a real apply would be refused (WARNING above)")
    raise SystemExit(1 if would_refuse else 0)

# Claude Code's sandbox refuses a sandboxed command's write to .claude/settings.json, and
# the kit's own Edit denies reach security.json; safe-ai-skill keeps the sandbox on at every
# tier but Off. settings.json goes first, and in the sandbox it is the write refused, so
# such a run changes nothing (write_atomic removes its scratch file). Elsewhere a failure on
# security.json would leave settings.json already written. Either way, one line instead of
# a traceback.
try:
    write_atomic(SETTINGS, settings_text)
    write_atomic(SECURITY, security_text)
except PermissionError as exc:
    die("could not write %s and %s (%s). Claude Code's sandbox refuses these writes to a "
        "sandboxed command: run firewall.sh outside the sandbox"
        % (SETTINGS_REL, SECURITY_REL, exc.strerror or exc))
print("  wrote %s (%d rules) and %s" % (SETTINGS_REL, len(rule_ids), SECURITY_REL))
if policy_text is not None:
    policy_note = write_policy(policy_text) or policy_note
if policy_note:
    print("  policy: " + policy_note)
sas_now, sas_text = sas_line()
if sas_now != "installed":
    print("  WARNING: safe-ai-skill is " + sas_text)
print("  Claude Code reloads the permission rules in the running session")
if tier == "maintainer":
    print("  WARNING: maintainer tier. The hook scripts and the safe-ai-skill policy are "
          "editable. Do not commit this security.json or settings.json — validate.sh refuses "
          "them. Back to the default when done: firewall.sh apply relaxed")
PY
