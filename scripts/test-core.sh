#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in swift python3 node; do
  command -v "$tool" >/dev/null || { echo "Missing $tool. Install Xcode/Swift 6+, Python 3, and Node 22+ before running tests." >&2; exit 1; }
done
node -e 'if (+process.versions.node.split(".")[0] < 22) { console.error("Node 22 or newer is required"); process.exit(1); }'
python3 "$root/scripts/check-fixtures.py"
python3 "$root/scripts/generate-simulation.py" --check
node --test "$root/scripts/tests/simulation.test.js"
python3 "$root/scripts/tests/test_ios_runner.py"
swift test --package-path "$root" "$@"
