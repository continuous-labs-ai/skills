---
name: cloud-box
description: Create, use, and delete Continuous Cloud Boxes (emulated AWS cloud platforms) and their Snapshots through the Continuous REST API. Use when a task needs an AWS environment to deploy or test against, when the user mentions Cloud Box, Cloud Box Snapshots, or Continuous, or when starting an environment from a saved Snapshot.
compatibility: Requires curl, jq, network access to the Continuous API, and a Continuous API key in CONTINUOUS_API_KEY.
metadata:
  author: continuous-labs-ai
  version: "0.1.0"
---

# Cloud Box

A Cloud Box is an emulated cloud platform. An `aws` Cloud Box answers the AWS APIs, so AWS SDKs, the AWS CLI, Terraform, and other AWS tools work against it with its own credential. A Snapshot captures a Cloud Box's state. New Cloud Boxes start from a Snapshot, usually within seconds, and restore what it captured.

## Setup

```bash
API="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
cb() { curl -sS -H "Authorization: Bearer $CONTINUOUS_API_KEY" -H 'Content-Type: application/json' "$@"; }
```

- The API key carries its workspace. Never print it, log it, or write it to a file.
- If `CONTINUOUS_API_KEY` is not set, stop and ask the user for it. Do not guess.
- Errors are JSON: `{"code": "...", "detail": "..."}`. Branch on `code`, show `detail` to the user.

## Find a Snapshot

List the Snapshots a Cloud Box can start from, newest first:

```bash
cb "$API/v1/cloudbox-snapshots?status=ready" | jq '.snapshots[] | {id, name, source, metadata, created_at}'
```

- `source=catalog` gives the Snapshots Continuous publishes. The catalog Snapshot named `aws` is an empty AWS account.
- `source=box` gives the Snapshots saved in this workspace. `source_box_id=<box_id>` narrows to those saved from one Cloud Box.
- Pick Snapshots by `metadata`, not by name or "newest": names need not be unique. The list has no metadata filter, so filter with jq and follow `next_cursor` (pass it back as `cursor=`) until it is null:

```bash
find_snapshot() {  # usage: find_snapshot '<jq condition on .metadata>'
  local cursor="" page id
  while :; do
    page=$(cb -G "$API/v1/cloudbox-snapshots" --data-urlencode status=ready --data-urlencode source=box \
      ${cursor:+--data-urlencode "cursor=$cursor"})
    id=$(jq -r "first(.snapshots[] | select(.metadata != null and ($1)) | .id) // empty" <<<"$page")
    [ -n "$id" ] && { echo "$id"; return; }
    cursor=$(jq -r '.next_cursor // empty' <<<"$page"); [ -n "$cursor" ] || return 1
  done
}
SNAPSHOT_ID=$(find_snapshot '.metadata.commit == "'"$COMMIT_SHA"'"')
```

## Create a Cloud Box

```bash
CREATE_KEY="create-$(date +%s)-$RANDOM"   # keep it: reuse it if you retry this create
BOX=$(cb -X POST "$API/v1/cloudbox" -H "Idempotency-Key: $CREATE_KEY" \
  -d "{\"snapshot_id\": \"$SNAPSHOT_ID\", \"name\": \"my-task\", \"size\": \"small\", \"metadata\": {\"purpose\": \"my-task\"}}")
BOX_ID=$(jq -r .cloudbox.id <<<"$BOX")
```

- `snapshot_id` is required. `size` is `small`, `medium`, or `large` (default `large`). `name` and `metadata` are optional.
- Send an `Idempotency-Key` and reuse it if you retry the same create. A retry then returns the same Cloud Box instead of a second one.
- The response is `{"cloudbox": {...}, "credential": {...}}` with status `starting`. Poll until `running`, usually a few seconds:

```bash
for i in $(seq 60); do
  STATUS=$(cb "$API/v1/cloudbox/$BOX_ID" | jq -r .status)
  [ "$STATUS" = running ] && break
  [ "$STATUS" = stopped ] && { cb "$API/v1/cloudbox/$BOX_ID" | jq .error; break; }
  sleep 2
done
```

If it stops instead, `error.code` says why (for example `box_quota_exceeded`).

## Use the Cloud Box

`GET /v1/cloudbox/{id}` returns `connection.env`: the environment variables that point AWS tools at this Cloud Box (`AWS_ENDPOINT_URL`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`, and others). Export them in the shell that runs the AWS tools:

```bash
eval "$(cb "$API/v1/cloudbox/$BOX_ID" | jq -r '.connection.env | to_entries[] | "export \(.key)=\(.value | @sh)"')"
aws sts get-caller-identity
```

- The values include a secret. Export them; never print `connection`, `credential`, or the environment, even while debugging. To inspect a Cloud Box, select only non-secret fields, for example `jq '{id, status, endpoint, error}'`.
- Tools read `AWS_ENDPOINT_URL` only in recent versions (AWS CLI v2.13+, current SDKs, Terraform AWS provider 5.x+). If a call reaches real AWS instead, for example `InvalidClientTokenId` or a `*.amazonaws.com` host in the error, pass the endpoint explicitly: `aws --endpoint-url "$AWS_ENDPOINT_URL" sqs list-queues`.
- S3 clients must use path-style addressing (`connection.s3_force_path_style` is always true).
- `connection.account_id` and `connection.region` give the account and default region.
- To call AWS's own hostnames (for example an API Gateway `execute-api` URL), use `connection.proxy`. See [references/api.md](references/api.md).

## Save a Snapshot

Save a running Cloud Box so later Cloud Boxes can start from this state. Tag it with metadata you can find it by later, such as the commit it was built from:

```bash
SAVE_KEY="save-$(date +%s)-$RANDOM"
SNAP=$(cb -X POST "$API/v1/cloudbox/$BOX_ID/snapshot" -H "Idempotency-Key: $SAVE_KEY" \
  -d "{\"name\": \"build-$COMMIT_SHA\", \"metadata\": {\"commit\": \"$COMMIT_SHA\"}}")
SNAPSHOT_ID=$(jq -r .id <<<"$SNAP")
```

It returns status `creating`. Poll `GET /v1/cloudbox-snapshots/{id}` until `ready` (usually seconds), or `failed` with `error`. The Snapshot outlives the Cloud Box it was saved from. To change its name or metadata later, `PATCH /v1/cloudbox-snapshots/{id}`.

## Delete

Delete every Cloud Box you create when the task is done, including after a failure:

```bash
cb -X DELETE "$API/v1/cloudbox/$BOX_ID"            # 204; works in any status
cb -X DELETE "$API/v1/cloudbox-snapshots/$SNAPSHOT_ID"  # 204
```

- Deleting a Cloud Box keeps its Snapshots.
- Deleting a Snapshot returns 409 `cloudbox_snapshot_in_use` while any Cloud Box started from it exists. Delete those Cloud Boxes first, but only ones you created.
- Catalog Snapshots cannot be deleted (403).
- Never delete Cloud Boxes or Snapshots you did not create unless the user asks. Find yours with `GET /v1/cloudbox?metadata={"purpose":"my-task"}` (URL-encode the JSON).

## More

[references/api.md](references/api.md) lists every call this skill uses, the fields, statuses, and error codes.
