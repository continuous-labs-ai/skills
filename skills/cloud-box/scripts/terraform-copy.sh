#!/usr/bin/env bash
# Makes a fresh copy of a Terraform project to use with a Cloud Box, and prints the folder to work in.
#   dir=$(bash terraform-copy.sh BOX_ID) && cd "$dir"   run it after use_box, in the folder you plan in
# The project stays as it is: Terraform never runs in it, and its own state and .terraform are not copied.
# The copy keeps its state in a bucket in the Cloud Box, so that a Snapshot saves the state too.
set -euo pipefail
stop() { echo "$1" >&2; exit 1; }

case "${AWS_ENDPOINT_URL:-}" in
  '' | *use-box-failed.invalid*) stop "This shell has no Cloud Box: run use_box first." ;;
esac
box=${1:?usage: terraform-copy.sh BOX_ID}
case "$AWS_ENDPOINT_URL" in *"$(tr '_[:upper:]' '-[:lower:]' <<<"$box")"*) ;; *) stop "This shell does not use $box: run use_box $box first." ;; esac
case "$PWD/" in *"/$box.terraform/"*) stop "This is the copy: run this in the project itself." ;; esac
[ -z "${TF_DATA_DIR:-}${TF_WORKSPACE:-}" ] || stop "Unset TF_DATA_DIR and TF_WORKSPACE first: they belong to a real deploy."
unset "${!TF_CLI_ARGS@}"   # they could add a real deploy's settings
version=$(terraform version -json | jq -r .terraform_version)
jq -en --arg v "$version" '$v | split(".") | map(tonumber? // 0) | .[0:2] >= [1, 6]' >/dev/null ||
  stop "Terraform $version cannot keep its state in a Cloud Box: use 1.6 or later."

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
folder=$(git rev-parse --show-prefix 2>/dev/null) || folder=
umask 077   # the copy can hold secrets, such as those in a .tfvars file
parent="${XDG_STATE_HOME:-$HOME/.local/state}/continuous/cloud-boxes"
[ -d "$parent" ] && [ ! -L "$parent" ] && [ -O "$parent" ] && [ -w "$parent" ] || parent=$(mktemp -d)
copy="$parent/$box.terraform"
rm -rf "$copy.old"
if [ -e "$copy" ]; then mv "$copy" "$copy.old"; fi
mkdir "$copy"
tar -C "$root" --exclude=.git --exclude=.terraform --exclude='*.tfstate*' -cf - . | tar -C "$copy" -xf -
chmod 700 "$copy"
cd "$copy/$folder"
# Keep the downloaded providers of the last copy.
if [ -d "$copy.old/$folder.terraform/providers" ]; then mkdir .terraform && mv "$copy.old/$folder.terraform/providers" .terraform/; fi
rm -rf "$copy.old"

bucket=cloud-box-terraform-state
s3() { aws --endpoint-url "$AWS_ENDPOINT_URL" --region us-east-1 s3api "$@" --bucket "$bucket"; }
s3 head-bucket >/dev/null 2>&1 || s3 create-bucket >/dev/null
# Terraform merges override files over the project in the order of their names, so this one must be the last.
cat >zzz_cloudbox_override.tf <<END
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
terraform init -input=false >&2
pwd
