#!/usr/bin/env bash
# Which providers keep their assume_role in terraform.sh, and what its copy has of the project's git. Terraform and the AWS CLI are stand-ins here: Terraform prints
# the providers whose role is still in the merged settings.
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
  show) echo "GIT $(git describe --tags --dirty) $(git branch --show-current) $(git remote get-url origin)"
    git commit -q --allow-empty -m x; git push -q origin HEAD:pushed 2>/dev/null || git push -q "$T/remote" HEAD:pushed 2>/dev/null || echo NOT PUSHED ;;
  *) for dir in . m; do with_role $dir | sed "s|^|WITH ROLE $dir/|"; done; echo RAN "$@" ;;
esac
TERRAFORM
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH" HOME="$T/home" XDG_CACHE_HOME="$T/cache" AWS_ENDPOINT_URL=https://box.invalid
git init -q "$T/project"; cd "$T/project"
provider() { printf 'provider "aws" {\n  alias = "%s"\n  %s {\n    role_arn = "role of <%s>"\n  }\n}\n' "$1" "$2" "$1"; }
project() {  # project ROOT-BLOCKS MODULE-BLOCKS: a new one in a new Cloud Box
  printf '%s\n' "$1" >main.tf; printf '%s\n' "$2" >m/main.tf; rm -f "$T"/{answer,state}
}
run() { out=$(env "$@" 2>&1) || true; }   # run [NAME=VALUE] bash "$script" COMMAND
roles() { grep '^WITH ROLE' <<<"$out" | sed 's/^WITH ROLE //' | paste -sd' ' - || true; }
expect() {  # expect NAME ROLES TEXT
  if [ "$(roles)" = "$2" ] && grep -qF -- "$3" <<<"$out"; then echo "ok: $1"
  else echo "FAILED: $1: roles \"$(roles)\":"; echo "$out"; exit 1; fi
}
root=$(printf 'provider "aws" {\n  assume_role {\n    role_arn = "role of <>"\n  }\n}\nprovider "aws" {\n  alias = "two"\n  region = "x"\n}')

project "$(printf 'data "x" "assume_role" {}\n# provider "aws" { assume_role {\nprovider "aws" {\n  region = "x"\n}')" ''
run KEEP_ROLES=1 bash "$script" plan; expect "a project without assume_role is not affected" '' 'RAN plan'
[ "$out" = "RAN plan" ] || { echo "FAILED: more output: $out"; exit 1; }

project "$root" "$(provider two 'dynamic "assume_role"')"
run bash "$script" apply; expect "by default every role goes" '' 'Provider aws works in'
expect "and each provider is named" '' 'Provider module.m.aws.two works in'
! grep -qF 'Provider aws.two' <<<"$out" || { echo "FAILED: names a provider without a role: $out"; exit 1; }
run KEEP_ROLES=1 bash "$script" apply; expect "nothing was made, so the choice is still free" './ m/two' 'RAN apply'
mv m/main.tf m/kept; echo '{"provider": {"aws": {"alias": "two", "assume_role": {}}}}' >m/main.tf.json
run bash "$script" plan; expect "a role in a .tf.json file counts, also without a .tf file beside it" '' 'Provider module.m.aws.two works in'
rm m/main.tf.json; mv m/kept m/main.tf
touch "$T/state"
run bash "$script" plan; expect "with resources, the other choice stops" '' 'Run it with KEEP_ROLES=1'
run KEEP_ROLES=1 bash "$script" plan; expect "and the same one goes on" './ m/two' 'RAN plan'
rm "$T/answer"
run KEEP_ROLES=1 bash "$script" plan; expect "resources from before this choice count as made without roles" '' 'Run it without KEEP_ROLES=1'
run bash "$script" plan; expect "and go on that way" '' 'RAN plan'

project 'provider "aws" {}' ''
export GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@b.invalid GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@b.invalid
git init -q --bare "$T/remote"
for file in one two old.tfstate; do echo $file >$file; git add -A; git commit -qm $file; done
git tag v1; git push -q "$T/remote" HEAD:main; git clone -q --depth 1 -b main "file://$T/remote" "$T/shallow"
in_copy() {  # in_copy NAME FOLDER URL TEXT: what a command in the copy of FOLDER sees, and what it leaves in FOLDER
  cd "$2"; git config remote.origin.url "$3"
  local before; before=$(git rev-parse HEAD; git status --porcelain; git ls-files -v; git for-each-ref)
  run bash "$script" show; expect "$1" '' "$4"; expect "and cannot push" '' 'NOT PUSHED'
  [ "$before" = "$(git rev-parse HEAD; git status --porcelain; git ls-files -v; git for-each-ref)" ] || { echo "FAILED: $1: the project changed"; exit 1; }
}
branch=$(git branch --show-current)
git update-index --split-index
in_copy "the copy has the project's tag, branch and remote" "$T/project" https://user:token@git.invalid/a/b "GIT v1 $branch https://git.invalid/a/b"
export GIT_INDEX_FILE="$T/project/.git/index"
in_copy "also from a git hook" "$T/project" "$T/remote" "GIT v1 $branch $T/remote"
unset GIT_INDEX_FILE
git worktree add -q -b side "$T/worktree"
in_copy "also from a worktree" "$T/worktree" "$T/remote" "GIT v1 side $T/remote"
git checkout -q --detach
in_copy "and from a commit without a branch" "$T/worktree" "$T/remote" "GIT v1  $T/remote"
cd "$T/shallow"; git tag v1; git checkout -q -b ci
in_copy "and from a shallow clone" "$T/shallow" "$T/remote" "GIT v1 ci $T/remote"
