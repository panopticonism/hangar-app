#!/bin/bash
# Runs the tests, and says where they are if they get stuck. For CI.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --build-tests
swift test --skip-build &
tests=$!
for _ in $(seq 120); do
  kill -0 $tests 2>/dev/null || { wait $tests; exit; }
  sleep 1
done

echo "::error::The tests are stuck"
ps -axo pid,ppid,etime,command | grep -v "/System/\|/usr/libexec/" | tail -40
stuck="$(pgrep -f 'swiftpm-testing|xctest' | tail -1)"
[[ -n "$stuck" ]] && sample "$stuck" 2 -mayDie 2>/dev/null | grep -E "Thread_|Hangar|wait|read" | head -120
pkill -P $tests || true
kill $tests || true
exit 1
