#!/usr/bin/env bash
# Runs Terraform for this folder against the Cloud Box, in a temporary copy of the project.
#   bash terraform.sh plan          after use_box, in the folder you plan in; also apply, output, state list, ...
#   ALLOW_PROVIDERS="kubernetes helm" bash terraform.sh plan   lets these also go where the project sends them
# Terraform never runs in the project itself, whose state, backend and accounts belong to a real deploy. In the copy,
# the state is in a bucket in the Cloud Box, so that a Snapshot saves it too, and each AWS provider block loses its
# keys, profile, roles and endpoints, but not its region.
# Written for bash 3.2 and the tools of macOS as well.
set -euo pipefail
stop() { echo "Terraform did not run. $1" >&2; exit 1; }

case "${AWS_ENDPOINT_URL:-}" in
  '' | *use-box-failed.invalid*) stop "This shell has no Cloud Box: run use_box first." ;;
esac
case "${1:-}" in
  '' | -*) stop "Name the command first, such as plan, and run this in the folder to plan in." ;;
  init) stop "Leave init out: each run does it by itself." ;;
esac
# A real deploy's settings must not come along, and no command here may find the person's own AWS keys.
for name in TF_WORKSPACE TF_DATA_DIR ${!TF_CLI_ARGS@}; do
  [ -z "${!name:-}" ] || echo "Ignored here: $name" >&2
  unset "$name"
done
unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true
version=$(terraform version -json | jq -r .terraform_version)
jq -en --arg v "$version" '$v | split(".") | map(tonumber? // 0) | .[0:2] >= [1, 6]' >/dev/null ||
  stop "Terraform $version cannot keep its state in a Cloud Box: use 1.6 or later."

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
folder=$(git rev-parse --show-prefix 2>/dev/null) || folder=
root=$(cd "$root" && pwd -P)
cache="${XDG_CACHE_HOME:-$HOME/.cache}/continuous/terraform"
(umask 077 && mkdir -p "$cache/providers") 2>/dev/null || stop "It needs a folder it can write to: set XDG_CACHE_HOME."
cache=$(cd "$cache" && pwd -P)
case "$cache/" in
  "${root%/}"/*) stop "The project's folder, $root, holds your home or cache folder, and all of it would be copied. Give the project its own git repository." ;;
esac

# The same place each time, because some projects put the path of their folder in their resources.
copy="$cache/$(printf %s "$AWS_ENDPOINT_URL $root" | cksum | tr ' ' '-')"
(umask 077 && mkdir "$copy") 2>/dev/null || stop "Another run is using $copy. If none is, delete that folder and try again."
trap 'rm -rf "$copy"' EXIT
export COPYFILE_DISABLE=1   # macOS would add a ._ file for some files
tar -C "$root" --exclude=.git --exclude=.terraform --exclude='*.tfstate*' -cf - . | tar -C "$copy" -xpf -
chmod 700 "$copy"   # tar gives it the project's mode, and the copy can hold secrets
cd "$copy/$folder"

bucket=cloud-box-terraform-state
s3() { aws --endpoint-url "$AWS_ENDPOINT_URL" --region us-east-1 s3api "$@" --bucket "$bucket"; }
s3 head-bucket >/dev/null 2>&1 || s3 create-bucket >/dev/null || stop "The Cloud Box did not make the bucket for the state."
# Terraform merges override files over the project in the order of their names, so this one must be the last.
override=zzz_cloudbox_override.tf
check_last() {  # check_last FOLDER
  local last
  last=$(cd "$1" && find . -maxdepth 1 \( -name '*_override.tf' -o -name '*_override.tf.json' \) | LC_ALL=C sort | tail -n 1)
  [ "$last" = "./$override" ] || stop "Terraform would apply the project's own ${last#./} last, after the settings for the Cloud Box. Give that file a name that sorts before $override."
}
cat >"$override" <<END
terraform {
  backend "s3" {
    bucket = "$bucket"
    key    = "${folder}terraform.tfstate"
    region = "us-east-1"
    endpoints = { s3 = "$AWS_ENDPOINT_URL", sts = "$AWS_ENDPOINT_URL", iam = "$AWS_ENDPOINT_URL" }
    use_path_style = true
  }
}
END
check_last .
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$cache/providers}" TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=true
log=$(terraform init -input=false -no-color 2>&1) || stop "terraform init failed:
$log"

# What the project uses, as Terraform sees it: "MODULE|PROVIDER|ALIAS" for each provider block in use.
graph=$(terraform graph -type=plan)
used=$(jq -Rr 'capture("\\[root\\] (?<m>.*)provider\\[\\\\\"(?<p>[^\\\\]*)\\\\\"\\](?<a>[^\" ]*)\" \\[label")
  | "\(.m)|\(.p)|\(.a | ltrimstr("."))"' <<<"$graph" | sort -u)
others=$(jq -Rrn --arg graph "$graph" --arg allowed "${ALLOW_PROVIDERS:-}" '
  [inputs | split("|")[1] // empty] + (if $graph | contains("data.terraform_remote_state.") then ["terraform_remote_state"] else [] end)
  | map(select(test("^terraform\\.io/builtin/|/hashicorp/(aws|random|null|local|template|archive|tls|time|external|http|cloudinit)$") | not)
    | split("/")[-1])
  | unique - ($allowed | split(" ")) | join(" ")' <<<"$used")
[ -z "$others" ] || stop "This project also uses: $others. Only the AWS provider goes to the Cloud Box, so these could reach something real. Check where they go and ask the user. If that is fine, set ALLOW_PROVIDERS=\"$others\"."

schema=.terraform/cloudbox-schema.json
settings() {  # settings NAME ALIAS: an override for each setting that the installed version knows
  jq -er --arg name "$1" --arg alias "$2" --arg url "$AWS_ENDPOINT_URL" --arg sqs "${AWS_ENDPOINT_URL_SQS:-$AWS_ENDPOINT_URL}" '
    ["region", "max_retries", "retry_mode", "token_bucket_rate_limiter_capacity", "http_proxy", "https_proxy", "no_proxy",
     "custom_ca_bundle", "user_agent", "tag_policy_compliance", "skip_region_validation", "skip_metadata_api_check",
     "s3_use_path_style"] as $keep
    | .provider_schemas | to_entries[] | select(.key | endswith("/hashicorp/aws")) | .value.provider.block
    | "provider \"\($name)\" {",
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
  # The name the project gives the provider, which is almost always "aws".
  name=$(cat "$dir"/*.tf 2>/dev/null | jq -Rrs '[match("([A-Za-z0-9_-]+)\\s*=\\s*\\{[^{}]*source\\s*=\\s*\"([a-z.]+/)?hashicorp/aws\"").captures[0].string][0] // "aws"')
  block=$(settings "$name" "$alias")
  case $(cat "$dir/$override" 2>/dev/null) in   # two modules can share a folder
    *"$block"*) ;;
    *) printf '%s\n' "$block" >>"$dir/$override" ;;
  esac
  check_last "$dir"
done <<<"$used"

terraform "$@"
