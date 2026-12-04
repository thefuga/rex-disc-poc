#!/bin/sh
# Emit an OSC 7501 Program Status report to the current Rex pane.
set -eu
export LC_ALL=C

usage() {
  printf '%s\n' \
    'Usage: ./emit-status.sh --state=STATE [--app=NAME] [--title=TEXT] [--msg=TEXT]' \
    'States: idle, working, done, blocked, error, clear' \
    'Run in a Rex pane without redirecting stdout.'
}

fail() {
  printf 'emit-status.sh: %s\n' "$1" >&2
  exit 2
}

encode_text() {
  case "$2" in
    *[[:cntrl:]]*) fail "--$1 must be single-line text without control characters" ;;
  esac
  [ "${#2}" -le "$3" ] || fail "--$1 must be at most $3 bytes"
  encoded=$(printf '%s' "$2" | base64)
  printf '%s' "$encoded" | tr -d '\n'
}

state=
app=rex-disc-poc
title=
msg=
for arg in "$@"; do
  case "$arg" in
    --state=*) state=${arg#--state=} ;;
    --app=*) app=${arg#--app=} ;;
    --title=*) title=${arg#--title=} ;;
    --msg=*) msg=${arg#--msg=} ;;
    -h|--help) usage; exit 0 ;;
    *) fail 'unexpected argument (see --help)' ;;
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
if [ -n "$title" ]; then
  encoded=$(encode_text title "$title" 192)
  report="$report:title=$encoded"
fi
if [ -n "$msg" ]; then
  encoded=$(encode_text msg "$msg" 2048)
  report="$report:msg=$encoded"
fi

printf '\033]7501;%s\007' "$report"
