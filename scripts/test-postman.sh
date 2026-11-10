#!/bin/bash
# Optional parity checks; ordinary core/native tests need only Node, not Postman.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v postman >/dev/null || { echo 'Optional Postman checks require Postman CLI 1.86.0; use scripts/test-core.sh for the no-Postman path.' >&2; exit 1; }
[[ "$(postman --version)" == '1.86.0' ]] || { echo 'These simulation checks are pinned to Postman CLI 1.86.0.' >&2; exit 1; }
# CLI v2 collections can publish reports for signed-in sessions. This local-only
# helper refuses that state instead of changing the user's login or uploading.
[[ -z "${POSTMAN_API_KEY:-}" ]] || { echo 'Local Postman parity checks require no POSTMAN_API_KEY. Use scripts/test-core.sh for the default offline checks.' >&2; exit 2; }
postman status --json | python3 -c 'import json,sys; status=json.load(sys.stdin); sys.exit(0 if status.get("auth", {}).get("status") == "unauthenticated" else "Local-only parity requires an unauthenticated Postman CLI; use scripts/test-core.sh without changing your login.")'
python3 "$root/scripts/check-fixtures.py"
python3 "$root/scripts/generate-simulation.py" --check
output="${GITTOK_POSTMAN_OUTPUT:-$(mktemp -d "${TMPDIR:-/tmp}/gittok-postman.XXXXXX")}"
mkdir -p "$output"
python3 - <<'PY'
import socket
with socket.socket() as sock:
    try:
        sock.bind(('127.0.0.1', 18581))
    except OSError:
        raise SystemExit('Port 18581 is occupied; wait for its owner. No existing process was stopped.')
PY
mock_pid=''
cleanup() { if [[ -n "$mock_pid" ]]; then kill -INT "$mock_pid" 2>/dev/null || true; wait "$mock_pid" 2>/dev/null || true; fi; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
GITTOK_DIRECT_ROUTING=0 GITTOK_TEST_PORT=18581 postman simulation run "$root/postman/simulations/gittok.sim.yaml" --port 18581 --no-history --output ndjson > "$output/simulation.ndjson" 2> "$output/simulation.err" &
mock_pid=$!
ready=0
for ((attempt=0; attempt<80; attempt++)); do
  if ! kill -0 "$mock_pid" 2>/dev/null; then cat "$output/simulation.err" >&2; exit 1; fi
  if curl --noproxy '*' -fsS --max-time 1 http://127.0.0.1:18581/gittok/healthz >/dev/null 2>&1; then ready=1; break; fi
  sleep 0.25
done
[[ "$ready" == 1 ]] || { echo "Simulation failed to start; see $output/simulation.err" >&2; exit 1; }
postman collection run "$root/postman/collections/gittok.postman_collection.json" \
  --no-report-events --env-var baseUrl=http://127.0.0.1:18581/gittok --reporters cli,json \
  --reporter-json-export "$output/results.json" > "$output/results.txt" 2>&1
printf 'Postman local contract checks passed. Evidence: %s\n' "$output"
