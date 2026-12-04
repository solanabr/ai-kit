# How the kit is designed

Why the always-on context is small, how the rest arrives on demand, and the stack the kit assumes.

## Load little, route the rest

Every session and every subagent pays for what loads up front, so the kit keeps that small and fetches the rest when a task needs it:

- **Up front:** a short `CLAUDE.md` (the house rules and workflow a strong model would not infer), the one-line descriptions of agents, commands and top-level skills, and, in a repository that keeps a [decision record](decisions.md), the short list of decisions in force.
- **On demand:** agent, command and skill bodies, which load only when used.
- **Routed:** [`.claude/skills/SKILL.md`](../.claude/skills/SKILL.md) is a hub that sends each task to the specific files it needs in the [skill packs](skill-packs.md), pinned from the ecosystem's own repositories (Solana Foundation, Colosseum, Solana Mobile, SendAI and others).
- **Delegated:** the main session plans and hands work to specialized agents, each of which loads only its own context.

The kit favours one `CLAUDE.md` for the whole project, which suits monorepos; add a `CLAUDE.md` per package for decisions scoped to it, and Claude Code loads it when working there. Agents record what they learn: patterns and corrections in `CLAUDE.md`, scratch notes in `CLAUDE.local.md` (gitignored).

## Keeping tokens down

- `CLAUDE.md` is delivered as a user message, not the system prompt, so shorter means better adherence.
- Skills load progressively, and agents reference skills instead of repeating them.
- No always-loaded rules: Claude Code reads only `paths:` from a rule file and loads any other rule every session, so the kit ships none, and `validate.sh` fails on an unscoped one.
- Agent and command descriptions are listed every session, so each stays one or two sentences.
- Decision frameworks live in agents, not in the global context.
- Your decisions reach agents by hook rather than through `CLAUDE.md`: only a repository with a record pays for the list (about 1.5K tokens), and an agent gets it again only when it changes.

## The stack (2026)

| Layer | Stack |
|-------|-------|
| Programs | Anchor 1.0+, Pinocchio, Rust 1.82+ |
| Token Extensions | Token-2022 (transfer hooks, confidential transfers, metadata) |
| Testing | Mollusk, LiteSVM, Surfpool, Trident |
| Frontend | @solana/kit, Next.js 15, React 19 |
| Mobile | React Native, Expo, Mobile Wallet Adapter |
| Backend | Axum 0.8+, Tokio 1.40+, sqlx |
| Unity Games | Solana.Unity-SDK, .NET 9, C# 13 |
| PlaySolana | PSG1 console, PlayDex, SvalGuard |
| DeFi | Jupiter, Kamino, Raydium, Orca, Meteora |
| Infrastructure | Cloudflare Workers, GitHub Actions, Docker |
