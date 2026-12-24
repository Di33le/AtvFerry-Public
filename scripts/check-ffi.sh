#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HEADER="$ROOT/rust/atv_core/include/atv_core.h"
SWIFT="$ROOT/ios/AtvFerry/CoreBridge.swift"
RUST="$ROOT/rust/atv_core/src/lib.rs"

python3 - "$HEADER" "$SWIFT" "$RUST" <<'PY'
import re, sys, pathlib
header, swift, rust = [pathlib.Path(p).read_text() for p in sys.argv[1:]]
symbols = re.findall(r'\b(atv_core_[a-z0-9_]+)\s*\(', header)
if not symbols:
    raise SystemExit("no atv_core symbols found in header")
missing = []
for symbol in symbols:
    if symbol not in swift:
        missing.append(f"Swift missing {symbol}")
    if f"fn {symbol}" not in rust:
        missing.append(f"Rust missing {symbol}")
if missing:
    raise SystemExit("\n".join(missing))
print(f"FFI header matches Swift and Rust ({len(symbols)} symbols)")
PY
