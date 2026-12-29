#!/usr/bin/env bash
# Runs Terraform for this folder against the Cloud Box, in a temporary copy of the project.
#   bash terraform.sh plan          after use_box, in the folder you plan in; also apply, output, state list, ...
#   ALLOW_PROVIDERS="kubernetes helm" bash terraform.sh plan   lets these also go where the project sends them
# Terraform never runs in the project itself, whose state, backend and accounts belong to a real deploy. In the copy,
# the state is in a bucket in the Cloud Box, so that a Snapshot saves it too, and each AWS provider block loses its
# keys, profile, roles and endpoints, but not its region. SSH provisioners go through the Cloud Box's
# proxy, when its connection has one.
# Written for bash 3.2 and the tools of macOS as well.
set -euo pipefail
stop() { echo "Terraform did not run. $1" >&2; exit 1; }

case "${AWS_ENDPOINT_URL:-}" in
  '' | *use-box-failed.invalid*) stop "This shell has no Cloud Box: run use_box first." ;;
esac
# Only commands that use the provider blocks of this folder and its modules, which the settings below cover.
case "${1:-}" in
  plan | apply | destroy | refresh)
    for arg in "${@:2}"; do
      case "$arg" in
        -*) ;;
        *) stop "It does not take \"$arg\": write options as -var=NAME=VALUE. A saved plan can hold a real deploy's settings, so use apply without one." ;;
      esac
    done ;;
  output | show | state | import | validate) ;;
  *) stop "Give one of these first: plan, apply, destroy, refresh, output, show, state, import, validate. Run it in the folder to plan in." ;;
esac
for arg in "$@"; do
  case "$arg" in
    -config* | --config* | -state* | --state* | -backup* | --backup*) stop "Leave ${arg%%=*} out: it can use files outside the copy." ;;
  esac
done
# A real deploy's settings must not come along, and no command here may find the person's own AWS keys.
for name in TF_WORKSPACE TF_DATA_DIR ${!TF_CLI_ARGS@}; do
  [ -z "${!name:-}" ] || echo "Ignored here: $name" >&2
  unset "$name"
done
unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_CONTAINER_CREDENTIALS_RELATIVE_URI
export AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true
version=$(terraform version -json | jq -r .terraform_version)
jq -en --arg v "$version" '$v | split(".") | map(tonumber? // 0) | .[0:2] >= [1, 6]' >/dev/null ||
  stop "Terraform $version cannot keep its state in a Cloud Box: use 1.6 or later."

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
folder=$(git rev-parse --show-prefix 2>/dev/null) || folder=
root=$(cd "$root" && pwd -P)
# One state for each repository and folder, so that a project never plans to destroy another one in the same Cloud Box.
# The name is the remote's path, such as acme/shop, without its host, user or password.
project=$(git config --get remote.origin.url 2>/dev/null) || project=$root
project=$(jq -nr --arg p "$project" '$p | sub("[?#].*$"; "")
  | if test("^[A-Za-z0-9+.-]+://") then sub("^[^:]*://"; "") | sub("^.*@"; "") | sub("^[^/]*/"; "") else sub("^[^/]*:"; "") end
  | sub("^/+"; "") | sub("/+$"; "") | sub("\\.git$"; "")')
[ -n "$project" ] || stop "It could not tell the project's name from its git remote."
cache="${XDG_CACHE_HOME:-$HOME/.cache}/continuous/terraform"
(umask 077 && mkdir -p "$cache/providers") 2>/dev/null || stop "It needs a folder it can write to: set XDG_CACHE_HOME."
cache=$(cd "$cache" && pwd -P)
case "$cache/" in
  "${root%/}"/*) stop "The project's folder, $root, holds your home or cache folder, and all of it would be copied. Give the project its own git repository." ;;
esac

# The same place each time, because some projects put the path of their folder in their resources.
copy="$cache/$(printf %s "$AWS_ENDPOINT_URL $root" | cksum | tr ' ' '-')"
(umask 077 && mkdir "$copy") 2>/dev/null || stop "Another run is using $copy. If none is, delete that folder and try again."
trap 'rm -rf "$copy" "$copy.home" "$copy.lock" "$copy.proxy" "$copy.new"' EXIT
export COPYFILE_DISABLE=1   # macOS would add a ._ file for some files
tar -C "$root" --exclude=.git --exclude=.terraform --exclude='*.tfstate*' -cf - . | tar -C "$copy" -xpf -
chmod 700 "$copy"   # tar gives it the project's mode, and the copy can hold secrets
cd "$copy/$folder"

bucket=cloud-box-terraform-state
s3() { aws --endpoint-url "$AWS_ENDPOINT_URL" --region us-east-1 s3api "$@" --bucket "$bucket"; }
s3 head-bucket >/dev/null 2>&1 || s3 create-bucket >/dev/null || stop "The Cloud Box did not make the bucket for the state."
# Terraform merges override files over the project in the order of their names, so this one must be the last.
override=zzz_cloudbox_override.tf
check() {  # check FOLDER: stop unless the override can be written there, in the copy, and is the last one
  local real last
  real=$(cd "$1" && pwd -P)
  case "$real/" in
    "$copy"/*) ;;
    *) stop "The project links to $real, outside its own folder, so the settings for the Cloud Box cannot go there." ;;
  esac
  [ ! -L "$1/$override" ] && [ ! -L "$1/.terraform.lock.hcl" ] || stop "$override or .terraform.lock.hcl is a link in $1: make it a file."
  last=$(cd "$1" && { find . -maxdepth 1 \( -name '*_override.tf' -o -name '*_override.tf.json' \); echo "./$override"; } | LC_ALL=C sort | tail -n 1)
  [ "$last" = "./$override" ] || stop "Terraform would apply the project's own ${last#./} last, after the settings for the Cloud Box. Give that file a name that sorts before $override."
}
check .
cat >"$override" <<END
terraform {
  backend "s3" {
    bucket = "$bucket"
    key    = "$project/${folder}terraform.tfstate"
    region = "us-east-1"
    endpoints = { s3 = "$AWS_ENDPOINT_URL", sts = "$AWS_ENDPOINT_URL", iam = "$AWS_ENDPOINT_URL" }
    use_path_style = true
  }
}
END
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$cache/providers}" TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=true
# A lock file can lack this system's checksum of a cached provider, and init then refuses it. Init without the shared
# cache downloads the provider, checks it against the lock file and adds the checksum. The completed file is kept for the
# next run, outside the project, whose own file stays as it is.
lock=.terraform.lock.hcl own_lock="${root%/}/$folder.terraform.lock.hcl" kept_lock=
if [ -f "$lock" ]; then
  kept_lock="$cache/$({ echo "$own_lock"; cat "$lock"; } | cksum | tr ' ' '-').lock.hcl"
  [ ! -f "$kept_lock" ] || cp -f "$kept_lock" "$lock"
fi
init() { log=$("$@" terraform init -input=false -no-color 2>&1); }
init env || { [ -n "$kept_lock" ] && cp -f "$own_lock" "$lock" && rm -rf .terraform/providers &&
  init env -u TF_PLUGIN_CACHE_DIR -u TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE; } ||
  stop "terraform init failed:
$log"
[ -z "$kept_lock" ] || { cp "$lock" "$copy.lock" && mv -f "$copy.lock" "$kept_lock"; }

# What the project uses, as Terraform sees it: "MODULE|PROVIDER|ALIAS" for each provider block in use.
providers() {
  jq -Rr 'select(test("provider\\[.*\" \\[label") and (contains(" (close)\" [label") | not)) | capture("\\[root\\] (?<m>.*)provider\\[\\\\\"(?<p>[^\\\\]*)\\\\\"\\](?<a>[^\" ]*)\" \\[label") // error("not understood")
  | "\(.m)|\(.p)|\(.a | ltrimstr("."))"' <<<"$1" | sort -u
}
graph=$(terraform graph -type=plan)
used=$(providers "$graph") || stop "It could not read which providers the project uses. Tell the user."
case "$graph" in *data.terraform_remote_state.*) remote_state=terraform_remote_state ;; *) remote_state= ;; esac
others=$(jq -Rrn --arg remote_state "$remote_state" --arg allowed "${ALLOW_PROVIDERS:-}" '
  [inputs | split("|")[1] // empty | select(test("^terraform\\.io/builtin/|/hashicorp/(aws|random|null|local|template|archive|tls|time|external|http|cloudinit)$") | not)
    | split("/")[-1]]
  + ($remote_state | split(" ")) | unique - ($allowed | split(" ")) | join(" ")' <<<"$used")
[ -z "$others" ] || stop "This project also uses: $others. Only the AWS provider goes to the Cloud Box, so these could reach something real. Check where they go and ask the user. If that is fine, set ALLOW_PROVIDERS=\"$others\"."

schema=.terraform/cloudbox-schema.json
settings() {  # settings ALIAS: an override for each setting that the installed version knows
  jq -er --arg alias "$1" --arg url "$AWS_ENDPOINT_URL" --arg sqs "${AWS_ENDPOINT_URL_SQS:-$AWS_ENDPOINT_URL}" '
    ["region", "max_retries", "retry_mode", "token_bucket_rate_limiter_capacity", "http_proxy", "https_proxy", "no_proxy",
     "custom_ca_bundle", "user_agent", "tag_policy_compliance", "skip_region_validation", "skip_metadata_api_check",
     "s3_use_path_style"] as $keep
    | .provider_schemas | to_entries[] | select(.key | endswith("/hashicorp/aws")) | .value.provider.block
    | "provider \"aws\" {",
      (if $alias == "" then empty else "  alias = \"\($alias)\"" end),
      (.attributes | keys[] | select(. as $a | $keep | index($a) | not) | "  \(.) = null"),
      "  s3_use_path_style = true",
      (.block_types | keys[] | select(startswith("assume_role")) | "  dynamic \"\(.)\" {", "    for_each = []", "    content {}", "  }"),
      "  endpoints {",
      (.block_types.endpoints.block.attributes | keys[] | "    \(.) = \"\(if . == "sqs" then $sqs else $url end)\""),
      "  }", "}"' "$schema"
}
while IFS='|' read -r module provider alias; do
  case "$provider" in */hashicorp/aws) ;; *) continue ;; esac
  if [ ! -s "$schema" ]; then
    version=$(terraform version -json | jq -r '.provider_selections | to_entries[] | select(.key | endswith("/hashicorp/aws")) | .value')
    jq -en --arg v "$version" '$v | split(".")[0] | tonumber >= 4' >/dev/null 2>&1 ||
      stop "The project uses version ${version:-unknown} of the AWS provider, which is too old for a Cloud Box: propose an update to 5.35 or later."
    terraform providers schema -json >"$schema"
  fi
  dir=.
  [ -z "$module" ] || dir=$(jq -er --arg m "$module" '($m | ltrimstr("module.") | rtrimstr(".") | split(".module.") | join(".")) as $key
    | .Modules[] | select(.Key == $key) | .Dir' .terraform/modules/modules.json)
  check "$dir"
  block=$(settings "$alias")
  case $(cat "$dir/$override" 2>/dev/null) in   # two modules can share a folder
    *"$block"*) ;;
    *) printf '%s\n' "$block" >>"$dir/$override" ;;
  esac
done <<<"$used"

# From outside, only the Cloud Box's proxy reaches an instance's public address, and Terraform's SSH client takes a
# proxy only from a connection block. It speaks only plain HTTP to one, which the proxy takes on port 80: its password
# crosses the network unencrypted, and SSH itself stays encrypted. The password is in a file beside the copy, because a
# project can package its own folder, and plan makes the same edit as apply, so that both see the same files.
# Exits 0 with the new text of a file, 1 when there is nothing to add, and 2 when the file must stay as it is: it sets
# a proxy itself, which other blocks can inherit, or a connection block in it is not plain "name = value" lines.
add_proxy='
  /proxy_host/ { keep = 1 }
  heredoc != "" { print; line = $0; gsub(/^[ \t]+|[ \t\r]+$/, "", line); if (line == heredoc) heredoc = ""; next }
  /^[ \t]*(#|\/\/)/ { if (inside) block = block $0 "\n"; else print; next }
  !inside && /<<-?[A-Za-z_][A-Za-z0-9_-]*[ \t\r]*$/ {
    heredoc = $0; sub(/^.*<<-?/, "", heredoc); sub(/[ \t\r]+$/, "", heredoc); print; next
  }
  !inside && /^[ \t]*connection[ \t]*[{]/ {
    print; line = $0; sub(/^[^{]*[{][ \t\r]*/, "", line)
    if (line == "" || line ~ /^(#|\/\/)/) { inside = 1; block = code = "" } else keep = found = 1
    next
  }
  !inside { print; next }
  /^[ \t]*[}][ \t\r]*$/ {
    if (code ~ /public_(ip|dns)/ && code !~ /winrm/) {
      printf "    proxy_host = \"%s\"\n    proxy_port = 80\n", ENVIRON["proxy_host"]
      printf "    proxy_user_name = \"%s\"\n    proxy_user_password = file(\"%s\")\n", ENVIRON["proxy_user"], ENVIRON["proxy_file"]
      found = 1
    }
    printf "%s", block; print; inside = 0; next
  }
  {
    block = block $0 "\n"; line = $0; sub(/[ \t](#|\/\/)[^"]*$/, "", line); code = code line "\n"
    if (line ~ /#|\/\/|\/[*]|<</ || gsub(/[{]/, "", line) != gsub(/[}]/, "", line)) keep = found = 1
  }
  END { if (inside || heredoc != "") keep = found = 1; exit !found ? 1 : keep ? 2 : 0 }'
proxy='^https?://([A-Za-z0-9._~-]+):([A-Za-z0-9._~-]+)@([A-Za-z0-9.-]+)(:[0-9]+)?/?$'
case "$1" in plan | apply | destroy | refresh)
  if [ -n "${CLOUD_BOX_PROXY_URL+set}" ]; then   # use_box sets it, and empty where the connection has no proxy
    problem='' changed='' kept=''
    if [[ "$CLOUD_BOX_PROXY_URL" =~ $proxy ]]; then
      export proxy_user="${BASH_REMATCH[1]}" proxy_host="${BASH_REMATCH[3]}" proxy_file="$copy.proxy"
      (umask 077 && printf %s "${BASH_REMATCH[2]}" >"$proxy_file")
    elif [ -z "$CLOUD_BOX_PROXY_URL" ]; then
      problem="its saved connection has no proxy"
    else
      problem="this script cannot read the proxy's URL"
    fi
    while read -r dir; do
      case "$(cd "$dir" && pwd -P)/" in "$copy"/*) ;; *) continue ;; esac
      for file in "$dir"/*.tf; do
        [ -f "$file" ] || continue
        result=0
        (umask 077 && awk "$add_proxy" "$file" >"$copy.new") || result=$?
        case "$result" in
          0) changed="$changed ${file#./}"
            [ -n "$problem" ] || mv "$copy.new" "$file" ;;   # a new file, so a link never leads outside the copy
          1) ;;
          *) kept="$kept ${file#./}" ;;
        esac
      done
    done < <({ echo .; jq -r '.Modules[].Dir' .terraform/modules/modules.json 2>/dev/null; } | sort -u)
    if [ -n "$problem" ]; then
      [ -z "$changed$kept" ] || echo "SSH provisioners cannot reach a public address of this Cloud Box, because $problem:$changed$kept. Use Session Manager." >&2
    else
      [ -z "$changed" ] || echo "SSH provisioners go through the Cloud Box's proxy, set only in the temporary copy:$changed. Your project is unchanged. To leave this out, unset CLOUD_BOX_PROXY_URL." >&2
      [ -z "$kept" ] || echo "No proxy was added to these files, because they set one or have a connection block that this script cannot read:$kept" >&2
    fi
    unset proxy_user proxy_host proxy_file
  fi ;;
esac
unset CLOUD_BOX_PROXY_URL   # a local-exec command has no use for the password

# From here on, ~ is an empty folder, so that the project cannot overwrite a file such as ~/.kube/config.
(umask 077 && mkdir -p "$copy.home")
export HOME="$copy.home"

# Terraform itself says whether the overrides fit. An alias that is not there is an error, and another local name than
# "aws" for this provider is only a warning, but the override would then miss the real block.
result=$(terraform validate -json) || true
problems=$(jq -r '.diagnostics[] | select(.severity == "error" or .summary == "Duplicate required provider") | "\(.summary): \(.detail)"' <<<"$result")
case "$problems" in
  '') jq -e .valid <<<"$result" >/dev/null || stop "terraform validate failed: $result" ;;
  *"Duplicate required provider"*) stop "The project must call the AWS provider \"aws\" in required_providers. $problems" ;;
  *'"~'*) stop "Here ~ is an empty folder, so the project cannot read or overwrite the user's own files. Pass what it needs from there in another way, such as a variable:
$problems" ;;
  *) stop "The project is not valid. Fix it first:
$problems" ;;
esac
graph=$(terraform graph -type=plan)
[ "$(providers "$graph")" = "$used" ] || stop "The settings for the Cloud Box changed which providers the project uses. Tell the user."

terraform "$@"
