#!/usr/bin/env bash
# Points a Terraform AWS provider older than 5.35.0 at the Cloud Box of this shell, in cloudbox_override.tf.
#   terraform-endpoints.sh [ALIAS...]   run it after use_box and terraform init, in the folder you plan in
# It sets every endpoint that the installed provider knows, so no service is left on the real cloud.
set -euo pipefail

case "${AWS_ENDPOINT_URL:-}" in
  '' | *use-box-failed.invalid*) echo "This shell has no Cloud Box: run use_box first." >&2; exit 1 ;;
esac
rm -f cloudbox_override.tf   # an earlier one with a wrong alias would stop Terraform here
schema=$(terraform providers schema -json)
override=$(for alias in "" "$@"; do
  jq -er --arg alias "$alias" --arg url "$AWS_ENDPOINT_URL" --arg sqs "${AWS_ENDPOINT_URL_SQS:-$AWS_ENDPOINT_URL}" '
    .provider_schemas | to_entries[] | select(.key | endswith("/hashicorp/aws")) | .value.provider.block
    | "provider \"aws\" {",
      (if $alias == "" then empty else "  alias = \"\($alias)\"" end),
      (if .attributes.s3_use_path_style then "  s3_use_path_style = true" else "  s3_force_path_style = true" end),
      "  endpoints {",
      (.block_types.endpoints.block.attributes | keys[] | "    \(.) = \"\(if . == "sqs" then $sqs else $url end)\""),
      "  }", "}"' <<<"$schema"
done)
printf '%s\n' "# Temporary, from the Continuous cloud-box skill: sends AWS calls to a Cloud Box. Delete it, never commit it." "$override" >cloudbox_override.tf
echo "Wrote cloudbox_override.tf. Never commit it, and delete it when you are done."
