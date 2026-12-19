---
name: solana-mobile-qa
description: Test-first development and release QA for Solana mobile apps on Mobile Wallet Adapter, Seeker and the Solana dApp Store. Use to write tests before wallet or transaction code, build a test plan, run the pre-publish checklist before a dApp Store submission or update, or answer a review rejection (transaction simulation, error handling, permissions).
user-invocable: true
---

# Solana mobile QA: prove it at the level it is judged

A mobile wallet app is judged where its own tests do not run: in the wallet's approval sheet, on the screen when something fails, and by a store reviewer holding a phone. This skill is a method for saying what a result proves, and for making "nobody checked" visible. It holds no build or signing instructions.

| For | Use |
|-----|-----|
| Scaffolding, wallet-ui, connect, sign, Seeker features | The `solana-mobile` pack (`bash .claude/bin/skills.sh add solana-mobile`) |
| Building, signing and publishing the APK, the publisher account, the `dapp-store` CLI | Its `solana-mobile-publishing` skill, same pack |
| EAS Build, Update and channels | The `expo` pack (`bash .claude/bin/skills.sh add expo`) |

Checked on 2026-12-17 against all 76 pages of [docs.solanamobile.com/llms.txt](https://docs.solanamobile.com/llms.txt), the [Publisher Policy](https://solanamobile.com/publisher-policy-web) and the [MWA 2.0 spec](https://solana-mobile.github.io/mobile-wallet-adapter/spec/spec.html). No page lists the store's review codes, so every claim carries a label.

- **DOC**: a Solana Mobile page, the policy or the spec says it.
- **SEEN**: a review or a device showed it. The sample is the reviews of two apps and one Seeker, in late 2026. Re-measure before relying on it.
- **JUDGEMENT**: reasoned from the other two; no review is known to have turned on it. Weigh it against your app.

## Jobs

| Asked for | Read | Produces |
|-----------|------|----------|
| Tests before the code (`tdd`) | [references/tdd.md](references/tdd.md) | Failing tests at the lowest rung that can fail for the right reason |
| A test plan (`plan`) | [references/test-plan.md](references/test-plan.md) | Inventory, gates, a flow matrix, failure injection, exit criteria |
| A pre-publish check (`checklist`) | [references/pre-publish-checklist.md](references/pre-publish-checklist.md) | One verdict per item, each with its evidence |
| What to build so it can be proven (`practices`) | [references/best-practices.md](references/best-practices.md) | The rule, its reason, its label |
| The same checks on another stack | [references/stacks.md](references/stacks.md) | Where each check lives in Expo, bare React Native, Kotlin and web |

With no argument on a repository that has a release coming, run `checklist`, then `plan` for what it could not verify.

## The evidence ladder

Name the rung every result came from, and never report a higher one.

| Rung | What runs | Proves | Cannot prove |
|------|-----------|--------|--------------|
| 1. Unit | Your functions with hand-made inputs | The branch you wrote does what you wrote | That the input ever looks like that |
| 2. Real builder, RPC simulation | Your real transaction builder, `simulateTransaction` with `sigVerify: false` | It executes; its size and compute use | Anything the wallet decides |
| 3. Local fork | The signed transaction landed on a fork (`surfpool`, or `npx solana-mobile@latest localnet start`) | Balance changes; what a changed account does after approval | The same |
| 4. Emulator, mock wallet | The release build against Mock MWA Wallet (`device install fakewallet`) | The MWA session, your failure text, cancel and wallet-error paths | What a real wallet shows |
| 5. Device, real wallets | The exact file to be submitted, on a Seeker with Seed Vault Wallet, then the other wallets your users have | What the reviewer sees | Nothing below stands in for it |

A wallet's simulation warning, trust toggle or block is decided inside the wallet, with its own simulation, its own added instructions and its own domain list. A clean rung 2 or 3 says nothing about it. Phantom says so: "a successful RPC simulation does not guarantee that the warning disappears."

## Rules that keep a result honest

1. **Negative control.** A test is evidence of a fix only after it was seen failing on the build that had the defect.
2. **No vacuous pass.** A matrix that ran zero cases, a skipped simulation or an assertion with nothing to compare must fail. Assert the count.
3. **Retry transport only.** Retry a 429 or a dropped socket, never a message that could be the program's own refusal.
4. **The oracle is the requirement, not the hypothesis.** "The no-op instruction is gone" tests a theory. "The sheet shows no warning, ten runs of ten" tests the requirement. Keep the first as a regression guard only.
5. **Cover what the judge can reach,** not what failed last time (SEEN: one app drew one review code, then a different one, then two).
6. **A device result is a record:** a screenshot with the build number, the wallet and its version, and the time.
7. **Signing stays with a person.** An agent simulates and reads; a person taps Approve.

## Verdicts

| Verdict | Means |
|---------|-------|
| `PASS` | Evidence from the rung the item needs |
| `FAIL` | Evidence that it is wrong |
| `AT RISK` | Source or a lower rung shows a likely problem, or the item rests on JUDGEMENT; no proof either way at the rung that decides |
| `CANNOT TELL` | Nobody ran it at the rung it needs |
| `N/A` | The app has no such flow; say which fact makes it so |

Give each verdict its evidence: a path and line, a command and its output, a URL and its status. A source-only pass (no built file, no device) may give `FAIL` and `AT RISK` from what the code shows, and `PASS` only for items the source alone decides; every artifact and device item is `CANNOT TELL`. Close with the failures ranked by how likely each is to be noticed, then the list nobody has checked.

## Facts worth knowing before testing

- A blockhash lives 150 blocks. At the slot rate measured on mainnet on 2026-12-18 (about 4.6 a second) that is about 32 seconds, shorter than a person may take to read an approval sheet. Measure the rate; do not assume a minute (SEEN).
- A dropped session after sign-and-send is not a failure: the wallet may already have sent it. Never retry automatically (DOC).
- `solana:signTransactions` is deprecated in MWA 2.0 and optional for wallets; `signAndSendTransactions` and `signMessages` are mandatory (DOC).
- A wallet may append its own instructions before signing, and they count against the 1,232-byte limit of legacy and v0 transactions (SEEN: about 210 bytes on one Seed Vault Wallet version). Seeker MR10 raised Seed Vault's limit to 4,096 bytes for v1 transactions only (DOC).
- A wallet's idle timeout differs by wallet and version: two measurements on one device gave about 36 and about 95 seconds (SEEN). Measure yours.
