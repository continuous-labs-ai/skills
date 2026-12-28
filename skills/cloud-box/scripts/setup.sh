# Source this file in bash or zsh: it leaves your shell's options as they are.
for tool in aws curl jq; do command -v "$tool" >/dev/null || echo "The Cloud Box skill needs $tool, which is not installed here: stop and ask the user to install it." >&2; done
API="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
KEY_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/continuous/api-key"   # where connect.sh saves the key
api_key() { printf '%s' "${CONTINUOUS_API_KEY:-${CONTINUOUS_API_KEY_AUTH:-$(cat "$KEY_FILE" 2>/dev/null)}}" | tr -d '\r\n'; }
# The key goes to curl through a file descriptor, because arguments show in `ps`.
cb_raw() { curl -sS --fail-with-body --config <(printf 'header = "Authorization: Bearer %s"\n' "$(api_key)") -H 'Content-Type: application/json' "$@"; }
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
CB_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/continuous/cloud-boxes"   # saved connections, one file per Cloud Box
(umask 077; mkdir -p "$CB_DIR" 2>/dev/null) || true
use_box() {  # usage: use_box BOX_ID; points AWS tools in this shell at the Cloud Box
  local file="" conn vars lost="AWS commands in this shell now reach nothing. Run use_box again, or open a new shell for your own account."
  unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_DEFAULT_PROFILE AWS_ENDPOINT_URL_SQS CLOUD_BOX_PROXY_URL
  # Until this succeeds, commands reach nothing: not the last Cloud Box, and not a real account.
  export AWS_ENDPOINT_URL=http://use-box-failed.invalid AWS_ACCESS_KEY_ID=none AWS_SECRET_ACCESS_KEY=none
  # Save only in a private folder of your own; without one, fetch each time.
  if [ -d "$CB_DIR" ] && [ ! -L "$CB_DIR" ] && [ -O "$CB_DIR" ] && [ -w "$CB_DIR" ] && chmod 700 "$CB_DIR"; then file="$CB_DIR/$1.json"; fi
  if [ -s "$file" ]; then conn=$(cat "$file"); else conn=$(cb "$API/v1/cloud-boxes/$1" | jq -c .connection) || true; fi
  vars=$(jq -r '.env | to_entries[] | select(.key | test("^[A-Z_][A-Z0-9_]*$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn") || true
  [ -n "$vars" ] || { echo "No connection for Cloud Box $1. $lost" >&2; return 1; }
  eval "$vars"
  export CLOUD_BOX_PROXY_URL="$(jq -r '.proxy.url // empty' <<<"$conn")"   # holds a password: terraform.sh reads it
  if [ -s "$file" ]; then return; fi
  aws --endpoint-url "$AWS_ENDPOINT_URL" sts get-caller-identity >/dev/null || { echo "Cannot reach Cloud Box $1. $lost" >&2; return 1; }
  [ -z "$file" ] || (umask 077; printf '%s\n' "$conn" >"$file") || rm -f "$file"
}
