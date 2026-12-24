# AtvFerry

Open-source iOS app that signs tvOS `.ipa` files with a **free Apple ID** and installs them wirelessly onto an Apple TV.

AtvFerry is a **single-target SwiftUI app** (iOS 18+, arm64) plus a Rust static library. It does **not** use a Network Extension, Packet Tunnel, App Groups, or any paid Apple Developer entitlement, so the iPhone app itself can be signed with a free Apple ID (SideStore, AltStore, Sideloadly).

## Why this exists

Some Apple TV installers require a paid Apple Developer certificate because they ship a `NEPacketTunnelProvider` extension. AtvFerry opens the CoreDevice / Remote Pairing tunnel entirely in userspace with [`idevice`](https://github.com/bitxeno/idevice)'s `jktcp` software adapter (`RemotePairingClient::start_tunnel`). No OS TUN device is created.

## Features

- Apple ID sign-in with SRP-6a and remote Anisette v3
  - Default server: `https://mac-ani.jkcoxson.com`
  - Fallback: `https://ani.sidestore.io`
  - Interactive 6-digit 2FA for trusted-device push and SMS fallback
- Bonjour discovery of `_remotepairing._tcp`, `_remotepairing-manual-pairing._tcp`, and `_companion-link._tcp`
- Manual IP + port fallback
- Wireless 6-digit PIN pairing; pairing records stay in the app sandbox
- Files-app IPA picker, including large tvOS packages
- On-device signing: register the Apple TV UDID, create a development certificate (`submitDevelopmentCSR`), fetch a `subPlatform=tvOS` profile, sign the main binary plus frameworks/dylibs
- Userspace tunnel, AFC upload, and `installation_proxy` install with live logs

## Layout

```
rust/atv_core/          Rust FFI static library
ios/AtvFerry/           SwiftUI app
project.yml             XcodeGen spec
scripts/                Build, IPA, and FFI checks
.github/workflows/      macos-15 unsigned IPA CI
```

## Dependencies

The Rust core links these upstream crates (do not vendor GPL sources):

| Crate | Source | License |
| --- | --- | --- |
| `plume_core` | [bitxeno/PlumeImpactor](https://github.com/bitxeno/PlumeImpactor) `develop` | MPL-2.0 |
| `plume_utils`, `plume_store` | same | MIT |
| `idevice` | [bitxeno/idevice](https://github.com/bitxeno/idevice) `develop` | MIT |

AtvFerry's own Swift and Rust code is MIT. `plume_core` remains MPL-2.0 as an upstream library.

## Build the unsigned IPA (macOS)

```bash
rustup target add aarch64-apple-ios
cargo build -p atv_core --release --target aarch64-apple-ios
brew install xcodegen
xcodegen generate
xcodebuild -project AtvFerry.xcodeproj -scheme AtvFerry -configuration Release \
  -sdk iphoneos CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

CI (`.github/workflows/build-ipa.yml`) performs the same steps on `macos-15` and uploads `AtvFerry-unsigned.ipa`.

## Host checks (Linux or macOS)

```bash
cargo test -p atv_core
bash scripts/check-ffi.sh
```

`cargo check --target aarch64-apple-ios` needs an Apple SDK / `xcrun` because `ring` compiles C code for iOS. That check belongs on macOS.

## First-run notes

1. Sideload the iPhone app with a free Apple ID.
2. Sign in. If Apple asks for 2FA, enter the 6-digit code or request SMS.
3. On the Apple TV, open **Settings → Remotes and Devices → Remote App and Devices** so the PIN pairing service is advertised.
4. Pair, choose a tvOS IPA, then Sign and Install.
5. Enable **Developer Mode** on the Apple TV if install reports that it is off.
6. Free Apple ID profiles expire after 7 days; reinstall to refresh.

## License

MIT. See [LICENSE](LICENSE).
