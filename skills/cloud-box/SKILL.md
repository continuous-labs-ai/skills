---
name: cloud-box
description: Create, use, and delete Continuous Cloud Boxes (emulated AWS cloud platforms) and their Snapshots through the Continuous REST API. Use when a task needs an AWS environment to deploy or test against, when the user mentions Cloud Box, Cloud Box Snapshots, or Continuous, or when starting an environment from a saved Snapshot.
compatibility: Requires curl 7.76+, jq, network access to the Continuous API, and a Continuous API key in CONTINUOUS_API_KEY.
metadata:
  author: continuous-labs-ai
  version: "0.1.0"
---

# Cloud Box

A Cloud Box is an emulated cloud platform. An `aws` Cloud Box emulates an AWS account: AWS SDKs, the AWS CLI, Terraform, and other AWS tools work against it with the Cloud Box's own credential. A Snapshot captures a Cloud Box's state. New Cloud Boxes start from a Snapshot, usually within seconds, and restore what it captured.

## Setup

```bash
API="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
cb() { curl -sS --fail-with-body -H "Authorization: Bearer $CONTINUOUS_API_KEY" -H 'Content-Type: application/json' "$@"; }
RUN_ID="run-$(date +%s)-$RANDOM"   # tags everything this task creates; keep it for the whole task
use_box() {  # usage: use_box BOX_ID; points AWS tools in this shell at the Cloud Box
  local conn; conn=$(cb "$API/v1/cloudbox/$1" | jq -c .connection) || return 1
  unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_DEFAULT_PROFILE
  eval "$(jq -r '.env | to_entries[] | select(.key | test("^AWS_[A-Z0-9_]+$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn")"
  [ "$(aws --endpoint-url "$AWS_ENDPOINT_URL" sts get-caller-identity --query Account --output text)" = "$(jq -r .account_id <<<"$conn")" ] \
    || { echo "NOT the Cloud Box account: stop" >&2; return 1; }
}
```

- The API key resolves to one workspace, so no workspace header is needed. Never print it, log it, or write it to a file. If `CONTINUOUS_API_KEY` is not set, stop and ask the user to create a key in [the Continuous app](https://app.continuouslabs.ai) under **Settings**, then **API keys**, and set it in the environment. Do not ask them to paste it. See [Authentication](https://docs.continuouslabs.ai/api-reference/authentication).
- `cb` exits non-zero on an HTTP error and prints the `application/problem+json` body: `{"code": "...", "detail": "..."}`. Check every call. Use the stable `code` in your logic, and show `detail` to the user. See [Errors](https://docs.continuouslabs.ai/api-reference/errors).
- Build request bodies with `jq -n --arg`, never by pasting values into JSON strings.
- Shell state may not survive between your tool calls. Start each command with this block (set `RUN_ID` back to its first value), and write down the IDs you create (Cloud Boxes and Snapshots) as you go, so you can always clean them up.

## Pick a Snapshot

- **Starting fresh:** the catalog Snapshot named `aws` is an empty AWS account. The catalog is published by Continuous, so its names are fixed:

```bash
SNAPSHOT_ID=$(cb "$API/v1/cloudbox-snapshots?source=catalog&status=ready" \
  | jq -er 'first(.snapshots[] | select(.name == "aws")) | .id')
```

- **Starting from saved state:** pick a workspace Snapshot by its `metadata`, such as the commit it was built from. Never pick by name or by "newest" alone: names need not be unique, and other people save Snapshots in the same workspace. The `metadata` filter lists only the Snapshots whose metadata contains the given JSON object, newest first:

```bash
SNAPSHOT_ID=$(cb -G "$API/v1/cloudbox-snapshots" --data-urlencode status=ready --data-urlencode source=box \
  --data-urlencode "metadata=$(jq -cn --arg c "$COMMIT_SHA" '{commit: $c}')" --data-urlencode limit=1 \
  | jq -er '.snapshots[0].id // empty') || echo "no ready Snapshot for commit $COMMIT_SHA"
```

If nothing matches, tell the user. Do not fall back to another Snapshot unless they say so.

## Create a Cloud Box

```bash
CREATE_KEY="$RUN_ID-create"   # reuse this exact key if you retry this create
BOX_ID=$(cb -X POST "$API/v1/cloudbox" -H "Idempotency-Key: $CREATE_KEY" \
  -d "$(jq -n --arg s "$SNAPSHOT_ID" --arg r "$RUN_ID" '{snapshot_id: $s, name: $r, size: "small", metadata: {run: $r}}')" \
  | jq -er .cloudbox.id)
for i in $(seq 90); do
  STATUS=$(cb "$API/v1/cloudbox/$BOX_ID" | jq -r .status)
  [ "$STATUS" = running ] || [ "$STATUS" = stopped ] && break
  sleep 2
done
[ "$STATUS" = running ] || cb "$API/v1/cloudbox/$BOX_ID" | jq '{status, error}'
```

- `snapshot_id` is required. `size` is `small`, `medium`, or `large` (default `large`); start with `small` unless the work needs more. `name` and `metadata` are optional.
- A retry with the same `Idempotency-Key` returns the same Cloud Box instead of a second one.
- The create response also holds the credential. Read only the ID from it, as above.
- A Cloud Box usually runs within seconds. If it is not `running` after about 3 minutes, or it is `stopped`, report `error.code` and delete it.
- Running Cloud Boxes count against the workspace's quota, which other people share. Create only the Cloud Boxes the task needs, and never create them just to probe a limit. When the quota is full, create answers 429 `box_quota_exceeded`, whose `detail` names the limit and current usage: tell the user, and do not delete Cloud Boxes you did not create to make room. See [Quotas and limits](https://docs.continuouslabs.ai/api-reference/quotas).

## Use the Cloud Box

`GET /v1/cloudbox/{id}` returns `connection.env`: the environment variables that point AWS tools at this Cloud Box. `use_box` (from Setup) clears AWS settings already in the shell, exports these, and confirms you are in the Cloud Box's account. Run it before any AWS command, in the same shell:

```bash
use_box "$BOX_ID" && aws --endpoint-url "$AWS_ENDPOINT_URL" s3 ls
```

- The values include a secret. Never print `connection`, `credential`, or the environment, even while debugging. To inspect a Cloud Box, select non-secret fields only: `jq '{id, status, endpoint, error}'`.
- Older tools ignore `AWS_ENDPOINT_URL` for some services and send those calls to real AWS (seen as `InvalidClientTokenId`). The STS check above does not catch that. So pass the endpoint explicitly unless you know the tool reads the variable (AWS CLI v2.13+, current SDKs, Terraform AWS provider 5.x+): `aws --endpoint-url "$AWS_ENDPOINT_URL" ...`, or `endpoint_url=os.environ["AWS_ENDPOINT_URL"]` in boto3. For Terraform, make sure the provider block sets no `profile` or `assume_role`.
- S3 clients must use path-style addressing.
- The Cloud Box starts with `iam_enforcement` `enforce`: it refuses calls its caller's IAM policies do not allow, as AWS does.
- To call AWS's own hostnames (for example an API Gateway `execute-api` URL), use `connection.proxy` for that one command only. See [references/api.md](references/api.md).
- `use_box` looks the Cloud Box up each time it runs. If your commands run in separate shells, you may instead save its variables once to a file only you can read, in a directory of your own, and source that file at the start of each command:

```bash
BOX_DIR=$(mktemp -d) && (umask 077; cb "$API/v1/cloudbox/$BOX_ID" \
  | jq -r '.connection.env | to_entries[] | "export \(.key)=\(.value | @sh)"' > "$BOX_DIR/env")
. "$BOX_DIR/env" && aws --endpoint-url "$AWS_ENDPOINT_URL" s3 ls
```

## Work with what runs in the Cloud Box

A Cloud Box is an AWS account. From outside, you reach it in two ways:

- **Its AWS API**, through `connection` (`use_box`), for anything the AWS CLI or SDKs can do.
- **Its public addresses**, one per internet-facing load balancer: `https://box-<box id>-<load balancer name>.<cell>.web.continuouslabs.app`, where `<cell>` is the one in the Cloud Box's `console_url`.

What else is reachable from outside depends on how the resources in the Cloud Box are configured, as in any AWS account.

- **Reach what isn't exposed from inside.** If a resource you need has no public address, don't change its configuration just to reach it. Run a short task inside the Cloud Box that can reach it, for example `aws ecs run-task` with the network configuration of a service that already does, and read its output from CloudWatch Logs.
- **Diagnose with the Cloud Box's own signals:** service events, stopped tasks' reasons, and CloudWatch Logs, as you would in an AWS account.
- **Wait with a bound.** When you start something that takes time, check that it started, then wait with the AWS CLI's waiters or a loop with a maximum count that stops on errors.

## Save a Snapshot

Save a running Cloud Box so later Cloud Boxes can start from its state. Tag the Snapshot with metadata you will look it up by later, such as the commit it was built from:

```bash
SAVED_SNAPSHOT_ID=$(cb -X POST "$API/v1/cloudbox/$BOX_ID/snapshot" -H "Idempotency-Key: $RUN_ID-save" \
  -d "$(jq -n --arg c "$COMMIT_SHA" '{name: "build-\($c)", metadata: {commit: $c}}')" | jq -er .id)
for i in $(seq 90); do
  SNAP_STATUS=$(cb "$API/v1/cloudbox-snapshots/$SAVED_SNAPSHOT_ID" | jq -r .status)
  [ "$SNAP_STATUS" != creating ] && break
  sleep 2
done
```

It is `ready` within seconds, or `failed` with `error`. The Snapshot outlives the Cloud Box and is visible to everyone in the workspace, so do not save a Cloud Box that holds secrets you put there. To change its name or metadata, `PATCH /v1/cloudbox-snapshots/{id}`.

## Clean up

Delete every Cloud Box you create when the task is done, including after a failure. Delete it last, after your checks have passed, so you do not need to start another one to retry a step. A Cloud Box keeps running, and its credential stays valid, until it is deleted:

```bash
cb -X DELETE "$API/v1/cloudbox/$BOX_ID" && echo deleted   # works in any status
```

- A delete that succeeds returns 204 with no body, and `cb` exits 0. That is the confirmation: you do not need to read the Cloud Box or Snapshot again.

- Delete Cloud Boxes and Snapshots by the IDs you created. If you lost an ID, find your Cloud Boxes by your run tag: `cb -G "$API/v1/cloudbox" --data-urlencode "metadata={\"run\":\"$RUN_ID\"}"`.
- Deleting a Cloud Box keeps its Snapshots. Delete a Snapshot only when it is one you saved and the user does not want to keep it: `cb -X DELETE "$API/v1/cloudbox-snapshots/$SAVED_SNAPSHOT_ID"`.
- Deleting a Snapshot returns 409 `cloudbox_snapshot_in_use` while any Cloud Box started from it exists. Catalog Snapshots cannot be deleted (403).
- Never delete Cloud Boxes or Snapshots you did not create unless the user asks.

## More

[references/api.md](references/api.md) lists every call this skill uses, with fields, statuses, and error codes.
