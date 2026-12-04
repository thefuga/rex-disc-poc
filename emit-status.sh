#!/bin/sh
# Emit an OSC 7501 Program Status report to the current Rex pane.
set -eu
export LC_ALL=C

usage() {
  printf '%s\n' \
    'Usage: ./emit-status.sh --state=STATE [--app=NAME] [--msg=TEXT]' \
    'States: idle, working, done, blocked, error, clear' \
    'Run in a Rex pane without redirecting stdout.'
}

fail() {
  printf 'emit-status.sh: %s\n' "$1" >&2
  exit 2
}

state=
app=rex-disc-poc
msg=
for arg in "$@"; do
  case "$arg" in
    --state=*) state=${arg#--state=} ;;
    --app=*) app=${arg#--app=} ;;
    --msg=*) msg=${arg#--msg=} ;;
    -h|--help) usage; exit 0 ;;
    *) fail 'expected --state=STATE [--app=NAME] [--msg=TEXT]' ;;
  esac
done

case "$state" in
  idle|working|done|blocked|error|clear) ;;
  *) fail 'pass a valid --state (see --help)' ;;
esac
case "$app" in
  ''|*[!A-Za-z0-9_.+-]*) fail '--app must use letters, digits, _, ., +, or -' ;;
esac
[ "${#app}" -le 32 ] || fail '--app must be at most 32 characters'

# Use a dedicated test record rather than replacing the pane's root status.
report="state=$state:id=rex-disc-poc:app=$app"
if [ -n "$msg" ]; then
  case "$msg" in
    *[[:cntrl:]]*) fail '--msg must be single-line text without control characters' ;;
  esac
  [ "${#msg}" -le 2048 ] || fail '--msg must be at most 2048 bytes'
  encoded=$(printf '%s' "$msg" | base64)
  encoded=$(printf '%s' "$encoded" | tr -d '\n')
  report="$report:msg=$encoded"
fi

printf '\033]7501;%s\007' "$report"
