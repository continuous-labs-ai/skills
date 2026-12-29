#!/usr/bin/env bash
# Which providers keep their assume_role in terraform.sh. Terraform and the AWS CLI are stand-ins here: the stand-in
# refuses the roles named in MISSING, and a real run prints the providers whose role is still in the merged settings.
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/skills/cloud-box/scripts/terraform.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; export T
mkdir -p "$T/bin" "$T/project/m"
cat >"$T/bin/aws" <<'AWS'
#!/usr/bin/env bash
case "$*" in
  *get-object*) [ -f "$T/answer" ] || { echo "An error occurred (NoSuchKey)" >&2; exit 254; }; cp "$T/answer" "${@: -3:1}" ;;
  *put-object*) while [ "$1" != --body ]; do shift; done; cp "$2" "$T/answer" ;;
esac
AWS
cat >"$T/bin/terraform" <<'TERRAFORM'
#!/usr/bin/env bash
P=registry.terraform.io/hashicorp/aws
with_role() {  # the aliases in FOLDER whose role no override takes out
  for alias in "" two; do
    grep -q "role of <$alias>" "$1"/main.tf 2>/dev/null || continue
    awk -v a="$alias" '/^provider/ { n = "" } /^  alias = / { gsub(/"/, "", $3); n = $3 } /dynamic "assume_role"/ && n == a { f = 1 } END { exit f }' \
      "$1"/zzz_cloudbox_override.tf && echo "$alias"
  done
}
case "$*" in
  "version -json") echo '{"terraform_version":"1.9.0","provider_selections":{"'$P'":"6.0.0"}}' ;;
  init*) mkdir -p .terraform/modules; echo '{"Modules":[{"Key":"","Dir":"."},{"Key":"m","Dir":"m"}]}' >.terraform/modules/modules.json ;;
  graph*)
    for a in "" .two; do echo "\"[root] provider[\\\"$P\\\"]$a\" [label = \"x\"]"; done
    echo "\"[root] module.m.provider[\\\"$P\\\"].two\" [label = \"x\"]" ;;
  "providers schema -json") echo '{"provider_schemas":{"'$P'":{"provider":{"block":{"attributes":{"profile":{},"region":{}},"block_types":{"assume_role":{},"assume_role_with_web_identity":{},"endpoints":{"block":{"attributes":{"sts":{}}}}}}}}}}' ;;
  "validate -json") echo '{"valid":true,"diagnostics":[]}' ;;
  "state pull") [ ! -f "$T/state" ] || echo '{"resources":[{"mode":"managed","type":"aws_vpc"}]}' ;;
  "plan -json"*)
    echo plan >>"$T/plans"
    for dir in . m; do for alias in $(with_role $dir | sed 's/^$/-/'); do
      alias=${alias#-} address="$([ $dir = . ] || echo module.m.)provider[\"$P\"]${alias:+.}$alias"
      case " ${MISSING:-} " in *" $dir/$alias "*) jq -cn --arg a "$address" '{diagnostic:{severity:"error",address:$a,summary:"Cannot assume IAM Role",detail:"IAM Role (x) cannot be assumed.\n\napi error AccessDenied"}}' ;; esac
    done; done
    [ -z "${OTHER:-}" ] || jq -cn --arg o "$OTHER" '{diagnostic:{severity:"error",address:"x",summary:$o,detail:""}}' ;;
  *) for dir in . m; do with_role $dir | sed "s|^|WITH ROLE $dir/|"; done; echo RAN "$@"; exit "${CODE:-0}" ;;
esac
TERRAFORM
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH" HOME="$T/home" XDG_CACHE_HOME="$T/cache" AWS_ENDPOINT_URL=https://box.invalid
git init -q "$T/project"; cd "$T/project"
provider() { printf 'provider "aws" {\n  alias = "%s"\n  %s {\n    role_arn = "role of <%s>"\n  }\n}\n' "$1" "$2" "$1"; }
project() {  # project ROOT-BLOCKS MODULE-BLOCKS: a new one in a new Cloud Box
  printf '%s\n' "$1" >main.tf; printf '%s\n' "$2" >m/main.tf; rm -f "$T"/{answer,state,plans}
}
run() { code=0; out=$(env "$@" bash "$script" "${command:-plan}" 2>&1) || code=$?; plans=$(grep -c . "$T/plans" 2>/dev/null || true); plans=${plans:-0}; rm -f "$T/plans"; }
roles() { grep '^WITH ROLE' <<<"$out" | sed 's/^WITH ROLE //' | paste -sd' ' - || true; }
expect() {  # expect NAME ROLES PLANS [TEXT]
  if [ "$(roles)" = "$2" ] && [ "$plans" = "$3" ] && grep -qF -- "${4:-}" <<<"$out"; then echo "ok: $1"
  else echo "FAILED: $1: roles \"$(roles)\", $plans extra plans, exit $code:"; echo "$out"; exit 1; fi
}
both="$(printf 'provider "aws" {\n  assume_role {\n    role_arn = "role of <>"\n  }\n}\n'; provider two assume_role)"

project "$(printf 'data "x" "assume_role" {}\n# provider "aws" { assume_role {\nprovider "aws" {\n  region = "x"\n}\n')" ''
run A=1; expect "a project without assume_role gets no extra plan" '' 0; [ "$(grep -c . <<<"$out")" = 1 ] || { echo "FAILED: extra output: $out"; exit 1; }
project "$both" ''
run A=1; expect "a role that can be assumed is kept" './ ./two' 1 '.two keeps its assume_role'
project "$both" ''
run MISSING='./two'; expect "only the refused role goes" './' 2 '.two works in the Cloud Box'
project "$both" ''
run MISSING='./ ./two'; expect "all refused roles go, after one plan" '' 1
project "$both" "$(provider two 'dynamic "assume_role"')"
run MISSING='m/two'; expect "a module's own provider block is decided by itself" './ ./two' 2 'module.m.provider'

project "$both" ''; command=apply run MISSING='./ ./two'; touch "$T/state"
run A=1; expect "with resources, a role that appears later stays out" '' 0 DECIDE_ROLES_AGAIN
run DECIDE_ROLES_AGAIN=1; expect "until the user has it decided again" './ ./two' 1
run A=1; expect "a plan alone changes no decision" '' 0
command=apply run DECIDE_ROLES_AGAIN=1
run CODE=1; expect "with resources, a kept role is used without an extra plan, and a failure says what to do" './ ./two' 0 'cannot be assumed any more'
[ "$code" = 1 ] || { echo "FAILED: exit $code"; exit 1; }
project "$both" ''; touch "$T/state"
run A=1; expect "resources from before this check stay in the main account" '' 0

project "$both" ''
command=apply run OTHER='no matching share'; expect "another error stops, as it is, after one plan" '' 1 'no matching share'
[ "$code" = 1 ] && [ ! -f "$T/answer" ] || { echo "FAILED: exit $code or a saved answer"; exit 1; }
