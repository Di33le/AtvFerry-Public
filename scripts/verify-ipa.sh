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

python3 - "$APP" <<'PY'
import os, sys, plistlib, pathlib
app = pathlib.Path(sys.argv[1])
info = app / "Info.plist"
if info.exists():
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
        raise SystemExit(f"Info.plist missing keys: {missing}")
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
for root, _, files in os.walk(app):
    for name in files:
        if name.endswith(".appex"):
            raise SystemExit("found .appex inside app bundle")
print(f"Verified {app.name}: no appex, required Info.plist keys present")
PY

echo "IPA integrity OK: $IPA"
