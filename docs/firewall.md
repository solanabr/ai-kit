# Firewall tiers and safety gates

The kit's firewall is [safe-ai-skill](https://github.com/solanabr/safe-ai-skill), a Claude Code plugin the kit requires and installs. It gates every command, file read and write, and MCP call; redacts keys and tokens from tool output; checks skill packs and MCP servers at session start; and writes [Claude Code's sandbox](https://code.claude.com/docs/en/sandboxing) into the project's `.claude/settings.local.json`. Its Solana rules are a safe-ai-skill setting, off by default; the kit turns them on with `solana: on` in the project's `.safe-ai-skill/policy.yaml`: cluster resolution, mainnet and irreversible actions, spend caps and grants. The kit picks the tier per project, in `.claude/security.json`, writes it into the same policy (`tier:`), and writes its allow list and a few rules of its own into `.claude/settings.json`. safe-ai-skill reads no kit file: the kit sets it up through its own settings.

One tier is in force per project: **Off**, **Relaxed** (the default), **Medium** or **High**.

| Your situation | Tier |
|----------------|------|
| Your own project on your own machine, or a headless run in CI | **Relaxed** |
| Reading code you did not write: an audit, a dependency, a repo you cloned to inspect | **Medium** |
| A repo you distrust, or a machine that holds production credentials | **High** |
| A container or VM you already isolated, with your own policy | **Off** |

Run `/firewall` to see the tier and `/firewall <tier>` to switch. `/firewall` records the tier in `.claude/security.json` and writes it into safe-ai-skill's own setting, the `tier:` line of `.safe-ai-skill/policy.yaml`. safe-ai-skill reads no kit file: it takes that line as a floor for the project, raises its own tier to it and moves its sandbox block up with it as soon as the file changes, and lowers the block only with your confirmation code. It never goes below the tier you set for it yourself, user-wide with `safe-ai-skill tier`, Relaxed unless you changed it, and lowering that one takes your confirmation code. The kit's own permission rules apply in the running session too, since Claude Code reloads its settings files when they change. Put rules of your own in `.claude/settings.local.json`: `/firewall` never touches it, and safe-ai-skill keeps every entry there it did not write. Medium and High are for interactive sessions only.

Every gate, tier by tier, is in safe-ai-skill's [docs/tiers.md](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md). This page is what the kit adds, and how the two fit.

## The tiers in detail

At every tier the agent cannot edit the kit's hook scripts in `.claude/hooks/` or your own in `~/.claude/hooks/`.

### Off

**Use it for** a machine you have already isolated (a container or throwaway VM), or a session where you supply your own policy in `~/.claude/settings.json`.

- **The kit:** writes its allow list and the hook-script deny, nothing else.
- **safe-ai-skill:** runs at the tier you set for it, Relaxed unless you changed it, with its sandbox. A kit tier cannot lower it. To turn the firewall itself off, run `safe-ai-skill tier off` in your own terminal; it asks for your confirmation code. At its Off every hook is quiet and the sandbox block is taken out of the project, and only safe-ai-skill's own files stay protected.

### Relaxed (default)

**Use it for** local development: your own machine and your own repo, where the toolchain should just work. It is also the tier for headless runs ([why](#what-the-tiers-do-not-do)).

- **Reads:** keys and credential stores, wallets, shell history and production env files (`.env.production`, `.env.prod*`, `.env.prd`, `.env.live`) are denied, to the file tools, to the commands that name them and, through the sandbox, to every sandboxed process. The project's `.env` stays readable.
- **Writes and network:** the sandbox is on, with every host open but the refused ones: request bins, tunnels, paste hosts and Solana's mainnet RPC hosts, including every host of the providers whose names serve mainnet and devnet alike (Helius's `*.helius-rpc.com`, Triton's `*.rpcpool.com`, Syndica, extrnode), devnet's too. A sandboxed script or test on devnet reaches it through `api.devnet.solana.com`, or Claude runs it outside. What signs with your wallet runs outside it.
- **On-chain:** on mainnet, and on a cluster safe-ai-skill cannot name for certain, what cannot be undone and a transfer of SOL are denied and every other write asks. On devnet, testnet and a local validator writes run.
- **Destructive:** history loss in git, catastrophic deletes and system commands (`sudo`, a crontab, `shutdown`) are denied; a publish, a discard of uncommitted work over the whole tree and a request that carries secret material ask.
- **The kit adds:** denies on `chmod 777`, `chown`, `defaults` and edits of `.safe-ai-skill/`.

### Medium

**Use it for** reading code you did not write: audits, dependency triage, a repo you cloned to look at. Interactive sessions only.

- **safe-ai-skill, beyond Relaxed:** the project's `.env` denied to reads and writes, the wallet files closed to sandboxed commands, a request body to any other host asked, force push and `gh pr merge` asked, publishes denied, SIGKILL, `killall`, `pkill` and container, image and volume removal denied, and the MCP code executors (`context-mode`'s, Playwright's) refused by name. On-chain, devnet, testnet and a local validator still run through the `solana`, `spl-token` and `anchor` CLIs, which run outside the sandbox; inside it, devnet's and testnet's RPC hosts are closed too, so a script on them runs outside.
- **The kit adds:** a deny on writes to its own scripts in `.claude/bin/`, by the file tools and by sandboxed commands, and a `bash -c` deny, which also stops a skill's set-up line that runs one (memsearch's recall).

### High

**Use it for** a repo you actively distrust, or a session on a machine that holds production credentials. Interactive sessions only.

- **safe-ai-skill, beyond Medium:** reads fenced to the project and the toolchain; `.claude/settings.json`, `.claude/settings.local.json` and `.mcp.json` locked; mainnet writes, force push and `gh pr merge` denied; on a test cluster an irreversible action denied and every other write asked; starting a workflow and retrying a command outside the sandbox asked; `bash -c` denied.
- **The kit adds:** the deny on writes to its own scripts in `.claude/bin/`, as at Medium, and denies on the file tools' writes to a repository's `.git/config` and `.git/hooks/`, which a path with a `.git` segment otherwise only prompts for, and which `bypassPermissions` writes unasked.

### Maintainer (the kit repository only)

**Use it for** working on the solana-ai-kit repository itself, and nothing else. [Details](#the-maintainer-tier).

It is Relaxed without the two kit denies that obstruct work on the kit: the hook scripts in `.claude/hooks/` and `.safe-ai-skill/` are editable. safe-ai-skill reads it as Relaxed. `firewall.sh` refuses it in any other project, `/update` never re-applies it, `/doctor` reports it as a failure and `validate.sh` refuses it as the committed default.

## Who enforces what

| Layer | Written by | Holds when |
|---|---|---|
| safe-ai-skill's hooks | the plugin | While `safe-ai-skill@stbr` is installed and enabled, on Claude Code 2.1.295 or newer. They run on every Bash call, the file tools, WebFetch, the Skill tool, every `mcp__*` tool, permission prompts, each prompt and session start. Its engine ships prebuilt for macOS and Linux (x64, arm64) and for 64-bit Windows under Git Bash; elsewhere it fails open with a notice |
| Claude Code's sandbox | safe-ai-skill, into `.claude/settings.local.json`, at every tier but its Off | While safe-ai-skill is on, and while no settings file sets `sandbox.enabled` to `false`. It covers every process a sandboxed Bash command starts. It does not cover the file tools, an MCP server's process, or a command line led by an excluded command |
| Permission rules | safe-ai-skill (its High asks and denies, into `.claude/settings.local.json`) and the kit (its allow list and the denies below, into `.claude/settings.json`) | In every permission mode, `bypassPermissions` included. A rule matches the literal command or tool form |

Without safe-ai-skill installed and enabled there is no sandbox and no guard: only the kit's few rules below, and `/firewall`, `/doctor` and the session-start line say so. A plugin install of the kit has no `security.json`, so safe-ai-skill runs at your own tier there. An `--agents` install has no Claude Code hooks, rules or sandbox; what each other agent enforces is in [other-agents.md](other-agents.md).

The kit pins the plugin version it is tested with: **1.3.10**, commit `68b69a54` in [`.claude-plugin/marketplace.json`](../.claude-plugin/marketplace.json), with the kit's `.safe-ai-skill/policy.yaml`. A plugin release reaches kit users only when the kit moves that pin.

## safe-ai-skill: install, policy and opting out

The kit pins safe-ai-skill in its own `stbr` marketplace. A plugin release reaches you only when the kit moves that pin, and `/update` then moves an installed plugin to it.

**How it is installed**

- **Full install:** `.claude/settings.json` enables `safe-ai-skill@stbr`, but Claude Code installs a plugin from an external source only when each user runs the install, so `install.sh` runs `claude plugin install safe-ai-skill@stbr --scope project` for you. It refreshes the machine's copy of the `stbr` marketplace first, because a stale copy installs the version it lists; where there is none, it registers it and tries again. When `SOLANA_AI_KIT_UPSTREAM` points at a fork and the machine has no `stbr` marketplace yet, the fork's is the one registered as `stbr`.
- **When it is skipped:** `--no-safe-ai-skill` (or `SOLANA_AI_KIT_SAFE_AI_SKILL=0`), a missing `claude` CLI, a platform with no engine build, or an install from a local clone (`SOLANA_AI_KIT_LOCAL_SRC`) unless `SOLANA_AI_KIT_SAFE_AI_SKILL=1` is set. The closing message then prints the command, and says that until it runs the project has no firewall. Someone who clones a project that commits the kit config runs it once.
- **Plugin install:** `solana-ai-kit@stbr` depends on `safe-ai-skill@stbr`, so installing the kit plugin installs it.
- **`--agents` install (Codex, opencode):** its hooks are Claude Code only. Vet add-ons with its CLI instead: `npx @stbr/safe-ai-skill add skill|mcp <source>`.
- `/doctor` reports whether it is installed. It and `/update` compare every install on the machine with the version the kit pins, since Claude Code keeps one per project and moves none by itself, and print the line that moves each older one.

**Turning it off** — `"safe-ai-skill@stbr": false` under `enabledPlugins` in `.claude/settings.local.json` — turns the firewall off: no hook, no sandbox, no redaction, no on-chain gate. Only the kit's few rules in the gate table below stay. To keep the plugin and quiet it for a project, run `/firewall off` first, which takes the kit's `tier:` line out of the project's policy (safe-ai-skill keeps that line as a floor, over your own Off too), then `safe-ai-skill tier off --project` in your own terminal, which needs your confirmation code and keeps its own files protected.

**The project policy.** The full install writes `.safe-ai-skill/policy.yaml`, which safe-ai-skill merges over its default policy. A project policy can only tighten. The kit's sets:

- `solana: on`: safe-ai-skill's Solana rules, a setting of its own that is off by default. The kit turns it on here; safe-ai-skill does not look for a kit project to decide it. `/update` adds the line to a policy you edited that sets no `solana`, and keeps the old on-chain and egress guards until it is there; `solana: off` is your choice and stays. A plugin install has no project policy: put `solana: on` in `~/.safe-ai-skill/policy.yaml` to turn them on for every project.
- `tier:`: the project's tier, safe-ai-skill's own setting. `/firewall` writes it from `.claude/security.json`, and `/update` and `install.sh` keep it in step, in a policy you edited too: change the tier with `/firewall`, not here. Only `/firewall <tier>` lowers it: `install.sh`, `/update` and a bare `/firewall apply` keep a higher tier the file names, such as a team's `tier: high`, and `install.sh` starts the kit at it. At Off there is no line, since safe-ai-skill never goes below relaxed. The kit writes it only into a plain `key: value` file it can edit line by line: a link, a flow mapping (`{...}`) or a file with a `---` marker gets a WARNING instead, and `/firewall show` says what to do. safe-ai-skill takes it as a floor and sets its sandbox block at it, lowering the block only with your confirmation code. `/update` compares the rest of the file with the kit's copies to tell whether you edited it.
- `supply_chain.exec_install_scripts: deny`: download-and-run (`curl … | sh`, `bash <(curl …)`) from a host outside safe-ai-skill's installer list is denied instead of asked. The Anza and rustup installers still run.
- `secrets.deny_read_globs`: project keypairs (`**/*-keypair.json`), shell and REPL history, `~/.ssh`, the macOS keychain files, key containers (`.kdbx`, `.ppk`, `.p12`, `.pfx`, `.jks`, `.keystore`) and `~/.superstack/config.json`, on top of safe-ai-skill's own secret classes.

`install.sh` writes the file, and `/update` adds it when missing and refreshes it while it is still an unedited copy the kit shipped. Once you edit it, it is yours: `/update` leaves it alone and names what it lacks. The kit denies the agent edits to it from Relaxed up, and safe-ai-skill asks before a write that would loosen it. It is gitignored with the rest of the kit config; `/commit-claude-config` shares it with teammates.

**Changed skill packs.** safe-ai-skill checks each `ext/` pack on its own and never moves one. From Relaxed up, it denies a pack in place when its files changed since it pinned them, or a check finds a BLOCK, until you run `safe-ai-skill verify approve <pack>` in your own terminal; the agent can't. At High it also denies a pack with a HIGH heuristic finding until you trust or approve it. `/update` names the packs it changed, with the command that approves each.

## Permissions and Safety Gates

Edits and commits run without hooks, formatters or extra prompts. The gates sit around secrets, on-chain writes and destructive commands, and safe-ai-skill holds nearly all of them. The rows that name it link to its per-tier tables.

| Gate | Where | What happens |
|------|-------|--------------|
| Firewall tier | `.claude/security.json` names it; `/firewall` writes the kit's rules into `.claude/settings.json` and the tier into `.safe-ai-skill/policy.yaml` (`tier:`), where safe-ai-skill reads it | Decides how much of the policy below applies. Default: **Relaxed**. safe-ai-skill follows a raise at once, and Claude Code reloads the kit's own rules in the running session. See [Firewall tiers](../README.md#firewall-tiers) |
| Keys, wallets, credential stores, shell history and production env files, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#key-material-and-home-credential-stores) | safe-ai-skill, with its own hooks and its sandbox block | Denied at every tier, to the file tools, to any command that names them and to sandboxed processes. The project's own env file is denied from Medium |
| On-chain writes, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#on-chain-unrecoverable-vs-counterparty) | safe-ai-skill, with its own hooks | It resolves the cluster from the command, the CLI config and Anchor.toml. On mainnet or a cluster it cannot name, irreversible actions and SOL transfers are denied and other writes ask (denied at High); on devnet, testnet and a local validator they run, and at High each write asks and an irreversible one is denied |
| Git and GitHub, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#git-and-gh-guard) | safe-ai-skill, with its own hooks | History loss and git config keys that name a program are denied at every tier; a discard of uncommitted work over the whole tree asks (denied from Medium); force push and merging a pull request ask from Medium (denied at High) |
| Publishing and download-and-run, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#package-publish) | safe-ai-skill, with its own hooks | A publish asks at Relaxed and is denied from Medium; download-and-run is denied through the kit's policy unless the host is on the installer list |
| Data leaving the machine, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#exfiltration-tripwire) | safe-ai-skill, with its own hooks and its sandbox block | Request bins, tunnels and paste hosts are refused; a key or env file sent by path is denied; a request that carries secret material asks, and from Medium any other request body asks |
| The machine and the firewall itself, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#tamper-settings-hooks-and-config-content) | safe-ai-skill, with its own hooks | System commands, catastrophic deletes and settings that would turn it off are denied; kills and container removals are denied from Medium |
| MCP calls, through [safe-ai-skill](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#mcp-calls) | safe-ai-skill, with its own hooks | Value-moving tools ask (denied at High) on any server; the code executors of `context-mode` and Playwright are refused by name from Medium |
| The kit's hook scripts and your own: `.claude/hooks/`, `~/.claude/hooks/` | deny rules | Blocked to the file tools at every tier, Off included. They are executable scripts, and `/firewall` changes every tier knob without touching them |
| `chmod 777`, `chmod -R 777`, `chown`, `defaults`, and edits of `.safe-ai-skill/` | deny rules at Relaxed, Medium and High | Blocked. safe-ai-skill has no rule for these. `defaults` writes macOS preferences, a LaunchAgent plist among them. `.safe-ai-skill/` is the kit's configuration of safe-ai-skill, which asks before a write that loosens its `policy.yaml` and denies writes to the rest of the folder |
| The kit's own scripts in `.claude/bin/` | deny rules at Medium and High | Blocked to the file tools; Claude Code's sandbox reference lists `Edit` deny rules among those it applies to sandboxed commands' writes, so those are refused too. `/update`, `/firewall` and `/add-skill` run these scripts outside the sandbox with your approval; `/update` itself runs there and still replaces them. Relaxed leaves them writable, as the maintainer tier built on it needs. An `--agents` install keeps them in `.agents/bin/`, which no Claude Code rule governs |
| `bash -c` | deny rule at Medium | Blocked, a skill's set-up line included (memsearch's recall). safe-ai-skill reads the string of every shell `-c` at every tier and gates the commands in it, and writes this same rule at High |
| A repository's `.git/config` and `.git/hooks/`, by the file tools | deny rules at High | Blocked. A config key or a hook names a program git runs later; safe-ai-skill asks when a write names one, and High refuses every such write |
| `bash .claude/bin/skills.sh list` and `add <id>` (`.agents/bin/` with `--agents`) | allow rules | No prompt, so an agent can install the extension pack it needs. `add` clones the kit and its submodules over the network and installs the pack; each pack is pinned to a commit (submodule or registry `commit`) that moves only through a reviewed PR. `prune`, `select` and `uninstalled` still prompt |
| `bash .claude/bin/decisions.sh` and `bash .claude/bin/report-page.sh` | allow rules | No prompt, at every tier, for the two helpers, listed for the same reason as `skills.sh`: `decisions.sh` keeps the decision record under the repository's git common directory, and `report-page.sh` renders a JSON file as a local HTML page, a decision sheet or a report, with no network request. Each rule names one script path; `bash` itself gains nothing |
| A subagent writing the decision record: `decisions.sh add` or `supersede`, or `Write`, `Edit`, `MultiEdit` or `NotebookEdit` aimed inside the record directory, links resolved | `decisions-guard.sh` | Blocked at every tier, for any call whose payload carries an `agent_id` (a subagent, a workflow's agents included); the main session passes before anything is read. Whatever the record holds reaches every agent as the user's decision, so only the user's session writes it. Other write routes are a documented limit, not a boundary this guard claims: see [`docs/decisions.md`](decisions.md) |

## How a tier is expressed

`/firewall` owns one block in `.claude/settings.json`: the allow list and the kit's denies above. Claude Code merges permission lists across every settings file and a `deny` from any scope wins, with no un-deny, so the block is regenerated rather than layered: each apply removes exactly the rule strings the last one recorded in `.claude/security.json` under `enforced.ruleIds` and writes the new tier's. A rule you added yourself is not in that record and stays. One case cannot be told apart: a rule byte-identical to a kit rule in the same list. On the first apply it is taken as the kit's; after that, whoever wrote it first owns it.

`permissions.allow` is the same at every tier. Bare `Read`, `Glob` and `Grep` allow reads anywhere, which sandboxed Bash can do already, and safe-ai-skill's denies still refuse what they cover. `Edit(/**)` pre-approves edits under the project root, so an edit outside the project prompts at every tier. An allow outranks no hook: safe-ai-skill decides before the permission layer.

Since rule set 17 the kit writes no sandbox key and none of the denies safe-ai-skill holds: a kit copy would override the verdict chosen there, an ask or no opinion at Off, since a deny wins from any file. `/update` moves an existing install with one apply, which removes the old block, the three sandbox scalars the kit used to write and the `git -c` twins earlier rule sets left unrecorded. It re-applies only when `RULE_SET_VERSION` in the `firewall.sh` it copied in is above `enforced.ruleSetVersion` in your `security.json`.

The generator refuses High in a linked worktree of the kit's own repository: High names the worktree's git common directory by absolute path, which would land in the `settings.json` every install copies. Regenerate the committed files in the main checkout or a clean copy. In a user project's worktree the absolute path is written, since High needs it there and it is inert anywhere else.

### The maintainer tier

`maintainer` is a fifth tier, **only for working on the solana-ai-kit repository itself — never a user project** ([#162](https://github.com/solanabr/ai-kit/issues/162)). It is Relaxed without `Edit(/.claude/hooks/**)` and `Edit(/.safe-ai-skill/**)`, because the hook scripts and the policy `install.sh` ships are the kit's source. `~/.claude/hooks/**` stays denied.

`security.json` records it as `"tier": "relaxed"` with `"maintainer": true` beside it, and the apply writes `tier: relaxed` into `.safe-ai-skill/policy.yaml`, so safe-ai-skill runs at Relaxed. Four things keep it out of user projects: `firewall.sh` refuses it unless `CLAUDE-solana.md` and `install.sh` sit at the project root, `install.sh --tier` does not accept it, `/update` reports a declared `maintainer` and re-applies nothing, and `validate.sh` fails when it is the committed default. `/doctor` reports it as a failure, so it is not forgotten.

Switch with `bash .claude/bin/firewall.sh apply maintainer` and restart the session. Claude Code protects `.claude/settings.json` from sandboxed shell writes, so run it from a separate terminal or with `!` in the prompt. Before committing, restore the two files with `git checkout -- .claude/settings.json .claude/security.json`.

## What the tiers do not do

A security feature that is oversold is worse than one that is understood.

- **Close egress for a local MCP server.** It runs in its own process, outside the sandbox and outside the file tools. safe-ai-skill reads its calls, and refuses the code executors by name from Medium; what the server does with its own network access is not gated.
- **Lower safe-ai-skill.** A kit tier can only raise it. `/firewall off` takes the kit's `tier:` floor out of the policy and leaves safe-ai-skill at your own tier; turning it off is then `safe-ai-skill tier off --project`, with your code. While the policy names a tier, safe-ai-skill stays at it.
- **Keep the project's `.env`, or any value already read, from the model at Relaxed.** Relaxed's guarantee is that a secret will not *additionally* reach a third party. Medium and High deny the agent's reads of the file.
- **Survive a settings file that turns the sandbox off.** safe-ai-skill writes nothing while any settings file sets `sandbox.enabled` to `false`, and an agent cannot write that key from Relaxed up. A `false` in your own `~/.claude/settings.json` turns it off for every project.
- **Hold when Claude Code itself is started with `--settings`, `--permission-mode`, `--setting-sources` or `CLAUDE_CONFIG_DIR`.** A flag or an env var outranks or replaces the settings files; only root-owned managed settings close them, and the kit will not install those for you. A nested `claude` the agent starts with one of them is denied by safe-ai-skill.
- **Run in CI at Medium or High.** Headless, nobody answers a prompt. At Relaxed safe-ai-skill leaves a routine ask (a command on a test cluster it names, a CI checkout's discard) to Claude Code's own permissions and denies every other ask; Medium denies routine asks too, and High denies them all. `CONFIRM_MAINNET=1` in the run's own environment lets a plain mainnet command through below High, never a SOL transfer. Run CI on Relaxed or Off.

How safe-ai-skill decides that a run is headless, and what it does there, is in its [docs/tiers.md](https://github.com/solanabr/safe-ai-skill/blob/main/docs/tiers.md#headless).

## Per-harness enforcement

A tier is only as real as the runtime that reads it. Claude Code enforces all of it. Grok Build applies the kit's permission rules, and runs safe-ai-skill's hooks only where the plugin is enabled for it, which the kit's install doesn't do from Grok 1.0.106; Claude Code's sandbox doesn't apply there. Codex runs none of safe-ai-skill's hooks, and every other Agent Skills client treats the house rules as a request. See [other-agents.md](other-agents.md).
