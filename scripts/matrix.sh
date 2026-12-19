#!/usr/bin/env bash
# Resolves the build matrix JSON from platforms.json (optionally filtered by PLATFORMS="windows64,linux64").
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$ROOT/platforms.json"

python3 - "$MANIFEST" "${PLATFORMS:-all}" <<'PY'
import json
import sys

manifest_path, selection = sys.argv[1], sys.argv[2].strip()
with open(manifest_path, "r", encoding="utf-8") as fh:
    platforms = json.load(fh)

if not selection or selection == "all":
    chosen = list(platforms.keys())
else:
    chosen = [item.strip() for item in selection.replace(" ", ",").split(",") if item.strip()]
    unknown = [p for p in chosen if p not in platforms]
    if unknown:
        sys.stderr.write(f"::error::Unknown platform(s): {', '.join(unknown)}. Valid: {', '.join(platforms.keys())}\n")
        sys.exit(1)

include = [
    {"platform": name, "runner": platforms[name]["runner"]}
    for name in chosen
]
matrix = json.dumps({"include": include}, separators=(",", ":"))
print(f"matrix={matrix}")
PY
