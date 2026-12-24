#!/usr/bin/env bash
set -euo pipefail

IPA="${1:?usage: verify-ipa.sh path/to/App.ipa}"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

unzip -t "$IPA" >/dev/null
unzip -q "$IPA" -d "$WORKDIR"

if [[ ! -d "$WORKDIR/Payload" ]]; then
  echo "IPA is missing Payload/" >&2
  exit 1
fi

APP="$(find "$WORKDIR/Payload" -maxdepth 1 -name '*.app' -print -quit)"
if [[ -z "$APP" ]]; then
  echo "IPA is missing Payload/*.app" >&2
  exit 1
fi

if find "$WORKDIR" -name '*.appex' | grep -q .; then
  echo "IPA contains an app extension (.appex); AtvFerry must be a single-target app" >&2
  find "$WORKDIR" -name '*.appex'
  exit 1
fi

ENTITLEMENTS="$WORKDIR/entitlements.plist"
if command -v codesign >/dev/null 2>&1; then
  codesign -d --entitlements :- "$APP" >"$ENTITLEMENTS" 2>/dev/null || true
fi

if [[ -f "$APP/embedded.mobileprovision" ]]; then
  echo "Unsigned CI IPA unexpectedly contains a provisioning profile" >&2
  exit 1
fi

INFO_PLIST="$APP/Info.plist"
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "App bundle is missing Info.plist" >&2
  exit 1
fi

# Built iOS Info.plist files are binary; convert so the checks see every key.
if command -v plutil >/dev/null 2>&1; then
  plutil -convert xml1 "$INFO_PLIST"
  echo "Built Info.plist:"
  plutil -p "$INFO_PLIST"
fi

python3 - "$APP" "$ENTITLEMENTS" <<'PY'
import os, sys, plistlib, pathlib
app = pathlib.Path(sys.argv[1])
entitlements_path = pathlib.Path(sys.argv[2])
info = app / "Info.plist"
with info.open("rb") as fh:
    data = plistlib.load(fh)

required = [
    "NSLocalNetworkUsageDescription",
    "NSBonjourServices",
    "UIFileSharingEnabled",
    "LSSupportsOpeningDocumentsInPlace",
]
missing = [key for key in required if key not in data]
if missing:
    raise SystemExit(f"Info.plist missing keys: {missing}; present={sorted(data)}")

if data.get("UIFileSharingEnabled") is not True:
    raise SystemExit("UIFileSharingEnabled must be true")
if data.get("LSSupportsOpeningDocumentsInPlace") is not True:
    raise SystemExit("LSSupportsOpeningDocumentsInPlace must be true")
if not str(data.get("NSLocalNetworkUsageDescription") or "").strip():
    raise SystemExit("NSLocalNetworkUsageDescription must be a non-empty string")

services = set(data.get("NSBonjourServices") or [])
needed = {
    "_remotepairing._tcp",
    "_remotepairing-manual-pairing._tcp",
    "_companion-link._tcp",
}
if not needed.issubset(services):
    raise SystemExit(f"NSBonjourServices missing {needed - services}")

# Paid / extension entitlements that would force a paid Apple Developer certificate.
forbidden = [
    "com.apple.developer.networking.networkextension",
    "com.apple.security.application-groups",
    "com.apple.developer.networking.vpn.api",
]
entitlements = {}
if entitlements_path.exists() and entitlements_path.stat().st_size:
    try:
        with entitlements_path.open("rb") as fh:
            loaded = plistlib.load(fh)
        if isinstance(loaded, dict):
            entitlements = loaded
    except Exception:
        text = entitlements_path.read_text(errors="ignore")
        for key in forbidden:
            if key in text:
                raise SystemExit(f"paid entitlement present: {key}")

for key in forbidden:
    if key in entitlements:
        raise SystemExit(f"paid entitlement present: {key}")
    if key in data:
        raise SystemExit(f"paid entitlement key present in Info.plist: {key}")

for root, _, files in os.walk(app):
    for name in files:
        if name.endswith(".appex"):
            raise SystemExit("found .appex inside app bundle")
        if name.endswith(".entitlements"):
            raise SystemExit(f"found entitlements file inside app bundle: {name}")
        if name.endswith(".a"):
            raise SystemExit(f"static library leaked into app bundle: {os.path.join(root, name)}")

print(f"Verified {app.name}: no appex, no paid entitlements, required Info.plist keys present")
PY

echo "IPA integrity OK: $IPA"
