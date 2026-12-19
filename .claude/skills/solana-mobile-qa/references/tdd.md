# Test-first for a Solana mobile app

Labels, rungs and verdicts are defined in [SKILL.md](../SKILL.md). Code samples are TypeScript; [stacks.md](stacks.md) says where each seam lives on other stacks.

Most of what gets a wallet app rejected lives where unit tests do not reach. Test-first still pays on two conditions: build the seams that let the risky logic run without a phone, and write each test at the lowest rung where it can fail for the right reason.

## The loop

1. State the requirement as the user or the reviewer sees it ("a timed-out wallet shows one plain line and says what happened to the request").
2. Pick the rung. Behaviour your code decides: rung 1 or 2. Behaviour the wallet decides: a scripted device case at rung 5, and what you write at rung 1 or 2 is only a guard on your side of it.
3. Write the test and watch it fail for the reason you expect. For a fix, the failing run is on the defective build.
4. Make it pass with the smallest change.
5. Add the case to the device script when any part of it is wallet-decided.

## Seams to build first

| Seam | Shape | Why |
|------|-------|-----|
| Request builder | A pure function: inputs and fetched state in, a compiled transaction or a message payload out. No wallet and no network inside; the blockhash is an argument | Size, signers and contents become assertable at rung 1, and the same function feeds rung 2 |
| Failure mapper | One pure function used by every screen: any thrown value plus the step it happened in, out comes a line from a fixed catalogue and an `outcome` | The only way to prove no raw text reaches the user |
| Wallet port | An interface over the wallet calls the app makes, with a fake that can decline, time out, drop the session and succeed | Every wallet failure becomes a unit case |
| Confirmation | A function from a signature or an expected effect, plus a blockhash lifetime, to confirmed, failed or unknown | "The wallet sent it but we stopped waiting" becomes testable |
| Authorization store | An interface with get, set and clear | Swappable for encrypted storage, and round-trip testable |

`outcome` says what the user's action did, in the app's own terms: `nothing`, `unknown` or `done`, plus `partial` with the step reached for a flow of several steps (an upload, then a signature). A sign-message flow never sends, so its outcomes are `nothing` and `done`.

## Flow kinds

Decide which the app has; the areas below say which apply.

| Kind | Example | Second signer | Moves value |
|------|---------|---------------|-------------|
| Connect or sign in | Authorize, Sign in with Solana | No | No |
| Sign a message | Proof of ownership, an off-chain order | No | No |
| Wallet-paid transaction | A transfer, a memo, a swap | No | Maybe |
| Transaction with a second signer | An NFT mint keypair, a server co-signer, a fee relay | Yes | Maybe |
| Several steps | Upload then mint, approve then deposit | Maybe | Maybe |

## Tests to write, by area

### 1. Failure text (all kinds; SEEN as review code TXN-004)

Rung 1, with the real mapper.

- **Table test.** One row per failure you can name: declined, wallet timed out, session closed, no wallet installed, blockhash expired, RPC rate limit, simulation failed, program error, already processed, and each step of a several-step flow failing. Assert the exact line.
- **Corpus property.** Feed raw shapes: the platform's exception strings, JSON-RPC error bodies, HTTP status lines, hex codes, an empty string, a 2,000-character blob, non-error throwables. Every output is a member of the catalogue, in every locale. Membership is the oracle; a pattern for "looks raw" lets new shapes through.
- **Truth of the outcome.** Split the corpus by the step it happened in. A line may say nothing happened only when the failure came before the request left the app. A pattern like `/closed|cancel/` matching a dropped connection is how a false "nothing was sent" ships.
- **No bypass, and no silence.** A source scan that fails when a screen renders an error's own text without the mapper, and one that fails when a wallet call has no failure path at all. An app that shows nothing on error passes the first scan.

```ts
it.each(corpus)('maps %j to a catalogue line', (raw) => {
  for (const locale of locales) expect(catalogue[locale]).toContain(mapFailure(raw, 'send', locale).line)
})
it('never claims nothing happened once the wallet had the request', () => {
  for (const raw of afterHandoff) expect(mapFailure(raw, 'send', 'en').outcome).not.toBe('nothing')
})
```

### 2. Request shape (transactions; SEEN as review code TXN-001)

Rung 1 with the real builder and fixture state; the same cases again at rung 2.

- **Size budget.** Serialized size is at most the limit minus a reserve for what the wallet appends. Make the reserve a named constant, measured on the wallet you ship for.
- **Signers.** On the sign-and-send path the wallet is the fee payer, and the only signer unless the flow needs another (DOC, the kit template: "The wallet's sending signer must be the only signer in the transaction"). Each flow with a second signer names it, gets its own test and its own device case.
- **No dead instructions.** No create for an account that exists, no zero-amount transfer, no duplicate compute-budget instruction. Each also has a fixture where the instruction is needed.
- **What is shown is what is built** (flows that move value): amount, recipient and fee on the screen equal the instructions, at the smallest, a typical and the largest input.
- **Message payloads** (sign a message): the bytes signed are the bytes shown, carry a domain and a nonce where replay matters, and the returned signature is verified before it is trusted.

### 3. Simulation against the real chain (transactions)

Rung 2, a separate suite outside the default run.

- Build with the production builder for every flow and state a user can reach, then `simulateTransaction` with `sigVerify: false` and `replaceRecentBlockhash: true`.
- Assert `err === null`, compute units with headroom, and the effect the flow exists for: token balance deltas, a created account, a log line. A flow with no effect to assert is a vacuous test; find one or say rung 2 does not cover it.
- Assert the number of cases run. Retry transport errors only.
- Add the wallet's measured additions to a copy and assert it still fits and still simulates.

### 4. Landing on a fork (transactions)

Rung 3. Sign with a throwaway key on `surfpool` or the CLI's localnet and land it. Add what simulation hides: an account closed between build and send, a changed balance, an expired blockhash. Assert the chain result and the mapper's line for it.

### 5. The wallet session (all kinds)

Rung 1 with the fake port; rung 4 with Mock MWA Wallet, which can "simulate connection or signing errors" (DOC).

- Decline, timeout and no-wallet each produce one line and leave the app usable.
- A session closed after sign-and-send does not retry, and reconciles by looking for the effect until the blockhash expires (DOC).
- A request left on the sheet longer than a blockhash lives is rebuilt, not re-prompted with the stale one.
- One user action opens the wallet once (JUDGEMENT).
- The app survives being backgrounded, rotated or killed while the sheet is open, and resumes in a known state (JUDGEMENT).

### 6. Authorization and sign-in

- Store round trip: set then get returns usable accounts after a restart.
- Disconnect deauthorizes with the wallet and clears the store (DOC).
- The newest `auth_token` replaces the stored one after every authorize (DOC).
- Server-side Sign in with Solana: an unknown, expired or reused nonce is refused; a payload for another domain is refused; a result with no `sign_in_result` is refused before the nonce is consumed (DOC).

### 7. Seeker gating (when used)

- A device-model check never gates anything of value: it "can be spoofed" (DOC).
- Seeker Genesis Token checks run on the server, consider every mint a wallet holds, and record the mint on a claim (DOC).
- A `.skr` name is shown next to the address and never treated as identity (DOC).

### 8. Build and config

- Rung 1, reading source: the wallet identity has a `name`, an `https` `uri`, and an `icon` that is a relative path or a `data:` URI (DOC); the store build targets mainnet; no API key or secret is compiled into the app.
- Reading the built file, in CI after the build: the merged manifest's permissions equal an allow-list with a reason each (SEEN as review code PER-001); the version fields exceed the last submission's; the file is not debuggable.
- `/.well-known/assetlinks.json` on the identity domain lists the package and the store signing key (DOC, spec).

## What cannot be written first

The approval sheet's contents, the wallet's warnings, the store listing and the review. For each, write the device case before the code: the steps, what a pass looks like, and the screenshot that will prove it. See [test-plan.md](test-plan.md).
