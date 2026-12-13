# Install the kit

| Route | Use it when |
|-------|-------------|
| [Installer](#installer) | You use Claude Code and want the full kit in a project. Start here |
| [From a clone](#from-a-clone) | You want to pin a release, or read every file before it reaches your project |
| [`--agents`](#codex-opencode-and-other-agents) | Your tool reads `AGENTS.md` and `.agents/skills/` (Codex, opencode and others) |
| [No install](#no-install-read-the-kit-from-aikitsuperteamcodes) | You want the kit's guidance in any agent without adding files |
| [GitHub template](#using-as-a-github-template) | You are starting a new repository from the kit |
| [Claude Code plugin](plugin.md) | Not recommended; read that page first |

Each code block holds one command: `bash` blocks run in your terminal, `text` blocks are typed into Claude Code.

## Installer

The installer installs into the current directory, so go to your project's root first:

```bash
cd your-project
```

```bash
curl -fsSL https://aikit.superteam.codes | bash
```

It downloads the kit's latest release into a temporary directory, copies the kit in, installs the [safe-ai-skill](../README.md#security-firewall-safe-ai-skill) plugin with the `claude` CLI, and deletes the temporary copy. `aikit.superteam.codes` and `aikit.superteam.codes/install.sh` both redirect to [`install.sh` on `main`](https://raw.githubusercontent.com/solanabr/ai-kit/main/install.sh).

To read the installer before it runs, download it, read it, then run the copy you read:

```bash
curl -fsSL https://aikit.superteam.codes/install.sh -o /tmp/solana-ai-kit-install.sh
```

```bash
less /tmp/solana-ai-kit-install.sh
```

```bash
bash /tmp/solana-ai-kit-install.sh
```

Then start Claude Code in the project and finish the setup from the [README's quick start](../README.md#quick-start):

```bash
claude
```

> **Check your environment first.** When `SOLANA_AI_KIT_UPSTREAM` (or the legacy `SOLANA_CLAUDE_UPSTREAM`) is set, the installer, `/update` and `skills.sh` clone that repository instead of this one. A value you did not set yourself installs someone else's kit: check with `env | grep _UPSTREAM`.

### Install options

Pass options after `bash -s --` when piping, e.g. `curl -fsSL https://aikit.superteam.codes | bash -s -- --with jupiter,metaplex`.

| Option | Effect |
|--------|--------|
| `--with <ids>` | Install skill extensions too, e.g. `--with sendai,jupiter`; `--with all` installs every pack. See [skill-packs.md](skill-packs.md) |
| `--tier <tier>` | Start on a [firewall tier](../README.md#firewall-tiers) other than Relaxed: `off`, `medium` or `high`. Ignored with `--agents`, which installs no firewall |
| `--agents` | Install into `.agents/` with `AGENTS.md` instead of `.claude/` with `CLAUDE.md`; see [below](#codex-opencode-and-other-agents) |
| `--no-safe-ai-skill` | Leave the safe-ai-skill plugin uninstalled. The closing message prints the command to install it later |
| `/path/to/project` | Install there instead of the current directory |

### What the install adds to your repo

| Added | What it is |
|-------|------------|
| `.claude/` | Agents, commands, skills, scripts (`bin/`), the decision-record hooks, `settings.json` (permissions, hooks) and `security.json` (the firewall tier in force). safe-ai-skill writes the sandbox into `settings.local.json` |
| `CLAUDE.md` | The project instructions, copied from `CLAUDE-solana.md` |
| `.mcp.json` | The default MCP servers |
| `.env`, `.env.example`, `.env.schema` | API keys (empty until `/setup-mcp`), and a [varlock](configuration.md#secrets-with-varlock) schema that names each key without values |
| `.safe-ai-skill/policy.yaml` | safe-ai-skill's project policy |

**Files you already have:** an existing `CLAUDE.md` is saved as `CLAUDE.md.bak` and replaced, so merge your own rules back in. An existing `.mcp.json` or `.claude/settings.json` is kept as it is. In `.claude/agents`, `commands`, `skills`, `bin` and `hooks`, the kit's files overwrite files of the same name, and your other files stay.

**The kit is gitignored by default.** The installer adds `.claude/`, `.mcp.json`, `.gitmodules` and `.safe-ai-skill/` to `.gitignore` (`--agents`: `.agents/`, `.mcp.json` and `.gitmodules`), so the kit reads as infrastructure, not app code. `CLAUDE.md` and `AGENTS.md` stay tracked, because [Grok Build skips an instruction file that `.gitignore` lists](other-agents.md); `/update` takes one out of the block an older install wrote. Files git already tracks stay tracked, so a project that commits its own `.claude/` or `.gitmodules` is unaffected.

A separate local-only block is never committed: `.env` and `.env.local`, `CLAUDE.local.md` for private notes, memsearch's `.memsearch/` store, and the report pages, hand-off files and agent worktrees under `.claude/`.

**To share the config with a team**, run `/commit-claude-config`: it un-ignores the kit block and commits it with the instruction file, leaving the local-only block in place. A teammate who clones the project runs this once, so their Claude Code gets the security plugin. The first line refreshes the kit's marketplace, or registers it on a machine that has none, since a stale copy installs the version it lists:

```bash
claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git
claude plugin install safe-ai-skill@stbr --scope project
```

### Verify a release installer

Every release from v2.5.0 on attaches `install.sh` and `install.sh.sha256`, so you can check the installer is the one the release shipped. Pick a tag from the [releases page](https://github.com/solanabr/ai-kit/releases) and download both into an empty directory outside your project (replace `vX.Y.Z`):

```bash
mkdir -p /tmp/ai-kit-installer && cd /tmp/ai-kit-installer
```

```bash
curl -fsSLO https://github.com/solanabr/ai-kit/releases/download/vX.Y.Z/install.sh
```

```bash
curl -fsSLO https://github.com/solanabr/ai-kit/releases/download/vX.Y.Z/install.sh.sha256
```

Check it and, only if it matches, install into your project (give its full path, since you are not in it). On Linux without `shasum`, `sha256sum -c install.sh.sha256` reads the same file:

```bash
shasum -a 256 -c install.sh.sha256 && bash install.sh /path/to/your-project
```

- **It installs that release, not the newest one.** The attached copy differs from `install.sh` at the tag in one line, `RELEASE_REF`, set to the tag; `diff <(git show vX.Y.Z:install.sh) /tmp/ai-kit-installer/install.sh` from a clone shows it. `SOLANA_AI_KIT_BRANCH` still overrides it, and `/update` later moves the project to the latest release as usual.
- **What the checksum proves:** the file you hold is the one attached to the release, so a truncated download or an altered mirror fails. It does not protect against someone who can publish releases on the repository, and it covers the installer, not the kit it then clones over HTTPS.

## From a clone

Use this to pin a release, or to review every file the install copies. Clone the kit outside your project; to pin a release, add `--branch` with a tag from the [tags page](https://github.com/solanabr/ai-kit/tags), e.g. `--branch v2.1.0`:

```bash
git clone --depth 1 --recurse-submodules --shallow-submodules https://github.com/solanabr/ai-kit.git "$HOME/ai-kit"
```

Then run the clone's installer from your project's root. `SOLANA_AI_KIT_LOCAL_SRC` makes it copy from the clone instead of downloading:

```bash
SOLANA_AI_KIT_LOCAL_SRC="$HOME/ai-kit" bash "$HOME/ai-kit/install.sh"
```

An install from a local source skips the safe-ai-skill plugin (it treats one as a test or offline run) and prints the command instead. Run it from your project's root, or set `SOLANA_AI_KIT_SAFE_AI_SKILL=1` before the install:

```bash
claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git
claude plugin install safe-ai-skill@stbr --scope project
```

## Codex, opencode and other agents

For tools that read `AGENTS.md` and `.agents/skills/` rather than `CLAUDE.md` and `.claude/` (Codex, opencode and other Agent Skills clients), or when `.claude/` is already taken. From your project's root:

```bash
cd your-project
```

```bash
curl -fsSL https://aikit.superteam.codes | bash -s -- --agents
```

`--agents` works with every installer variant, e.g. `bash /tmp/solana-ai-kit-install.sh --agents`.

- Everything goes into `.agents/`, the instructions into `AGENTS.md`, and the installed files point at `.agents/` paths.
- `.agents/agents/`, `.agents/commands/` and `.mcp.json` keep Claude Code's format, so other tools can use them as prompts or context.
- No `settings.json`, `security.json` or firewall: nothing that reads `.agents/` would enforce them. What each harness does enforce is in [other-agents.md](other-agents.md); Codex, for one, cannot gate file reads at all.

To update an `--agents` install, from your project's root:

```bash
SOLANA_AI_KIT_BRANCH="$(bash .agents/bin/kit-ref.sh)" bash .agents/bin/update.sh
```

## No install: read the kit from aikit.superteam.codes

Use the kit's guidance in any agent (Claude Code, Codex, Grok Build, Cursor and others) without adding files to your project. [aikit.superteam.codes](https://aikit.superteam.codes) serves this repository's files, the `ext/` skill packs included, at `https://aikit.superteam.codes/<path>`. Start from these:

| What | URL |
|------|-----|
| Project instructions (what the installer writes to `CLAUDE.md` or `AGENTS.md`) | https://aikit.superteam.codes/CLAUDE-solana.md |
| Skill hub: routes each Solana task to the file to read | https://aikit.superteam.codes/.claude/skills/SKILL.md |
| Solana Foundation dev skill, the hub's default entry point | https://aikit.superteam.codes/.claude/skills/ext/solana-dev/skills/solana-dev/SKILL.md |
| Security audit pack: checklists, known vectors, report format | https://aikit.superteam.codes/.claude/skills/ext/auditor-skill/SKILL.md |
| Any agent or command, as a reference prompt | https://aikit.superteam.codes/.claude/agents/anchor-engineer.md |

Paste this into your agent at the start of a session:

```text
Use the Solana AI Kit from https://aikit.superteam.codes for this session, without installing it.
1. Fetch https://aikit.superteam.codes/CLAUDE-solana.md and follow it as project instructions. Skip its HTML comments; they are maintainer notes.
2. Fetch files verbatim (for example with curl -fsSL), not through a tool that summarizes pages.
3. The kit names files by repository path, such as .claude/skills/SKILL.md. Fetch those from https://aikit.superteam.codes/<path>, and resolve relative links against the URL of the file that contains them.
4. Before Solana work, fetch https://aikit.superteam.codes/.claude/skills/SKILL.md and read only the files it routes the task to. The site has no folder listings: for a link that ends in /, fetch SKILL.md in that folder, or README.md if there is none.
5. Commands the kit names, such as /diff-review, are not installed: fetch .claude/commands/<name>.md from the site and follow it instead.
6. Skip install steps in these files (install.sh, skills.sh add, /add-skill): every linked file is already on the site.
```

Trade-offs:

- **Not pinned.** The site serves `main`, so a file can change between sessions. Pinned copies of the kit's own files are on GitHub at a release tag, e.g. https://raw.githubusercontent.com/solanabr/ai-kit/v2.1.0/CLAUDE-solana.md. That host does not serve the `ext/` packs (they are submodules); take a pinned pack file from the pack's own repository, at the commit the kit pins.
- **A trust decision.** What the agent fetches becomes instructions it follows. Point it only at a host you trust.
- **Instructions only.** No agents or commands are registered, no hooks run (the mainnet-deploy gate among them), no MCP servers are configured and no permission or sandbox policy applies. The agent needs a web-fetch tool or network access for `curl`, and every file costs a fetch.

## Using as a GitHub template

1. Click "Use this template" on GitHub, or fork the repo.
2. Clone your new repository with its skill submodules (replace `your-name/your-project`):

   ```bash
   git clone --recurse-submodules https://github.com/your-name/your-project.git
   ```

3. Start Claude Code in the clone:

   ```bash
   cd your-project
   ```

   ```bash
   claude
   ```

4. Run `/cleanup`. It copies `CLAUDE-solana.md` to `CLAUDE.md` and removes the kit repository's scaffolding (tests, install scripts, docs):

   ```text
   /cleanup
   ```

In a monorepo, add a `CLAUDE.md` to each package with the decisions scoped to it; Claude Code loads it when working in that directory.

## Updating

Inside Claude Code:

```text
/update
```

It pulls the latest kit release and keeps your `.env`, `CLAUDE.md` and the extensions you installed. When the kit's `CLAUDE.md` differs from yours, it writes the kit's version to `CLAUDE.md.upstream` for you to merge.

The same update from your project's root (`.agents/bin/` instead of `.claude/bin/` in an `--agents` install):

```bash
SOLANA_AI_KIT_BRANCH="$(bash .claude/bin/kit-ref.sh)" bash .claude/bin/update.sh
```

Preview it without writing anything:

```bash
SOLANA_AI_KIT_BRANCH="$(bash .claude/bin/kit-ref.sh)" bash .claude/bin/update.sh --dry-run
```

- `kit-ref.sh` prints the release tag to pull (`main` while no release after v2.4.0 exists). Running `update.sh` on its own pulls `main` and says so; an install too old to have `kit-ref.sh` pulls `main` once, which brings in the `/update` that pulls releases.
- `SOLANA_AI_KIT_BRANCH` (and `SOLANA_AI_KIT_UPSTREAM` for a fork) pulls a ref of your choosing; `install.sh` honours both.

List the skill packs, then add an extension by id (`/add-skill <id>` does the same inside Claude Code):

```bash
bash .claude/bin/skills.sh list
```

```bash
bash .claude/bin/skills.sh add sendai
```

Check that every link in the skill hub resolves (in a fork of this repository, where the `ext/` packs are submodules, it also moves them to their latest upstream commits):

```bash
bash .claude/bin/resync.sh
```
