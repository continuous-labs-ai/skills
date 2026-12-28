# Source this file in bash or zsh: it leaves your shell's options as they are.
for tool in aws curl jq; do command -v "$tool" >/dev/null || echo "The Cloud Box skill needs $tool, which is not installed here: stop and ask the user to install it." >&2; done
API="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
KEY_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/continuous/api-key"   # where connect.sh saves the key
api_key() { printf '%s' "${CONTINUOUS_API_KEY:-${CONTINUOUS_API_KEY_AUTH:-$(cat "$KEY_FILE" 2>/dev/null)}}"; }
cb_raw() { curl -sS --fail-with-body -H "Authorization: Bearer $(api_key)" -H 'Content-Type: application/json' "$@"; }
cb() {  # one API request; a failure shows the error on stderr and prints null, so that `| jq -e` fails too
  local out
  out=$(cb_raw "$@") && { [ -z "$out" ] || printf '%s\n' "$out"; return 0; }
  printf '%s\n' "$out" >&2; echo null; return 1
}
cb_wait() {  # cb for create, start, stop, and save: sends the same request again while the Cloud Box is still moving
  local out i
  for i in $(seq 30); do
    out=$(cb_raw "$@") && { printf '%s\n' "$out"; return 0; }
    case $(jq -r '.code? // empty' <<<"$out" 2>/dev/null) in
      box_starting|box_stopping|save_in_progress) sleep 2 ;;
      *) printf '%s\n' "$out" >&2; echo null; return 1 ;;
    esac
  done
  printf '%s\n' "$out" >&2; echo null; return 1
}
CB_DIR="${TMPDIR:-/tmp}/cloudbox-$(id -u)"; mkdir -p -m 700 "$CB_DIR"   # saved Cloud Box settings, one file per Cloud Box
use_box() {  # usage: use_box BOX_ID; points AWS tools in this shell at the Cloud Box
  local env_file="$CB_DIR/$1.env" conn
  unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_DEFAULT_PROFILE
  if [ -s "$env_file" ]; then . "$env_file"; return; fi
  conn=$(cb "$API/v1/cloud-boxes/$1" | jq -ec .connection) || return 1
  eval "$(jq -r '.env | to_entries[] | select(.key | test("^[A-Z_][A-Z0-9_]*$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn")"
  [ -n "$AWS_ENDPOINT_URL" ] && aws --endpoint-url "$AWS_ENDPOINT_URL" sts get-caller-identity >/dev/null \
    || { echo "Cannot reach the Cloud Box: stop" >&2; return 1; }
  (umask 077; jq -r '.env | to_entries[] | select(.key | test("^[A-Z_][A-Z0-9_]*$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn" >"$env_file")
}
