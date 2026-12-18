# Writing the test plan

A plan for one release of one app. Fill every section from the repository and the built file; write `unknown` where you could not find out, and list those at the end. Labels, rungs and verdicts are defined in [SKILL.md](../SKILL.md); item ids are from [pre-publish-checklist.md](pre-publish-checklist.md).

## 1. Header

The file's SHA-256, version fields, commit, the server version it talks to, and anything that can change its behaviour after the build (an update channel, remote config, feature flags), with how each is frozen. With no built file yet, say so: the plan is then for source, and its device rows wait.

## 2. Inventory

List before you test, from the code and not from memory.

- **Actions.** Every user action, and whether it opens the wallet. Find the wallet calls by searching for `authorize`, `reauthorize`, `deauthorize`, `connect`, `signIn`, `signAndSendTransactions`, `signTransactions`, `signMessages` and `transact(`, then follow each to its screen. A call no screen reaches is dead code: list it apart.
- **Flow kinds**, from the table in [tdd.md](tdd.md): connect, sign a message, wallet-paid transaction, second signer, several steps.
- **Shapes.** For each transaction flow, each distinct instruction list the builder can produce and the state that selects it (first use or not, an account present or not, an optional leg). A flow with one shape has one row.
- **Who signs and who pays**, per shape. Most apps have one answer: the wallet. List the others.
- **Wallets** the users have: Seed Vault Wallet, then others, and any embedded wallet.
- **Failure text sources.** Every place that turns an error into words on screen, and every wallet call with no such place.
- **External dependencies.** RPC, servers, storage and protocol APIs, with the limit of each.

## 3. Gates

Run in order. A failed gate stops the release; later gates still run so the report is complete. A gate with nothing to examine is `N/A` with the fact that makes it so.

| Gate | Question | Rung | Passes when |
|------|----------|------|-------------|
| A. Cause | For a fix: is the cause of the defect known? | The rung where it was seen | The defect reproduces on the old build, and a change of one variable removes it on every run. `N/A` for a first release |
| B. Shapes | Does every reachable shape build, fit, simulate and land? | 2, 3 | Every inventory shape simulated with the wallet's additions included and landed on a fork; case count asserted. `N/A` with no transactions |
| C. Device | What does the wallet show? | 5 | Section E of the checklist, every flow, each wallet |
| D. Failures | What does the user read when it breaks? | 1, 4, 5 | The mapper's corpus property holds, and section F passes on the device |
| E. Abuse | Can a stranger spend the publisher's money or break the flow for others? | 2, 3 | Every endpoint that signs, pays or rate-limits on the user's behalf has a per-caller and a global limit a script cannot exhaust, and signs only the shapes the app builds. `N/A` when no server signs or pays |
| F. Store | Is the submission itself right? | The file | Sections A to D and G to I of the checklist |
| G. Blind run | Does a fresh person get through? | 5 | Someone who did not build it installs the file on a reset device and completes every flow from the listing's description alone |

Gate A exists because a fix aimed at the wrong cause passes every test its author writes. If the cause cannot be isolated, ship the variant that was measured clean, not the one that was reasoned about.

## 4. Flow matrix

One row per action and shape, one column per wallet. Each cell holds runs, passes and the screenshot path; an empty cell is `CANNOT TELL`. Leave the size columns blank for rows with no transaction. Add input rows (smallest, typical, largest) only for flows where the input changes the transaction.

```
action / shape              | kind          | bytes | +wallet | Seed Vault | wallet 2
connect and sign in         | connect       |   -   |    -    |   10/10    |   3/3
sign ownership proof        | message       |   -   |    -    |
mint, new collection        | second signer |  ...  |   ...   |
transfer, recipient is new  | wallet-paid   |  ...  |   ...   |
```

## 5. Failure injection

Rows are the checklist's F items. Measure the two timers first: how long a blockhash lives now, and how long this wallet waits before it gives up.

| Failure | How to cause it | Expect |
|---------|-----------------|--------|
| Decline (F1) | Cancel in the wallet | Plain line, nothing happened |
| Wallet timeout (F2) | Leave the sheet untouched past the wallet's own timeout | Its own line, retry offered |
| Wallet error | Mock MWA Wallet's simulated connection or signing error | Plain line |
| Session dropped (F3) | Force-stop the wallet app while the sheet is open | "May have gone through, checking"; no automatic retry |
| App interrupted (F4) | Home during signing; rotate; kill the app from recents; return | A known state, no stuck spinner |
| Offline before (F5) | Aeroplane mode, then tap | Plain line, nothing happened |
| Offline after approval (F5) | Aeroplane mode as you approve | Pending, then resolved on reconnect |
| Blockhash expired (F6) | Approve after the blockhash's life has passed but before the wallet's timeout | One clear outcome; a rebuilt request is explained |
| Dependency down (F7) | Point the build at a dead endpoint, or block the host; one row per dependency | Plain line; no HTTP status |
| Rate limited (F7) | Stub a 429 at the seam | Plain line, retry later |
| App's refusal (F8) | An input the flow does not allow | The reason, with the limit |
| No fee balance (F9) | A wallet with no SOL | The reason and what to do |
| Landed, not confirmed (F10) | Cut the network after approval until past the confirmation wait | Found on reconnect; not reported as failed |
| Sent twice (F11) | Tap twice fast; resend the signed transaction | One effect |
| Step two fails (F12) | Decline after an earlier step finished | Says what is done and what is left |
| No wallet | Emulator with no MWA wallet | Plain line with a way forward |

## 6. Evidence

Per run: build number, device and OS build, wallet name and version, time, screenshot or log path, and the signature when one exists. Keep it where a reboot cannot clear it. A result without this is a claim, reported as `CANNOT TELL`.

## 7. Exit criteria

- Every gate passes or is `N/A`, or each failure is listed with the person who accepted it.
- No device cell is empty for an action the listing shows.
- The negative control was run for every fix.
- The submitted file's hash equals the tested file's.
- Nothing in the header changed since testing.

## 8. Who does what

An agent can do the inventory, gates B and E, the rung 1 part of D, gate F on a built file, and write the device scripts. A person with the phone runs gates A (when the defect was on a device), C, the device part of D, and G, and taps every approval.

## 9. Unknowns

End with what was not checked and why. A short honest list is worth more than a clean report.
