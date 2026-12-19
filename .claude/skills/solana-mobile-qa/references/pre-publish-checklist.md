# Pre-publish checklist for the Solana dApp Store

Labels, rungs and verdicts are defined in [SKILL.md](../SKILL.md). The item ids are this checklist's own; the store's review codes are in the last section. How to build, sign and publish is the `solana-mobile-publishing` skill's subject (`bash .claude/bin/skills.sh add solana-mobile`); this list only verifies the result. Where a "how" names a tool, [stacks.md](stacks.md) gives the equivalent on other stacks.

Run it against the exact file to be uploaded and record its SHA-256, version fields and commit at the top. With no built file, it is a source-only pass: sections A and E to F are `CANNOT TELL`, and the report says so in its first line.

**When an item is `N/A`:** the app has no flow of that kind. Items marked *(value)* apply only when the flow moves tokens or SOL; *(server)* only when a server builds, co-signs or pays for a transaction; *(update)* only when a release already exists; *(Play)* only when the app is also on Google Play.

## A. The file

| Id | Check | How | Label |
|----|-------|-----|-------|
| A1 | It is an APK, not an AAB | The file's type; the store build profile or Gradle task | DOC |
| A2 | Signed with the release key and not debuggable | `apksigner verify --print-certs`; `aapt2 dump badging` shows no `application-debuggable` | DOC |
| A3 | Any native libraries include `arm64-v8a` | `aapt2 dump badging` `native-code` line; a file with no `lib/` directory passes | DOC |
| A4 | At most 2 GB | Size | DOC |
| A5 | *(Play)* The signing key is not the Google Play key | Compare certificate fingerprints | DOC |
| A6 | *(update)* Same key and package name as the last dApp Store release | Compare with the last submitted file | DOC |
| A7 | *(update)* `versionCode` and `versionName` both raised | `aapt2 dump badging` against the last submission | DOC |
| A8 | No signing key, keystore password or publisher keypair is in the repository or its history | `git log --all` for keystore and credential file names; the ignore rules | DOC |
| A9 | The merged manifest declares only permissions the app uses | `aapt2 dump permissions` against an allow-list with a reason each | SEEN |
| A10 | The release build is the one tested: minified as shipped, no debug-only screens, no cleartext traffic, no devnet or staging endpoint | Read the release config; open the file on a device | JUDGEMENT |
| A11 | No API key or secret is readable in the file | `strings` or unzip and search for the keys the source uses | JUDGEMENT |
| A12 | The wallet token is excluded from device backup | Manifest `allowBackup` and backup rules | JUDGEMENT |

## B. Publisher account and listing

Mostly visible only in the portal: ask whoever submits, and mark the rest `CANNOT TELL`.

| Id | Check | Label |
|----|-------|-------|
| B1 | KYC or KYB approved | DOC |
| B2 | The publisher wallet is dedicated, recoverable, and holds what the portal asks for | DOC |
| B3 | The portal's package name equals the file's application id exactly | DOC |
| B4 | The publisher website is public, over HTTPS, and about the app or its maker | DOC |
| B5 | Terms and privacy policy each on their own public HTTPS page, no login wall | DOC |
| B6 | Support and contact emails set and read | DOC |
| B7 | Icon 512×512, no transparency | DOC |
| B8 | Banner 1200×600 | DOC |
| B9 | Name at most 25 characters; short description at most 50 | DOC |
| B10 | 4 to 8 previews of the same dimensions; images up to 3 MB, MP4 up to 30 MB | DOC |
| B11 | The long description says what the app does; What's New is written for this release | DOC |
| B12 | Screenshots show the build being submitted | JUDGEMENT |

## C. Policy

From the [Publisher Policy](https://solanamobile.com/publisher-policy-web), all DOC. Verify each by reading the privacy page, the app's settings and the code path named.

| Id | Check | Look at |
|----|-------|---------|
| C1 | The privacy policy discloses what is collected, used and shared | The policy page against the SDKs in the build |
| C2 | Users can delete their account and data | An in-app control or a public page the app links to |
| C3 | Nothing collected from minors without a guardian's consent | Sign-up flow |
| C4 | Regulated data is minimised, encrypted and not sold | What the app stores and sends |
| C5 | *(value)* An app offering a regulated financial service can produce the documentation the law requires | Ask the publisher |
| C6 | Any WebView loads only trusted URLs; other hosts open the system browser | WebView navigation handlers |
| C7 | Nothing installs without consent; purpose and affiliation are stated truthfully | Listing and first run |
| C8 | With user-generated content: terms, in-app reporting, moderation, blocking | The content screens |
| C9 | Content a user publishes permanently (on-chain, IPFS) is called permanent before they confirm | The publish flow |

## D. Wallet identity and connection

| Id | Check | How | Label |
|----|-------|-----|-------|
| D1 | The identity has a `name` and an absolute `https` `uri` | The identity object passed to the wallet | DOC |
| D2 | `icon` is relative to `uri` or a `data:` URI, and resolves | Fetch it | DOC |
| D3 | `<uri host>/.well-known/assetlinks.json` lists the package and the store signing certificate | Fetch it; compare with A2 | DOC (spec) |
| D4 | The identity domain belongs to the publisher: not a shared free-host subdomain (SEEN: one was blocked as a scam site), not someone else's site | Read the `uri` | SEEN / JUDGEMENT |
| D5 | The store build authorizes on mainnet | The chain or cluster value in the release config | DOC |
| D6 | The wallet token is in encrypted storage | Where the app writes it | DOC |
| D7 | Disconnect deauthorizes with the wallet and clears the store | Read the handler; device | DOC |
| D8 | A returning user reconnects without a new prompt | Device | DOC |
| D9 | Connect and sign-in are one user action; nothing opens the wallet on launch, from a lifecycle callback or a timer | Read the call sites | DOC |
| D10 | Sign in with Solana payloads come from the server with a single-use nonce and are verified there | Read the server | DOC |
| D11 | No wallet installed gives a plain line with a way forward | Emulator with no wallet | JUDGEMENT |
| D12 | A wallet returning several accounts is handled on purpose | Read where the result is used | JUDGEMENT |

## E. Signing on the device

Rung 5 only: the submitted file, a Seeker, Seed Vault Wallet, then the other wallets users have. A screenshot per flow and wallet.

| Id | Check | Label |
|----|-------|-------|
| E1 | Every action that opens the wallet is listed, and each was run | JUDGEMENT |
| E2 | The approval sheet shows what the action does, with no simulation warning and no trust toggle, on every run | SEEN |
| E3 | Approve is enabled without an override | SEEN |
| E4 | No "scam site" or domain block | SEEN |
| E5 | One user action opens the wallet once | JUDGEMENT |
| E6 | The transaction leaves room for the wallet's added instructions, measured on this wallet version | SEEN |
| E7 | *(value)* Each fee path, the smallest, a typical and the largest amount were run, and what landed equals what was shown | JUDGEMENT |
| E8 | Sign-and-send is used unless the flow needs the signed transaction back; any use of the deprecated sign-only method is a recorded decision | DOC (spec) |
| E9 | After approval the app shows pending, then the result, and its state updates without a restart | DOC |
| E10 | A new user with an empty wallet can finish the first action, or is told exactly what is missing | JUDGEMENT |
| E11 | A sheet left open past the blockhash's life leads to one clear outcome, not a second prompt with no explanation | SEEN |
| E12 | A signed message's text on the sheet is what the app said it would sign | JUDGEMENT |

Ten runs per flow on the main wallet is this skill's threshold for "every run" (JUDGEMENT); say the count you used.

## F. Failures on the device

Induce each one (methods in [test-plan.md](test-plan.md)). Every row needs: one plain line in the user's language, no exception text, no JSON, no codes, a true statement of what happened to the request, and a way to retry. Raw text on screen is SEEN as a rejection (F2). Raw text one tap away behind a "details" control, and the other rows, are JUDGEMENT about where the same defect shows: report those as `AT RISK`.

| Id | Failure |
|----|---------|
| F1 | The user declines in the wallet |
| F2 | The sheet is left idle until the wallet times out |
| F3 | The wallet app is killed or the session drops mid-request |
| F4 | The app is backgrounded, rotated or killed during signing, then resumed |
| F5 | Network off before the request, and off just after approval |
| F6 | The blockhash expires before approval |
| F7 | The RPC, or any server the flow calls, returns an error or a rate limit |
| F8 | The app's own refusal: an input outside what the flow allows |
| F9 | Not enough SOL for the fee or the rent |
| F10 | The transaction landed but confirmation timed out |
| F11 | The same request submitted twice |
| F12 | A several-step flow fails after an earlier step succeeded |
| F13 | Any failure at all produces a visible line (no silent failure) |

## G. Web apps and WebView shells

`N/A` for a native app.

| Id | Check | Label |
|----|-------|-------|
| G1 | Built with `npx solana-mobile@latest webshell`, not a Trusted Web Activity | DOC |
| G2 | `@solana-mobile/wallet-standard-mobile` is 0.5.1 or later (0.5.0 for a plain mobile web app) | DOC |
| G3 | `registerMwa` runs in the browser only | DOC |
| G4 | `@solana/wallet-adapter-react` is 0.15.36 or later, and MWA is registered explicitly | DOC |
| G5 | The connect button calls `connect()` directly when MWA is selected | DOC |
| G6 | The MWA option is labelled "Use Installed Wallet" | DOC |
| G7 | Tested in Chrome on Android; other browsers and iOS get a clear message | DOC |

## H. Seeker features

`N/A` when unused.

| Id | Check | Label |
|----|-------|-------|
| H1 | Nothing of value is gated on the device model string | DOC |
| H2 | Genesis Token checks run on the server after wallet ownership is proven | DOC |
| H3 | Claims are recorded per token mint, and every mint a wallet holds is considered | DOC |
| H4 | `.skr` lookups that scan program accounts run on the backend; a name is shown with its address | DOC |

## I. Between submission and approval

All JUDGEMENT except I5.

| Id | Check |
|----|-------|
| I1 | Nothing can change what the reviewer runs: no over-the-air update, remote config or feature flag reaches the store build until the verdict |
| I2 | *(server)* Server changes that alter transactions or failure text are frozen or keyed to the build number |
| I3 | The reviewer can reach every flow: test funds or an account, an unblocked region, notes saying how |
| I4 | Services the flows need have quota and monitoring for the review window |
| I5 | Someone reads the publisher email; an inquiry goes to Discord `#dev-answers` after 5 business days of silence (DOC) |

Review takes 3 to 4 business days for a new app and 1 to 2 for an update (DOC).

## Review codes seen

Solana Mobile publishes no list of review codes. These come from two publishers' rejection notices: SEEN, a sample of two.

| Code | Portal wording | What triggered it | Items |
|------|----------------|-------------------|-------|
| PER-001 | Permissions need attention | Permissions in the merged manifest that the app never uses | A9 |
| TXN-001 | Transaction simulation needs attention | The approval sheet showed a simulation warning that required "I trust this site" | E2, E3, E6 |
| TXN-004 | Transaction error handling needs attention | Raw Java or JavaScript error text after a wallet timeout | F2 |

A "Scam site detected" block from a flagged domain was reported by a third publisher with no code attached (D4, E4). The numbering implies TXN-002 and TXN-003 exist; nobody has published them. The documented rejection reasons carry no code: an unreachable or unrelated publisher website (B4) and broken terms or privacy links (B5). The official publishing skill adds an unsigned file, a package name that does not match the listing, and content outside the policy.
