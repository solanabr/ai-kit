# Practices that make a mobile wallet app provable

Labels are defined in [SKILL.md](../SKILL.md); the checklist item that verifies each rule is in brackets, from [pre-publish-checklist.md](pre-publish-checklist.md). This file holds only what testing and review taught. How to wire the wallet, Seeker features and the release pipeline is in the `solana-mobile` pack (`bash .claude/bin/skills.sh add solana-mobile`), which stays current with the packages.

## Structure

- **Keep the request builder pure.** Inputs, fetched state and a blockhash in; a transaction or message out. A builder that fetches its own blockhash or takes a UI type cannot be tested below a device (JUDGEMENT).
- **One failure mapper, every screen.** All failure text comes from one function returning a line from a fixed, translated catalogue; unknown input gets the generic line. Log the raw error and never render it (SEEN) [F2]. Not behind "details" either (JUDGEMENT) [F].
- **Put the wallet behind a port** with a fake, so decline, timeout and a dropped session are unit cases, and iOS, web and Android share the code above it (JUDGEMENT).
- **Every wallet call has a visible failure path.** Showing nothing is a failure the user cannot report (JUDGEMENT) [F13].

## What the wallet sees

- **Prefer sign-and-send with the wallet as fee payer.** It is the mandatory MWA method. Sign-only is deprecated in the spec, and Phantom's guidance for its own warning is to "limit the transaction to one signer" and stay clear of the size limit (DOC for both; that another wallet behaves the same is something to measure) [E8].
- **When a flow needs a second signer** (a mint keypair, a co-signing server, a fee relay), follow the wallet's own guidance on signing order (Phantom: the wallet signs first), give that flow its own device case, and never switch paths by opening a second sheet (JUDGEMENT) [E5].
- **Budget bytes for the wallet.** Keep a named reserve under the size limit, measured on the wallet you ship for, and reach for lookup tables before it runs out (SEEN) [E6].
- **Send nothing the chain does not need.** A create for an existing account or a zero transfer costs bytes and gives a wallet's simulation one more thing to disagree with (JUDGEMENT).
- **Outlive the sheet.** A person can read an approval sheet for longer than a blockhash lives. Decide what happens then: rebuild and say so, or tell the user it expired. A silent second prompt reads as a bug (SEEN) [E11].
- **Use a domain you own for the identity,** with asset links for the store key (DOC) [D3, D4].

## What the user reads

- **Say what happened to the request,** and say "may have" when you cannot know. A wrong "nothing was sent" is worse than an honest "checking" (JUDGEMENT).
- **Two screens, one answer.** The same failure must read the same wherever it surfaces; two mappers drift (SEEN: one app said "not sent" on one screen and "can't tell" on another for the same error).
- **Name the timeout** and offer a retry; it is the failure a reviewer finds by waiting (SEEN) [F2].
- **A dropped session is not a failure.** Do not retry; look for the effect until the blockhash expires (DOC) [F3, F10].
- **In a several-step flow, say which steps are done** and what the user is left holding, for example an upload that cannot be undone (JUDGEMENT) [F12].

## Releasing

- **Test the file, not the config.** Permissions, version fields and the signer are read from the built file, because libraries change the manifest at merge time (SEEN) [A9].
- **Submit what you tested.** Build once, test that file on a device, upload that file, record its hash (JUDGEMENT).
- **Freeze during review.** No over-the-air update, remote flag or transaction-affecting server change reaches the store build until the verdict (JUDGEMENT) [I1, I2].
- **Write reviewer notes:** how to get test funds, which flows exist, anything gated by region or balance (JUDGEMENT) [I3].
- **After a rejection, widen before resubmitting.** Fix the cited defect, then run the whole checklist: the next review looks further (SEEN).

## Tools for the lower rungs

All from `npx solana-mobile@latest` (DOC).

| Need | Tool |
|------|------|
| A wallet on an emulator | `device install fakewallet` (Mock MWA Wallet; needs a secure lock screen) |
| Exercise a wallet with no app | `playground` |
| A validator the device can reach | `localnet start` (`--engine surfpool` or `test-validator`) |
| Quiet a device for automation | `device tune` |
| Install the release file | `device install ./app-release.apk` |
