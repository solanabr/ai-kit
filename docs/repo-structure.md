# Repository structure and workflow

What is in the kit repository, which parts reach an installed project, and how a change gets in.

## Repository layout

```
.
├── CLAUDE.md                    # Maintainer instructions for working on the kit itself
├── CLAUDE-solana.md             # The project instructions installs copy to CLAUDE.md
├── README.md                    # Install and orientation
├── QUICK-START.md               # Two-minute setup and usage examples
├── FIREWALL-SPEC.md             # The verified spec behind the firewall tiers
├── docs/                        # Full spec (this directory); never copied into a project
├── install.sh                   # The installer
├── validate.sh                  # Config integrity checks
├── tests/                       # Test suite (tests/run_all.sh)
├── plugin/                      # The Claude Code plugin: mostly symlinks into .claude/
├── .claude-plugin/              # The stbr marketplace: the kit plugin and safe-ai-skill, pinned
├── .mcp.json                    # Default MCP servers
├── .env.example, .env.schema    # API key names; the varlock schema
├── .safe-ai-skill/policy.yaml   # safe-ai-skill project policy
├── .github/
│   ├── workflows/               # ci, claude-code-review, claude (@claude mentions), install-live (nightly),
│   │                            # release-installer, submodule-review, sync-skill-pins
│   ├── scripts/                 # Helpers those workflows run
│   ├── templates/claude-code.yml  # Claude Code action to copy into a project
│   ├── assets/                  # README images
│   ├── dependabot.yml           # Weekly grouped PR bumping the ext/ skill pins
│   └── CODEOWNERS               # Maintainers whose review every change to main needs
└── .claude/
    ├── VERSION, CHANGELOG.md
    ├── agents/                  # 15 specialized agents
    ├── commands/                # 54 workflow commands
    ├── bin/                     # update.sh, kit-ref.sh, skills.sh, firewall.sh, decisions.sh,
    │                            # report-page.sh, resync.sh and their helpers
    ├── hooks/                   # The decision-record hooks and their shared readers
    ├── skills/
    │   ├── SKILL.md                 # Skill hub: routes each task to the files to read
    │   ├── ext/                     # Skill packs, one git submodule each (see docs/skill-packs.md)
    │   ├── skill-registry.json      # Pack tiers and pins, plus the opt-in add-on catalog
    │   ├── skill-packs/             # Local skill: maps kinds of work to packs
    │   ├── solana-mobile-qa/        # Local skill: mobile TDD, test plan, dApp Store checklist
    │   ├── token-extensions/        # Local skill: Token-2022 extensions
    │   └── *.md                     # Local references: deployment, monitoring, keeper ops,
    │                                # lookup tables, async backends, C#/Unity conventions
    ├── security.json            # The firewall tier in force, and the rules it enforced
    └── settings.json            # Sandbox, permissions, hooks, stbr marketplace, safe-ai-skill
```

**What reaches a project.** The installer copies `.claude/agents`, `skills`, `commands`, `bin` and `hooks`, plus `VERSION`, `settings.json`, `security.json`, `.mcp.json`, `.safe-ai-skill/policy.yaml` (Claude Code installs only), `.env.example`, `.env.schema` (only when absent) and `CLAUDE-solana.md` as `CLAUDE.md`. Skill packs arrive as plain copies, core ones plus any extensions you chose. Everything else (`docs/`, `tests/`, `install.sh`, `validate.sh`, the workflows) stays here. The [decision record](decisions.md) is in no tree: it lives under each clone's git directory.

## Scripts

| Script | Purpose |
|--------|---------|
| `install.sh` | The installer: `--agents` for other tools, `--with <ids>` for extensions, `--tier` for the firewall ([install.md](install.md#install-options)) |
| `validate.sh` | Checks config integrity: agents, commands, skills, settings, pins and versioning |
| `tests/run_all.sh` | Runs the test suite, one suite per CPU at a time (`-j N` or `SAK_TEST_JOBS=N` to change it, `-j 1` for serial) |

## GitHub Action for your project

`.github/templates/claude-code.yml` lets your team iterate with Claude on pull requests:

1. Add `ANTHROPIC_API_KEY` to your repository secrets.
2. Copy `.github/templates/claude-code.yml` to `.github/workflows/claude-code.yml` in your project.
3. Mention `@claude` in a PR comment; it answers using this configuration.

## Branch workflow

All new work starts on a feature branch named `<type>/<scope>-<description>-<DD-MM-YYYY>`:

```bash
git checkout -b feat/program-vault-15-01-2026
```

`/quick-commit` creates the branch and commits for you.

## Before merging

Run `/diff-review`, or read the diff against main yourself:

```bash
git diff main...HEAD
```

Remove excessive comments, needless try/catch blocks, verbose errors and redundant validation. Keep real security checks, non-obvious explanations and error handling that matches the codebase. Then `/pr-description` writes the PR title and body from the diff and the tests you ran.
