# Tally Vault

An iOS app that works as an ordinary calculator and, when a secret code is typed followed by "=", opens an encrypted vault for photos, videos and files.

<p>
  <img src="docs/screenshots/calculator.png" width="240" alt="Calculator screen">
  <img src="docs/screenshots/lock.png" width="240" alt="PIN entry">
  <img src="docs/screenshots/vault.png" width="240" alt="Vault with folders and photos">
</p>

## What it does

- Launches as a working four-function calculator with operator precedence and exact `Decimal` arithmetic. A 4–9 digit secret code followed by "=" leads to the lock screen; any other input just calculates.
- Unlocks with a 6-digit PIN or a password, with three Face ID modes: passcode only, Face ID or passcode, and Face ID plus passcode (both required).
- Stores photos, videos and documents (from the camera, the photo library or the Files picker) in folders, all encrypted at rest, with an in-app viewer and share/export.
- Gives the user a 24-digit recovery key at setup. It unlocks the vault from the lock screen ("Forgot passcode?") or, if the secret code is forgotten, when typed into the calculator followed by "=".
- Hides the vault in the app switcher snapshot and while the screen is recorded or mirrored, locks when the app leaves the foreground, and slows down repeated wrong guesses.

## Tech

SwiftUI, iOS 17+, no third-party dependencies. All cryptography is CryptoKit, CommonCrypto and the Security framework.

### Key hierarchy (`App/Security/KeyVault.swift`)

- A random 256-bit **master key** encrypts everything. It is never stored in plain form, only wrapped (AES-256-GCM) under key-encryption keys.
- **Device secret** (`DeviceKey.swift`): on devices with a Secure Enclave, a P-256 key-agreement private key is created inside the enclave (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `.privateKeyUsage`); ECDH with a stored public key and an HKDF step give a 32-byte secret that only that phone's enclave can reproduce. Without a Secure Enclave (simulator) it falls back to a random 32-byte value in the keychain. The secret is mixed into every key-encryption key, so copied vault files cannot be attacked offline on another device.
- **Passcode KEK** = `HKDF-SHA256(PBKDF2-HMAC-SHA256(NFC(passcode), salt, 600,000 rounds), salt: deviceSecret, info: "tallyvault.kek.pass.v1")`, with a 32-byte random salt. Passcodes are Unicode-normalised first so the same characters typed on different keyboards derive the same key.
- **Recovery KEK**: same construction over the 24 random decimal digits (generated with rejection sampling to avoid modulo bias), with its own salt and info string. The recovery key itself is shown once and never stored.
- **Face ID**:
  - *Face ID or passcode*: the master key is also kept in a keychain item created with `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` and `.biometryCurrentSet`, so enrolling a new face invalidates it and the app falls back to the passcode.
  - *Face ID and passcode*: Face ID releases a random 32-byte secret from such an item, and the master key is wrapped under `HKDF(passcodeKEK || biometricSecret, salt: deviceSecret, info: "tallyvault.kek.both.v1")`, so neither factor alone opens the vault.
- Each wrap uses a distinct AES-GCM associated-data label (`tallyvault.master.v1.pass|recovery|both`), so a wrapped key cannot be moved into another slot.
- The **vault header** (`header.json`) holds only version, salts, unlock mode and wrapped keys. The secret code is stored as a salted SHA-256 hash and compared in constant time.
- Changing the passcode or unlock mode re-wraps the same master key; new keychain items are written before the header is saved and old ones removed after, so an interrupted change never strands the master key.

### Attempt throttling

After 5 wrong attempts the lock waits 30 s, then 1 min, 5 min, 15 min, then 1 hour per attempt. The pause is recorded against both the wall clock and the monotonic uptime clock (tied to `kern.bootsessionuuid`), so moving the date forward in Settings does not end it; the counter lives in the keychain, so killing and relaunching the app does not reset it. Wrong recovery keys count towards the same limit.

### File encryption (`App/Security/FileCipher.swift`)

- Streaming chunked AES-256-GCM: header `"TVC1" | chunkSize (UInt32 BE) | salt (32 bytes)`, then 1 MB chunks of ciphertext + tag.
- Each file gets its own key, `HKDF(master, fileSalt, "tallyvault.file.v1." + context)`, where the context is the item kind and UUID (`blob.<uuid>`, `thumb.<uuid>`, `index`). The nonce is the chunk index; the associated data is the file header, the chunk index and a "last chunk" flag. Reordering, truncating, extending chunks, or swapping files between items all fail authentication.
- Output files are created with complete file protection and deleted if any chunk fails, so a failed decryption leaves no partial plaintext behind.

### Storage (`App/Vault/VaultRepository.swift`)

- `Vault/index.bin` (encrypted list of names, types, folders), `Vault/blobs/<uuid>.bin` (contents), `Vault/thumbs/<uuid>.bin` (thumbnails). File names on disk reveal nothing.
- The folder sits in Application Support, is excluded from backups, and uses `NSFileProtectionComplete` (also set as the app's default data-protection entitlement).
- Plain-text copies exist only in a private temp folder while something is viewed, imported or shared, and that folder is wiped on every lock and every launch. A repository instance is invalidated on lock, so work started before a lock can never overwrite a newer index.
- All keychain items are non-synchronising and "this device only"; with no vault on disk, leftover keychain items from an earlier install are deleted on launch.

### Other parts

- `App/Calculator/CalculatorEngine.swift`: the calculator, which also records the raw digit sequence typed since the last operator so "=" can hand it to the code check without changing normal calculator behaviour.
- `App/Views/PrivacyShield.swift`: a separate window above sheets, the viewer, the share sheet and the camera that shows the calculator while the app is inactive and a notice while `UIScreen.isCaptured`.
- `App/Views/AppIconView.swift` + `tools/make_alt_icons.swift`: alternate calculator-style home-screen icons, drawn with Core Graphics.

## Project layout

```
App/
  Calculator/   calculator engine and screen
  Security/     Crypto (PBKDF2/HKDF/AES-GCM helpers), FileCipher, Keychain, DeviceKey, KeyVault, Biometrics
  Vault/        VaultRepository (encrypted store), VaultModel (UI state), thumbnails, pickers, demo content
  Views/        onboarding, lock, vault, viewer, settings, recovery, privacy shield
  Resources/    Info.plist, entitlements, privacy manifest, assets
Tests/          unit tests
UITests/        end-to-end flows and a screenshot tour
tools/          icon generators
project.yml     XcodeGen spec
```

## Run it

Requires Xcode 16 or later. The Xcode project is generated, not checked in.

```sh
brew install xcodegen      # once
xcodegen generate
open TallyVault.xcodeproj
```

Set your own Apple Team ID under Signing & Capabilities (it is intentionally empty) and, if needed, change `bundleIdPrefix` in `project.yml`. The home-screen name is "Calc". On the simulator the Secure Enclave is unavailable, so the device secret uses the keychain fallback.

## Tests

- 83 unit tests: `CryptoTests` (16: PBKDF2 vectors, normalisation, AES-GCM AAD, and FileCipher tamper cases: bit flips, header edits, truncation at a chunk boundary, appended data, swapped chunks, wrong key or context), `KeyVaultTests` (27: setup/unlock, throttling including a moved clock, recovery, every Face ID mode, biometric-set changes, device binding, erase), `VaultRepositoryTests` (13: nothing readable on disk, swapped or tampered blobs, large streamed files, orphan cleanup) and `CalculatorEngineTests` (27).
- 10 UI tests covering the calculator-to-vault flow, wrong PIN throttling, locking on background, recovery from both screens, settings and app icon changes; plus a screenshot tour skipped unless `TEST_RUNNER_TV_SCREENSHOTS` is set.
- Tests pass `-fastKDF` (2,000 PBKDF2 rounds instead of 600,000) and `-uiReset`; these launch arguments are honoured only in DEBUG builds.

```sh
xcodegen generate
xcodebuild test -project TallyVault.xcodeproj -scheme TallyVault \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## How it was built

This is a personal project. It was built with an AI-directed workflow: I set the product direction, the security requirements and acceptance tests; Claude Code agents wrote most of the implementation under that review.

## License

Copyright (c) 2026 Onur Tatlidil. All rights reserved. The source is published for review only.
