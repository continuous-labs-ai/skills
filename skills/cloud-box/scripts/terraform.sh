#!/usr/bin/env bash
# Runs Terraform for this folder against the Cloud Box, in a temporary copy of the project.
#   bash terraform.sh plan          after use_box, in the folder you plan in; also apply, output, state list, ...
#   TF_WORKSPACE=dev bash terraform.sh plan   in that workspace, instead of the one selected in this folder
#   KEEP_ROLES=1 bash terraform.sh plan       keeps each assume_role, for accounts and roles made in the Cloud Box
#   ALLOW_PROVIDERS="kubernetes helm" bash terraform.sh plan   lets these also go where the project sends them
# Terraform never runs in the project itself, whose state, backend and accounts belong to a real deploy. In the copy,
# the state is in a bucket in the Cloud Box, so that a Snapshot saves it too, and each AWS provider block loses its
# keys, profile, roles and endpoints, but not its region. KEEP_ROLES=1 leaves it its assume_role.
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
# Only the workspace's name does: a project can read it, and each workspace has its own state in the Cloud Box.
workspace=${TF_WORKSPACE:-$(cat "${TF_DATA_DIR:-.terraform}/environment" 2>/dev/null || true)}
unset TF_WORKSPACE
for name in TF_DATA_DIR ${!TF_CLI_ARGS@}; do
  [ -z "${!name:-}" ] || echo "Ignored here: $name" >&2
  unset "$name"
done
unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_CONTAINER_CREDENTIALS_RELATIVE_URI
export AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true
version=$(terraform version -json | jq -r .terraform_version)
jq -en --arg v "$version" '$v | split(".") | map(tonumber? // 0) | .[0:2] >= [1, 6]' >/dev/null ||
  stop "Terraform $version cannot keep its state in a Cloud Box: use 1.6 or later."

# In a git hook, git sets variables that would point git in the copy at the project's own repository.
# shellcheck disable=SC2046 # one name per word
unset $(git rev-parse --local-env-vars 2>/dev/null)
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
trap 'rm -rf "$copy" "$copy.home" "$copy.lock" "$copy.roles"' EXIT
export COPYFILE_DISABLE=1   # macOS would add a ._ file for some files
tar -C "$root" --exclude=.git --exclude=.terraform --exclude='*.tfstate*' -cf - . | tar -C "$copy" -xpf -
chmod 700 "$copy"   # tar gives it the project's mode, and the copy can hold secrets
# Some projects read their commit, tag or branch from git. The copy gets a repository of its own with the same history,
# whose objects stay in the real one, but not that one's config and hooks: a command must not push from here.
own_git() {
  local at file branch url
  at=$(cd "$(git rev-parse --git-path objects)" && pwd -P) && git init -q --template= "$copy" &&
    echo "$at" >"$copy/.git/objects/info/alternates" || return
  for file in shallow index; do
    at=$(git rev-parse --git-path "$file")
    [ ! -f "$at" ] || cp "$at" "$copy/.git/$file" || return
  done
  for file in "$(git rev-parse --git-dir)"/sharedindex.*; do [ ! -f "$file" ] || cp "$file" "$copy/.git/" || return; done
  # What this script leaves out or adds is no change of the project's.
  git -C "$copy" ls-files -z -- '*.tfstate*' | git -C "$copy" update-index -z --skip-worktree --stdin || return
  mkdir -p "$copy/.git/info" && printf '%s\n' zzz_cloudbox_override.tf .terraform .terraform.lock.hcl >"$copy/.git/info/exclude" || return
  git for-each-ref --format='create %(refname) %(objectname)' | git -C "$copy" update-ref --stdin || return
  if branch=$(git symbolic-ref -q HEAD); then git -C "$copy" symbolic-ref HEAD "$branch"
  else git -C "$copy" update-ref --no-deref HEAD "$(git rev-parse HEAD)"; fi || return
  git -C "$copy" config url.no-push://.pushInsteadOf '' || return   # also for an address that the command names itself
  url=$(git config --get remote.origin.url) || return 0
  git -C "$copy" config remote.origin.url "$(sed -E 's#^([A-Za-z0-9+.-]+://)[^/]*@#\1#' <<<"$url")" &&
    git -C "$copy" config remote.origin.pushurl "no push from this copy"
}
if git rev-parse --git-dir >/dev/null 2>&1 && ! own_git; then
  rm -rf "$copy/.git"
  echo "The copy has no git history, so a project that reads it can fail." >&2
fi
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
    workspace_key_prefix = "workspaces"   # a Cloud Box refuses the colon that Terraform sends in the default, "env:"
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
if [ "${workspace:-default}" != default ]; then
  log=$(terraform workspace select -no-color -or-create -- "$workspace" 2>&1) || stop "It could not use the workspace \"$workspace\":
$log"
  echo "${log%%$'\n'*} For another one, set TF_WORKSPACE." >&2   # says whether it is new, so with an empty state
fi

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
  jq -er --arg alias "$1" --arg roles "$roles" --arg url "$AWS_ENDPOINT_URL" --arg sqs "${AWS_ENDPOINT_URL_SQS:-$AWS_ENDPOINT_URL}" '
    ["region", "max_retries", "retry_mode", "token_bucket_rate_limiter_capacity", "http_proxy", "https_proxy", "no_proxy",
     "custom_ca_bundle", "user_agent", "tag_policy_compliance", "skip_region_validation", "skip_metadata_api_check",
     "s3_use_path_style"] as $keep
    | .provider_schemas | to_entries[] | select(.key | endswith("/hashicorp/aws")) | .value.provider.block
    | "provider \"aws\" {",
      (if $alias == "" then empty else "  alias = \"\($alias)\"" end),
      (.attributes | keys[] | select(. as $a | $keep | index($a) | not) | "  \(.) = null"),
      "  s3_use_path_style = true",
      (.block_types | keys[] | select(startswith("assume_role") and (. != "assume_role" or $roles != "kept")) | "  dynamic \"\(.)\" {", "    for_each = []", "    content {}", "  }"),
      "  endpoints {",
      (.block_types.endpoints.block.attributes | keys[] | "    \(.) = \"\(if . == "sqs" then $sqs else $url end)\""),
      "  }", "}"' "$schema"
}
roles=removed with_role=''
[ "${KEEP_ROLES:-}" != 1 ] || roles=kept
role_blocks='   # prints "=ALIAS" for each AWS provider block that has an assume_role
  /^[ \t]*(#|\/\/)/ { next }
  !inside && /^[ \t]*provider[ \t]+"?aws"?[ \t]*[{]/ { inside = 1; depth = 0; alias = ""; role = 0 }
  inside {
    if (depth == 1 && /^[ \t]*alias[ \t]*=/) { alias = $0; sub(/^[^"]*"/, "", alias); sub(/".*$/, "", alias) }
    if (depth == 1 && /^[ \t]*(assume_role|dynamic[ \t]+"assume_role")[ \t]*[{]/) role = 1
    depth += gsub(/[{]/, "") - gsub(/[}]/, "")
    if (depth <= 0) { inside = 0; if (role) print "=" alias }
  }'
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
  own=$(for file in "$dir"/*.tf; do [ ! -f "$file" ] || [ "$file" = "$dir/$override" ] || awk "$role_blocks" "$file"; done)
  if grep -Fxq -- "=$alias" <<<"$own" || grep -qs '"assume_role"' "$dir"/*.tf.json; then
    with_role="$with_role${module}aws${alias:+.$alias} "
  fi
  block=$(settings "$alias")
  case $(cat "$dir/$override" 2>/dev/null) in   # two modules can share a folder
    *"$block"*) ;;
    *) printf '%s\n' "$block" >>"$dir/$override" ;;
  esac
done <<<"$used"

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

# With the other choice, Terraform would look for the resources in another account and make them again there.
case "$1" in plan | apply | destroy | refresh | import) ;; *) with_role= ;; esac
if [ -n "$with_role" ]; then
  note="roles/$project/$folder${workspace:-default}"
  resources=$(terraform state pull | jq '[.resources[]? | select(.mode == "managed")] | length')
  if [ "${resources:-0}" != 0 ]; then
    was=removed   # as without a note, before KEEP_ROLES
    if log=$(s3 get-object --key "$note" "$copy.roles" 2>&1); then was=$(cat "$copy.roles")
    else case "$log" in *NoSuchKey*) ;; *) stop "It could not read whether the resources were made with KEEP_ROLES=1: $log" ;; esac
    fi
    [ "$was" = "$roles" ] || stop "The resources here were made with each assume_role $was, and this run has them $roles. Run it $([ "$was" = kept ] && echo with || echo without) KEEP_ROLES=1. To change that, run destroy that way first."
  elif [ "$1" != plan ]; then
    echo "$roles" >"$copy.roles"
    s3 put-object --key "$note" --body "$copy.roles" >/dev/null || stop "It could not save whether the providers keep their assume_role."
  fi
  if [ "$roles" = removed ]; then
    for provider in $with_role; do
      echo "Provider $provider works in the Cloud Box's main account, without its assume_role. If that account and role exist in this Cloud Box, start again with KEEP_ROLES=1." >&2
    done
  fi
fi

terraform "$@"
