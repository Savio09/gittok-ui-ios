#!/bin/bash
# Deterministic loopback tests. Dependencies may need a first SwiftPM download.
set -euo pipefail
evidence_dir="${GITTOK_TEST_OUTPUT:-$(mktemp -d "${TMPDIR:-/tmp}/gittok-ios-tests.XXXXXX")}"
mkdir -p "$evidence_dir"
evidence_dir="$(cd "$evidence_dir" && pwd)"
if [[ -e "$evidence_dir/Tests.xcresult" ]]; then
  evidence_dir="$(mktemp -d "$evidence_dir/rejected-invocation.XXXXXX")"
  reused_output=1
else
  reused_output=0
fi
phase=preflight
mock_pid=''
simulator=''
cleanup() {
  status=$?
  trap - EXIT
  if [[ -n "$mock_pid" ]]; then kill "$mock_pid" 2>/dev/null || true; wait "$mock_pid" 2>/dev/null || true; fi
  if [[ -n "$simulator" ]]; then
    xcrun simctl shutdown "$simulator" >/dev/null 2>&1 || true
    xcrun simctl delete "$simulator" >/dev/null 2>&1 || true
  fi
  printf '{"native":"%s","live":"skipped: offline runner","transport":"node loopback","phase":"%s"}\n' "$(if [[ $status == 0 ]]; then echo passed; else echo failed; fi)" "$phase" > "$evidence_dir/status.json"
  printf 'Native test evidence: %s\n' "$evidence_dir"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
exec > >(tee -a "$evidence_dir/runner.log") 2>&1
[[ "$reused_output" == 0 ]] || { echo "Use a fresh GITTOK_TEST_OUTPUT directory; Tests.xcresult already exists." >&2; exit 1; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in xcodebuild xcrun python3 node curl; do
  command -v "$tool" >/dev/null || { echo "Missing $tool. Install full Xcode with an iOS simulator runtime, Python 3, and Node 22+." >&2; exit 1; }
done
node -e 'if (+process.versions.node.split(".")[0] < 22) { console.error("Node 22 or newer is required"); process.exit(1); }'
# Only test selectors are accepted; caller flags cannot redirect the app or replace isolation.
for arg in "$@"; do
  case "$arg" in -only-testing:*) ;; *) echo "Only -only-testing:Target/Class/test selectors are accepted: $arg" >&2; exit 2;; esac
done
if [[ "${GITTOK_ALLOW_LIVE_TESTS:-0}" != 0 ]]; then
  echo 'This runner is offline-only. Run live acceptance tests separately with explicit test selectors and provider configuration.' >&2
  exit 2
fi
while IFS= read -r key; do
  case "$key" in GITTOK_LIVE_*|TEST_RUNNER_GITTOK_LIVE_*) unset "$key";; esac
done < <(compgen -e)

python3 "$root/scripts/native_groups.py" "${GITTOK_NATIVE_GROUP:-all}" > "$evidence_dir/selectors.txt"
phase=fixtures
python3 "$root/scripts/check-fixtures.py"
python3 "$root/scripts/generate-simulation.py" --check
phase=server
# Binding, rather than probing one route, detects any existing listener. Never stop it.
python3 - <<'PY'
import socket
with socket.socket() as sock:
    try:
        # Allow a just-finished fixture run to leave connections in TIME_WAIT.
        # Listen as well as binding so an active server still blocks this run.
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(('127.0.0.1', 18580))
        sock.listen()
    except OSError as error:
        raise SystemExit(f'Port 18580 is occupied. Stop your own listener or wait for the other test run: {error}')
PY
PORT=18580 GITTOK_TEST_PORT=18580 GITTOK_DIRECT_ROUTING=1 node "$root/postman/mocks/gittok/default.js" > "$evidence_dir/simulation.ndjson" 2> "$evidence_dir/simulation.err" &
mock_pid=$!
ready=0
for ((attempt=0; attempt<80; attempt++)); do
  if ! kill -0 "$mock_pid" 2>/dev/null; then cat "$evidence_dir/simulation.err" >&2; exit 1; fi
  if curl --noproxy '*' -fsS --max-time 1 http://127.0.0.1:18580/gittok/healthz >/dev/null 2>&1; then ready=1; break; fi
  sleep 0.25
done
[[ "$ready" == 1 ]] || { echo 'Local fixture server did not become ready.' >&2; exit 1; }
phase=simulator
xcrun simctl list runtimes --json > "$evidence_dir/runtimes.json"
runtime="$(python3 - "$evidence_dir/runtimes.json" <<'PY'
import json, os, sys
runtimes = [r for r in json.load(open(sys.argv[1]))['runtimes'] if r.get('isAvailable') and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')]
requested = os.environ.get('GITTOK_IOS_RUNTIME')
if requested:
    runtimes = [r for r in runtimes if r['identifier'] == requested]
if not runtimes:
    raise SystemExit('Install an available iOS runtime in Xcode Settings > Components, or correct GITTOK_IOS_RUNTIME.')
print(sorted(runtimes, key=lambda r: tuple(map(int, r['version'].split('.'))))[-1]['identifier'])
PY
)"
simulator="$(xcrun simctl create "GitTok isolated tests $$" "${GITTOK_IOS_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}" "$runtime")"
xcrun simctl boot "$simulator"
xcrun simctl bootstatus "$simulator" -b > "$evidence_dir/simulator-boot.txt" 2>&1
phase=tests
# Only this single test may rely on a pristine app container; all other suites share their container.
fresh_store=0
if [[ $# == 1 && "$1" == '-only-testing:GitTokUITests/WalkthroughCompositionUITests/testEstablishedAbsenceShowsSourceAndRetryNeverInitializes' ]]; then fresh_store=1; fi
while IFS= read -r selector; do
  set -- "$@" "$selector"
done < "$evidence_dir/selectors.txt"
xcodebuild -version > "$evidence_dir/toolchain.txt"
swift --version >> "$evidence_dir/toolchain.txt" 2>&1
node --version >> "$evidence_dir/toolchain.txt"
TEST_RUNNER_GITTOK_EMPTY_STORE="$fresh_store" TEST_RUNNER_GITTOK_OFFLINE_RUN="$simulator" xcodebuild -project "$root/GitTok.xcodeproj" -scheme GitTok \
  -destination "platform=iOS Simulator,id=$simulator" \
  -derivedDataPath "$evidence_dir/DerivedData" \
  -resultBundlePath "$evidence_dir/Tests.xcresult" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 120 -maximum-test-execution-time-allowance 180 \
  -skip-testing:GitTokUITests/ClerkAcceptanceUITests \
  -skip-testing:GitTokUITests/RuntimeRecordingUITests/testPlayReviewedMoveFromConfiguredDeploymentWithClerk \
  -skip-testing:GitTokUITests/GitTokIntegrationUITests/testOptInLiveDiscoveryLoadsBeyondFirstPage \
  -skip-testing:GitTokUITests/RepositorySearchLiveUITests/testRealPublicMetadataSearchOutsideDiscover \
  -skip-testing:GitTokUITests/StoryboardUITests/testOptInPreparedLiveRepositoryThroughLookupSpeechSaveAndEvidence \
  test "$@" CODE_SIGNING_ALLOWED=NO CLERK_PUBLISHABLE_KEY= \
  > "$evidence_dir/xcode-tests.txt" 2>&1 || { tail -80 "$evidence_dir/xcode-tests.txt" >&2; exit 1; }
phase=traffic-verification
# Xcode success alone does not show that a native scenario reached the HTTP server.
python3 - "$evidence_dir/simulation.ndjson" <<'PY'
import json, sys
requests = [json.loads(line) for line in open(sys.argv[1]) if line.startswith('{')]
assert any('/v1/' in request.get('path', '') for request in requests), 'No native API traffic observed; select at least one HTTP UI test'
print(f'Observed {len(requests)} local fixture HTTP requests; no provider called by the fixture server.')
PY
phase=complete
