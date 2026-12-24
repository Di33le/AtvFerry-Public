#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${RUST_IOS_TARGET:-aarch64-apple-ios}"
PROFILE="${RUST_PROFILE:-release}"

if [[ -f "$HOME/.cargo/env" ]]; then
  # Xcode pre-build scripts often start with a minimal PATH.
  # shellcheck disable=SC1091
  source "$HOME/.cargo/env"
fi

export PATH="$HOME/.cargo/bin:/usr/local/bin:/opt/homebrew/bin:$PATH"

if ! command -v rustup >/dev/null 2>&1; then
  echo "rustup is required to build the AtvFerry Rust core" >&2
  exit 1
fi

rustup target add "$TARGET" >/dev/null

export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-18.0}"

cd "$ROOT"
if [[ "$PROFILE" == "release" ]]; then
  cargo build -p atv_core --release --target "$TARGET"
  PROFILE_DIR="release"
else
  cargo build -p atv_core --target "$TARGET"
  PROFILE_DIR="debug"
fi

LIB=""
for candidate in \
  "$ROOT/target/$TARGET/$PROFILE_DIR/libatv_core.a" \
  "$ROOT/rust/atv_core/target/$TARGET/$PROFILE_DIR/libatv_core.a"
do
  if [[ -f "$candidate" ]]; then
    LIB="$candidate"
    break
  fi
done

if [[ -z "$LIB" ]]; then
  echo "libatv_core.a was not produced for $TARGET/$PROFILE_DIR" >&2
  find "$ROOT" -name 'libatv_core.a' -print || true
  exit 1
fi

mkdir -p "$ROOT/ios/AtvFerry/Libs"
cp "$LIB" "$ROOT/ios/AtvFerry/Libs/libatv_core.a"
echo "Built $LIB"
