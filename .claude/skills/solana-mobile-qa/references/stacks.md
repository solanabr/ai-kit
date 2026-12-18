# The same checks on each stack

The method in [SKILL.md](../SKILL.md) does not depend on the stack; where a check lives does. Rows are checklist ids from [pre-publish-checklist.md](pre-publish-checklist.md) and seams from [tdd.md](tdd.md). The first three columns were filled by applying the checklist to one Expo app, two bare React Native tutorial apps and one Kotlin scaffold, by reading source. The web column comes from the docs and was not exercised, and neither was a cell marked `?`. Check a cell against the library version in front of you before relying on it.

| Check | Expo + wallet-ui (Kit) | Bare React Native, web3.js v1 | Kotlin, clientlib-ktx | Web or webshell |
|-------|------------------------|-------------------------------|-----------------------|-----------------|
| A1 store file type | `eas.json` profile with `"buildType": "apk"` | Gradle `assembleRelease` | Gradle `assembleRelease` | `webshell` output |
| A2 release signing | EAS credentials or a local keystore | `signingConfigs.release` in `android/app/build.gradle`; the template default signs release with the debug key | A `signingConfig` on the release build type; none means unsigned | As Kotlin |
| A8 key files | `credentials.json`, `*.jks`, `*.keystore` | `*.keystore`, `gradle.properties` passwords | `*.jks`, `keystore.properties` | As Kotlin |
| A10 release-only behaviour | No dev client; Hermes and minify as shipped | ProGuard/R8 as shipped | R8 `isMinifyEnabled` as shipped | ? |
| A11 secrets in the file | `EXPO_PUBLIC_*` values are public by design | `.env` values read at build time | `BuildConfig` fields | Anything in the bundle |
| D1 identity | `identity` prop of `MobileWalletProvider` | The `identity` passed to `authorize` | `ConnectionIdentity` | The `appIdentity` passed to `registerMwa` |
| D5 mainnet | The provider's `cluster` in the release profile | `cluster` (legacy) or `chain` passed to `authorize` | `blockchain` on the adapter | `chains` passed to `registerMwa` |
| D6 token storage | The provider's `cache` prop; the default is plain AsyncStorage, pass one backed by `expo-secure-store` | Wherever the hand-written provider stores `auth_token`; use Keychain/Keystore-backed storage | Plain `SharedPreferences` is unencrypted; use Keystore-backed storage | The package's cache; `localStorage` is readable by any script on the origin |
| D7 deauthorize | `disconnect()` from the hook | `wallet.deauthorize({auth_token})` in a `transact` | `disconnect` or `deauthorize` on the adapter | The wallet-standard `disconnect` feature |
| D9 no prompt without a tap | No wallet call in an effect | No wallet call in `useEffect` or on mount | No wallet call in `init`, `LaunchedEffect` or `onResume` | Chrome blocks it outside a user gesture |
| H1 model string | `Platform.constants.Model` | Same | `Build.MODEL` | The user agent |
| I1 changes after submission | EAS Update channel of the store profile | CodePush or none | Remote config or none | The web app itself changes on deploy: pin a version |
| Failure-text scan | `.message`, `String(err)`, template `${err}` in screens | Same, plus `Alert.alert` with an error | `.message`, `"$e"`, `e.toString()` in view models and composables | Same as Expo |
| Mapper locales | The catalogue object per locale | Same | Resource ids, plus a file check that every `values-*/strings.xml` defines them | The catalogue per locale |
| Wallet port | Wrap the `useMobileWallet` result | Wrap `transact` | Wrap `MobileWalletAdapter`; one `transact` returns one failure for authorize and send together, so record the step inside the block | Wrap the wallet-standard account features |
| Rung 1 runner | Vitest or Jest | Jest | JUnit on the JVM; keep `android.*` types out of the builder | Vitest or Jest |

Unity, Unreal and Flutter have community SDKs listed in the Solana Mobile docs. The ladder, the rules and sections B, C, E, F and I apply to them unchanged; nobody has mapped the rest.

## Older library versions

Code written against `@solana-mobile/mobile-wallet-adapter-protocol-web3js` with `@solana/web3.js` v1 still works. When reading it:

- `reauthorize` and a `cluster` parameter are the legacy shape of `authorize` with an `auth_token` and a `chain` (DOC, spec).
- The authorization provider is usually hand-written, so D6, D7 and the "newest `auth_token`" rule are checks on the app's own code, not on a library.
- A cached account's `address` must be rebuilt as a `PublicKey` after a restart, or `toBase58` throws (DOC).
- The inventory grep needs `authorize`, `reauthorize` and `deauthorize` as well as the signing calls.
