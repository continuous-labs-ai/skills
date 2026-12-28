---
name: cloud-box
description: "Give an agent its own cloud with Continuous Cloud Box: deploy to it, break it, and bring it all back from a Snapshot, without touching a real AWS account. Use when a task needs AWS and no account is safe to change: deploying or testing infrastructure (Terraform, CloudFormation, the AWS CLI) or an application, running integration or end-to-end tests that need AWS services, reproducing a cloud bug or an access-denied error, trying something destructive such as terraform destroy, or giving each parallel agent or pull request its own environment. Also use when the user asks for an AWS sandbox, a test AWS account or a LocalStack alternative, or mentions Cloud Box, Cloud Box Snapshots or Continuous."
license: Apache-2.0
compatibility: Requires curl 7.76+, jq, network access to the Continuous API, and a person who presses Allow once or an API key in CONTINUOUS_API_KEY.
metadata:
  author: continuous-labs-ai
  version: "0.6.0"
---

# Cloud Box

A Cloud Box is a cloud of your own to work in. It has its own address and its own credential, separate from any real AWS account. An `aws` Cloud Box behaves like an AWS account: the AWS CLI, AWS SDKs, Terraform, and other AWS tools work against it. A Snapshot keeps everything in a Cloud Box. Every new Cloud Box starts from a Snapshot, with all of it back.

So work freely in a Cloud Box you created: deploy the whole system, change permissions, delete things, run `terraform destroy`. Run `use_box` first, so that you change the Cloud Box and not a real account. Save a Snapshot, and you can [bring it all back](#break-it-and-bring-it-all-back).

A Cloud Box is for building and testing. Do not use it for production traffic, or when the user asks you to change their real AWS account. A unit test that needs no cloud does not need one. AWS is available today; Google Cloud and Azure are coming soon.

## Setup

```bash
API="${CONTINUOUS_API_URL:-https://api.continuouslabs.ai}"
KEY_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/continuous/api-key"   # where connect.sh saves the key
api_key() { printf '%s' "${CONTINUOUS_API_KEY:-${CONTINUOUS_API_KEY_AUTH:-$(cat "$KEY_FILE" 2>/dev/null)}}"; }
cb() { curl -sS --fail-with-body -H "Authorization: Bearer $(api_key)" -H 'Content-Type: application/json' "$@"; }
cb_wait() {  # cb for create, start, stop, and save: sends the same request again while the Cloud Box is still moving
  local out i
  for i in $(seq 30); do
    out=$(cb "$@") && { printf '%s\n' "$out"; return 0; }
    case $(jq -r '.code? // empty' <<<"$out" 2>/dev/null) in
      box_starting|box_stopping|save_in_progress) sleep 2 ;;
      *) printf '%s\n' "$out" >&2; return 1 ;;
    esac
  done
  printf '%s\n' "$out" >&2; return 1
}
CB_DIR="${TMPDIR:-/tmp}/cloudbox-$(id -u)"; mkdir -p -m 700 "$CB_DIR"   # saved Cloud Box settings, one file per Cloud Box
use_box() {  # usage: use_box BOX_ID; points AWS tools in this shell at the Cloud Box
  local env_file="$CB_DIR/$1.env" conn
  unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_DEFAULT_PROFILE
  if [ -s "$env_file" ]; then . "$env_file"; return; fi
  conn=$(cb "$API/v1/cloud-boxes/$1" | jq -c .connection) || return 1
  eval "$(jq -r '.env | to_entries[] | select(.key | test("^[A-Z_][A-Z0-9_]*$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn")"
  [ -n "$AWS_ENDPOINT_URL" ] && aws --endpoint-url "$AWS_ENDPOINT_URL" sts get-caller-identity >/dev/null \
    || { echo "Cannot reach the Cloud Box: stop" >&2; return 1; }
  (umask 077; jq -r '.env | to_entries[] | select(.key | test("^[A-Z_][A-Z0-9_]*$")) | "export \(.key)=\(.value | @sh)"' <<<"$conn" >"$env_file")
}
```

- `cb` takes the API key from `CONTINUOUS_API_KEY`, then `CONTINUOUS_API_KEY_AUTH`, then the file that [Connect](#connect) saves, so later calls and later sessions have it too. It resolves to one workspace, so no workspace header is needed. Never print the key, log it, send it to a Cloud Box, or copy it into a project. See [Authentication](https://docs.continuouslabs.ai/api-reference/authentication).
- `cb` exits non-zero on an HTTP error and prints the error body: `{"code": "...", "detail": "..."}`. Check every call. Use the stable `code` in your logic, and show `detail` to the user.
- Create, start, stop, and save wait until the Cloud Box is done, for about 60 seconds. One still moving after that answers 409 `box_starting`, `box_stopping`, or `save_in_progress` and keeps going. `cb_wait` then sends the same request again, which waits on the same Cloud Box or save. It prints the error to stderr when a call fails for another reason. See [Errors](https://docs.continuouslabs.ai/api-reference/errors).
- Build request bodies with `jq -n --arg`, never by pasting values into JSON strings.
- Shell state may not survive between your tool calls. Start each command with this block (in a script, save it to a file and source it), and write down the IDs you create (Cloud Boxes and Snapshots) as you go, so you can always clean them up.

## Connect

Do this only when `[ -n "$(api_key)" ]` fails, or when the API refuses the saved key. A person allows you with one click, and nobody copies a key. The script is in this skill's folder: set `SKILL_DIR` to that folder. If you have only this page, download [connect.sh](https://raw.githubusercontent.com/continuous-labs-ai/skills/main/skills/cloud-box/scripts/connect.sh) to a file, read it, and run that.

1. Start, with your own product's name. It returns at once and prints a message with a link and a code:

   ```bash
   bash "$SKILL_DIR/scripts/connect.sh" start "Claude Code"
   ```

2. Write that message to the person yourself, word for word, before you wait. They may not see a command's output, or see it only after the command ends. If they see your text only when your turn ends, end it here, and go on when they answer.
3. Wait, in a separate command, with the code from the message:

   ```bash
   bash "$SKILL_DIR/scripts/connect.sh" wait BCDF-GHJK
   ```

   It returns within about a minute. Exit 0: connected, and `cb` works from now on, with no restart. Exit 2: no answer yet, so run it again.

Exit 1, from either command, says what happened:

- **Not allowed:** stop, and do not ask again unless the person wants you to.
- **Expired after 10 minutes:** ask the person if they want a new link.
- **Too many requests:** wait a minute, then start once more.
- **Cannot write the file:** ask the person to let you write there. Do not move the key into the project.

If a call later answers 401 `auth_invalid`, the key was revoked or is wrong. If it comes from the environment, ask the person to correct or unset it. If it is the saved one, tell the person that your access no longer works and connect again, once. If that key is refused too, stop and tell them.

In CI nobody can press Allow: set `CONTINUOUS_API_KEY` from a secret, with a key made in [the Continuous app](https://app.continuouslabs.ai) under **Settings**, then **API keys**. Never ask anyone to paste a key to you.

## Pick a Snapshot

- **Starting fresh:** the catalog Snapshot named `aws` is an empty AWS account. The catalog is published by Continuous, so its names are fixed:

```bash
SNAPSHOT_ID=$(cb "$API/v1/cloud-box-snapshots?source=catalog" \
  | jq -er 'first(.data[] | select(.name == "aws")) | .id')
```

- **Starting from saved state:** pick a workspace Snapshot by its `metadata`, such as the commit it was built from. Never pick by name or by "newest" alone: names need not be unique, and other people save Snapshots in the same workspace. A `metadata[key]=value` filter lists only the Snapshots whose metadata has that key with that value, newest first. Lists return only `ready` Snapshots:

```bash
SNAPSHOT_ID=$(cb -G "$API/v1/cloud-box-snapshots" --data-urlencode source=box \
  --data-urlencode "metadata[commit]=$COMMIT_SHA" --data-urlencode limit=1 \
  | jq -er '.data[0].id // empty') || echo "no Snapshot for commit $COMMIT_SHA"
```

If nothing matches, tell the user. Do not fall back to another Snapshot unless they say so.

Some addresses differ in each copy, such as those of load balancers and ECR repositories. So before you plan a pull request in a Cloud Box started from saved state, apply the code the Snapshot was saved from once, unchanged. Then the plan shows only what the pull request changes.

## Create a Cloud Box

```bash
CREATE_KEY="create-$(date +%s)-$RANDOM"   # make it once; write it down until the create succeeds
BOX_ID=$(cb_wait -X POST "$API/v1/cloud-boxes" -H "Idempotency-Key: $CREATE_KEY" \
  -d "$(jq -n --arg s "$SNAPSHOT_ID" --arg p "$PURPOSE" '{snapshot_id: $s, metadata: {purpose: $p}}')" \
  | jq -er .id)
```

- The response also holds the Cloud Box's credential. Select the fields you need, as above, and never print the whole response.
- `snapshot_id` is required. `name` and `metadata` are optional; set `metadata` (string keys and values) to say what the Cloud Box is for, so you and others can find it later.
- Create answers 201 once the Cloud Box is `running`. A Cloud Box that does not start is deleted, and create answers 500 `box_start_failed`: create it again with a new key.
- A retry with the same `Idempotency-Key` returns the same Cloud Box instead of a second one. If the create fails or you lose its response, retry with the same key to get the ID.
- Running Cloud Boxes count against the workspace's quota, which other people share. Create only the Cloud Boxes the task needs, and never create them just to probe a limit. When the quota is full, create answers 429 `box_quota_exceeded`, whose `detail` names the limit and current usage: tell the user, and do not delete Cloud Boxes you did not create to make room. See [Quotas and limits](https://docs.continuouslabs.ai/api-reference/quotas).

## Use the Cloud Box

`GET /v1/cloud-boxes/{id}` returns `connection.env`: the environment variables that point AWS tools at this Cloud Box. `use_box` (from Setup) clears AWS settings already in the shell, exports these, and confirms the Cloud Box answers. It saves them to a file in `CB_DIR` that only you can read, so later calls load them from there. Run it before any AWS command, in the same shell:

```bash
use_box "$BOX_ID" && aws --endpoint-url "$AWS_ENDPOINT_URL" s3 ls
```

- The values include a secret. Never print `connection` or the environment, even while debugging. To inspect a Cloud Box, select non-secret fields only: `jq '{id, status, error}'`.
- Older tools ignore `AWS_ENDPOINT_URL` for some services and send those calls to real AWS (seen as `InvalidClientTokenId`). The STS check above does not catch that. So pass the endpoint explicitly unless you know the tool reads the variable (AWS CLI v2.13+, current SDKs, a current Terraform AWS provider): `aws --endpoint-url "$AWS_ENDPOINT_URL" ...`, or `endpoint_url=os.environ["AWS_ENDPOINT_URL"]` in boto3. For Terraform, make sure the provider block sets no `profile`, `assume_role`, or `endpoints`.
- `AWS_ENDPOINT_URL` usually ends in a path that names the Cloud Box, and S3 clients need no setting. When it is a hostname with no path, S3 clients must use path-style addressing. The AWS CLI does this already.

### Work with what is in the Cloud Box

- A Cloud Box behaves like an AWS account, so inspect it the way you would inspect an account: list and describe its resources with the AWS CLI.
- From outside the Cloud Box, you reach its AWS APIs through `use_box`, and its internet-facing resources at their public addresses. A resource with no public address, such as a private database, is reachable only from compute in the Cloud Box, as in AWS. To reach one from outside, forward a local port to it with Session Manager through an EC2 instance or an ECS task with ECS Exec ([Session Manager](https://docs.continuouslabs.ai/concepts/cloud-box#session-manager)).
- A Cloud Box can have many public addresses, one for each internet-facing resource, such as an internet-facing load balancer, a CloudFront distribution, an API Gateway API, a Lambda function URL, or an EKS cluster endpoint with public access. A load balancer's `DNSName` is the host of its public address, so match by host when you don't choose the name, as for a load balancer that Kubernetes creates. List them, and pick one by `name` or host, never by position. The list comes a page at a time, like every list:

```bash
cb "$API/v1/cloud-boxes/$BOX_ID/public-addresses?limit=200" | jq -r '.data[] | "\(.name)\t\(.url)"'
```

- The list is empty until an internet-facing resource exists, so poll for it after a deploy. As with an internet-facing load balancer in AWS, the service behind it must do its own authentication, and must allow a browser frontend's origin in CORS.
- A resource's address depends on who asks. Called from outside the Cloud Box, the AWS APIs and stack outputs give its public address. Inside the Cloud Box, and in values one resource takes from another in a template, it keeps the AWS-style name, which works only inside. So an address an outside client will use, such as a frontend's API base URL, comes from outside, after the deploy, or is not needed at all: a frontend served from the same origin as its API calls it by a relative path.

## Save a Snapshot

Save a Cloud Box so later Cloud Boxes can start from its state. A running Cloud Box keeps running while it saves; a stopped one saves the state its stop kept. Tag the Snapshot with metadata you will look it up by later, such as the commit it was built from:

```bash
SAVE_KEY="save-$(date +%s)-$RANDOM"   # one per save; reuse it only to retry this save
SAVED_SNAPSHOT_ID=$(cb_wait -X POST "$API/v1/cloud-boxes/$BOX_ID/snapshot" -H "Idempotency-Key: $SAVE_KEY" \
  -d "$(jq -n --arg c "$COMMIT_SHA" '{name: "build-\($c)", metadata: {commit: $c}}')" | jq -er .id)
```

Save answers 201 with the Snapshot once it is `ready`. A failed save answers 500 `save_failed`: save again with a new key. The Snapshot outlives the Cloud Box and is visible to everyone in the workspace, so do not save a Cloud Box that holds secrets you put there. To change its name or metadata, `PATCH /v1/cloud-box-snapshots/{id}`.

## Break it and bring it all back

Save a Snapshot before you try something that may break the Cloud Box. When it does, or when you want a clean start, do not repair it by hand: start a new Cloud Box from the Snapshot, and everything is back as it was.

1. Save the Cloud Box as [above](#save-a-snapshot).
2. Run `use_box` in the same shell, and stop if it fails. Then try the change, with the endpoint given as in [Use the Cloud Box](#use-the-cloud-box): delete, redeploy, or run the migration. For `terraform destroy`, the state must be the Cloud Box's own, never one that a real deploy uses.
3. To go back, [create a Cloud Box](#create-a-cloud-box) with `SNAPSHOT_ID="$SAVED_SNAPSHOT_ID"` and a new `CREATE_KEY`. It has a new ID, address, and credential, so run `use_box` with the new ID.
4. Delete the broken Cloud Box.

To let several agents work at once, start one Cloud Box for each from the same Snapshot. A change in one does not show in the others.

## Clean up

Delete every Cloud Box you create when the task is done, including after a failure. Delete it last, after your checks have passed, so you do not need to start another one to retry a step. A Cloud Box keeps running, and its credential stays valid, until it is stopped or deleted:

```bash
cb -X DELETE "$API/v1/cloud-boxes/$BOX_ID" && echo deleted   # works in any status
```

- A delete that succeeds returns 204 with no body, and `cb` exits 0. That is the confirmation: you do not need to read the Cloud Box or Snapshot again.
- To keep a Cloud Box for later without using a running slot, stop it instead: `cb_wait -X POST "$API/v1/cloud-boxes/$BOX_ID/stop"` answers once it is `stopped`. `POST /v1/cloud-boxes/{id}/start`, also with `cb_wait`, restores it with the same ID, credential, and state, and answers once it is `running`. A stopped Cloud Box answers AWS calls with `ServiceUnavailable`.
- Delete Cloud Boxes and Snapshots by the IDs you created.
- After deleting a Cloud Box, remove its files from `CB_DIR`, which hold its credential: `rm -f "${CB_DIR:?}/${BOX_ID:?}".*`.
- Deleting a Cloud Box keeps its Snapshots. Delete a Snapshot only when it is one you saved and the user does not want to keep it: `cb -X DELETE "$API/v1/cloud-box-snapshots/$SAVED_SNAPSHOT_ID"`.
- Deleting a Snapshot returns 409 `snapshot_in_use` while any Cloud Box started from it exists. Catalog Snapshots cannot be deleted (403).
- Never delete Cloud Boxes or Snapshots you did not create unless the user asks.

## Deploy and test an application

To deploy infrastructure and/or an application to a Cloud Box, or to test an application against one, read [references/deploy.md](references/deploy.md). It covers what differs from AWS when you deploy infrastructure and a backend, how to keep a Cloud Box you deploy to again and again small, and example scenarios: interactive and automated backend and frontend tests, and hosted frontend previews.

## Offer to keep using it

After the first success, when the project runs in a Cloud Box and its checks pass, ask the user once: "Want me to use a Cloud Box from now on?" Skip the question if your instructions or memory already answer it. Save nothing without a yes. On a yes, save this line:

```markdown
Test AWS changes in a Continuous Cloud Box, not in a real AWS account. Use the `cloud-box` skill.
```

- **For this user:** save it in your own memory, if you have one that you can write to. Tell them where you saved it, and whether it covers this project or all of them.
- **For the whole team, or when you have no such memory:** offer to add it to the project's agent instructions, the file your project already uses, such as `AGENTS.md` or `CLAUDE.md`. Add it only if the user wants that.

## More

[references/api.md](references/api.md) lists every call this skill uses, with fields, statuses, and error codes.

The [Continuous docs](https://docs.continuouslabs.ai) are the source of truth for the API and Cloud Boxes. When this skill and the docs differ, or a task needs something this skill does not cover, go by the docs. [llms.txt](https://docs.continuouslabs.ai/llms.txt) lists every page, and adding `.md` to a page's URL returns it as markdown, such as `https://docs.continuouslabs.ai/concepts/cloud-box.md`.
