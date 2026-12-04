#!/bin/sh
# Run ./mock-test-results.sh in a fresh Rex pane in the listener's session.
# No real tests run. Keep stdout attached so Rex sees the status reports.
set -eu

emit_status="$(dirname "$0")/emit-status.sh"
report_status() {
  "$emit_status" --app=mock-ci --title='Mock integration tests' "$@"
}

report_status --state=working
printf '%s\n\n' 'Mock integration suite (synthetic results)'

total=160
failed=0
failures=
test_number=1
while [ "$test_number" -le "$total" ]; do
  case "$test_number" in
    17) failure='exports.csv_header: expected column "status", got "state"' ;;
    62) failure='reports.pagination: expected 25 rows, got 24' ;;
    104) failure='billing.rounding: expected 875 cents, got 874' ;;
    *) failure= ;;
  esac
  if [ -n "$failure" ]; then
    printf '[FAIL] %03d %s\n' "$test_number" "$failure"
    failures="$failures
  - $failure"
    failed=$((failed + 1))
  else
    printf '[PASS] %03d integration check returned the expected result\n' "$test_number"
  fi
  test_number=$((test_number + 1))
done

# Repeat early failures at the end so they fit in the listener's capture window.
printf '\nFailure summary:%s\n\nTests: %d total, %d passed, %d failed.\n' \
  "$failures" "$total" "$((total - failed))" "$failed"

# Keep the counts and causes in the capture, not the structured status message.
report_status --state=error --msg='Synthetic integration suite failed.'
