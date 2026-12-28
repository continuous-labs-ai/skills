#!/usr/bin/env bash
# Gets a Continuous API key when a person presses Allow, and keeps it in a file only they can read.
#   connect.sh start "Claude Code"   asks for access, and prints what to show the person
#   connect.sh wait BCDF-GHJK        waits up to about 45 seconds for the answer; run it again to go on
# Exit status: 0 connected, 2 no answer yet, 1 anything else. Never prints the key or the device code.
set -uo pipefail

api="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
dir="${XDG_CONFIG_HOME:-$HOME/.config}/continuous"
umask 077

stop() { printf '%s\n' "$1" >&2; exit 1; }
post() { curl -sS --max-time 35 -H 'Content-Type: application/json' -d @- "$api$1"; }
field() { jq -r --arg name "$1" '.[$name]? // empty' 2>/dev/null; }

start() {
  local name request code
  [ -z "${CONTINUOUS_API_KEY:-${CONTINUOUS_API_KEY_AUTH:-}}" ] \
    || stop "CONTINUOUS_API_KEY or CONTINUOUS_API_KEY_AUTH is set, and is used before a saved key. If the API refuses it, ask the person to correct or unset it."
  # Before the request, so that a key which cannot be saved is never made.
  if ! mkdir -p "$dir" || [ ! -w "$dir" ]; then stop "Cannot write to $dir. Ask the person to let you write there."; fi
  name="${1:-Coding agent} on ${HOSTNAME%%.*}"
  request=$(jq -n --arg name "$name" '{name: $name[:60]}' | post /v1/connect) || stop "Could not reach $api."
  code=$(field user_code <<<"$request")
  if [ -z "$code" ]; then
    [ "$(field code <<<"$request")" = rate_limited ] && stop "Too many requests. Wait a minute, then start once more."
    stop "Could not start: $(field detail <<<"$request")"
  fi
  printf '%s\n' "$request" >"$dir/connect-$code.json" || stop "Cannot write to $dir."
  cat <<MESSAGE
Show the person this now, before you wait:

I need my own cloud for this. To give me one, open this link and press Allow:

$(field verification_uri_complete <<<"$request")

Check that the page shows the code $code. If it shows another code, do not allow it.
New to Continuous? Sign up from the same link: you need no card, and you get free credit. The link works for 10 minutes.

Then run: bash "$0" wait $code
MESSAGE
}

wait_for_answer() {
  local request="$dir/connect-${1:-}.json" pause=5 end=$((SECONDS + 45)) answer key new
  [ -s "$request" ] || stop "No request with this code waits here. If no key is saved, start a new one."
  while :; do
    answer=$(jq '{device_code}' "$request" | post /v1/connect/token)
    key=$(field api_key <<<"$answer")
    if [ -n "$key" ]; then
      if ! { new=$(mktemp "$dir/api-key.XXXXXX") && printf '%s\n' "$key" >"$new" && mv -f "$new" "$dir/api-key"; }; then
        stop "Could not save the key in $dir. Ask the person to revoke it in the Continuous app, under Settings, then API keys."
      fi
      rm -f "$request"
      printf 'Connected to the workspace "%s".\n' "$(field workspace_name <<<"$answer")"
      return
    fi
    case $(field code <<<"$answer") in
      access_denied) rm -f "$request"; stop "The person did not allow it. Do not ask again unless they want you to." ;;
      expired_token) rm -f "$request"; stop "Nobody answered within 10 minutes. Ask the person if they want a new link." ;;
      invalid_grant) rm -f "$request"; stop "This request was already used. If no key is saved, start a new one." ;;
      slow_down) pause=$((pause + 5)) ;;
      authorization_pending | internal* | '') ;; # Not answered yet, or the API was out of reach for a moment.
      *) stop "The API refused the request: $(field detail <<<"$answer")" ;;
    esac
    if [ $((SECONDS + pause)) -ge "$end" ]; then
      echo "No answer yet. Run the same command again."
      exit 2
    fi
    sleep "$pause"
  done
}

case "${1:-}" in
  start) start "${2:-}" ;;
  wait) wait_for_answer "${2:-}" ;;
  *) stop 'Usage: connect.sh start "<your name>" | connect.sh wait <code>' ;;
esac
