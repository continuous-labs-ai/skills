# Cloud Box API reference

Base URL: `https://api.continuouslabs.ai`. Every request sends `Authorization: Bearer $CONTINUOUS_API_KEY`. Request and response bodies are JSON. Errors are `application/problem+json`: `{"code": "...", "detail": "..."}`.

## Calls

| Call | Does |
| --- | --- |
| `GET /v1/cloudbox-snapshots` | List Snapshots, newest first. Query: `status`, `source` (`catalog` or `box`), `source_box_id`, `type`, `limit` (1-200, default 50), `cursor`. Returns `{"snapshots": [...], "next_cursor": ...}`. |
| `GET /v1/cloudbox-snapshots/{id}` | Read one Snapshot. |
| `PATCH /v1/cloudbox-snapshots/{id}` | Change `name` or replace `metadata` (null clears it). |
| `DELETE /v1/cloudbox-snapshots/{id}` | Delete a saved Snapshot. 204. |
| `POST /v1/cloudbox` | Create a Cloud Box from a ready Snapshot. 202 with `{"cloudbox": {...}, "credential": {...}}`. |
| `GET /v1/cloudbox` | List Cloud Boxes, newest first. Query: `status`, `snapshot_id`, `type`, `metadata` (a JSON object to match), `limit`, `cursor`. Returns `{"cloudboxes": [...], "next_cursor": ...}`. |
| `GET /v1/cloudbox/{id}` | Read one Cloud Box with its `connection`. |
| `POST /v1/cloudbox/{id}/snapshot` | Save a running Cloud Box as a Snapshot. 202 with the Snapshot, status `creating`. |
| `DELETE /v1/cloudbox/{id}` | Delete a Cloud Box in any status. 204. |

`POST` calls take an optional `Idempotency-Key` header (up to 256 characters). A retry with the same key and body returns the first result. The same key with a different body returns 409 `idempotency_conflict`.

## Create a Cloud Box: body

| Field | Required | Notes |
| --- | --- | --- |
| `snapshot_id` | yes | A `ready` Snapshot. |
| `size` | no | `small`, `medium`, or `large` (default). |
| `name` | no | Up to 128 characters. Generated when left out. Need not be unique. |
| `metadata` | no | Customer JSON metadata, up to 16 KiB and 64 nesting levels. |
| `iam_enforcement` | no | `enforce` refuses calls the caller's IAM policies do not allow; `audit` lets them through and records them. Defaults to the Snapshot's setting, else `enforce`. |

## Save a Snapshot: body

`name` (optional, up to 128 characters) and `metadata` (optional customer JSON metadata, up to 16 KiB and 64 nesting levels).

## Cloud Box fields

- `id`: `box_...`. `snapshot_id`: the Snapshot it started from.
- `status`: `starting`, then `running`. `stopping` and `stopped` follow a stop. After a quiet period, the first request to a running Cloud Box can take longer.
- `error`: why it stopped without being asked to (`cloudbox_start_failed`, `cloudbox_runtime_lost`, `cloudbox_unrestorable`, `box_capacity`, `box_quota_exceeded`), else null.
- `endpoint`: base URL of the Cloud Box.
- `console_url`: opens a web console for the Cloud Box in a browser.
- `metadata`, `name`, `size`, `created_at`.
- `connection` (read only from `GET /v1/cloudbox/{id}`):
  - `env`: environment variables ready to export.
  - `endpoint_url`, `region`, `account_id`, `access_key_id`, `secret_access_key`, `iam_enforcement`.
  - `s3_force_path_style`: always true.
  - `proxy`: `{url, ca_certificate, env}`, or null. Use it to reach AWS's own hostnames (such as an API Gateway `execute-api` URL) inside the Cloud Box: set `HTTPS_PROXY` to `url`, and trust `ca_certificate`. `AWS_CA_BUNDLE`, `REQUESTS_CA_BUNDLE` and `SSL_CERT_FILE` replace the trust store, so give them the certificate appended to the system roots; `NODE_EXTRA_CA_CERTS` takes it alone.

## Snapshot fields

- `id`: `bxs_...` for saved Snapshots.
- `status`: `creating`, `ready`, `failed` (with `error.code` `cloudbox_snapshot_failed`), or `unavailable` (a catalog Snapshot a newer one replaced).
- `source`: `catalog` (published by Continuous) or `box` (saved in your workspace). `source_box_id`: the Cloud Box it was saved from.
- `name`, `metadata`, `created_at`, `type` (`aws`).

## Errors to handle

| Status | Code | Meaning |
| --- | --- | --- |
| 401 | | The API key is missing or invalid. |
| 403 | `auth_forbidden` | Not allowed, for example deleting a catalog Snapshot. |
| 404 | `cloudbox_not_found`, `cloudbox_snapshot_not_found` | No such ID in this workspace. |
| 409 | `cloudbox_snapshot_in_use` | Cloud Boxes started from this Snapshot still exist. Delete them first. |
| 409 | `idempotency_conflict` | The same `Idempotency-Key` was used with a different body. |
| 429 | | Too many requests. Wait and retry with the same `Idempotency-Key`. |
