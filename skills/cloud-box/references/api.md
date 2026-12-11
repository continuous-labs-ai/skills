# Cloud Box API reference

Base URL: `https://api.continuouslabs.ai`. Every request sends `Authorization: Bearer $CONTINUOUS_API_KEY_AUTH`; the key resolves to one workspace ([Authentication](https://docs.continuouslabs.ai/api-reference/authentication)). Request and response bodies are JSON. Lists page with `limit` (default 50, at most 200) and an opaque `cursor`, the previous page's `next_cursor`, which is `null` on the last page ([Pagination](https://docs.continuouslabs.ai/api-reference/pagination)). Errors are `application/problem+json` with a stable `code` and a human-readable `detail` ([Errors](https://docs.continuouslabs.ai/api-reference/errors)).

## Calls

| Call | Operation | What it does |
| --- | --- | --- |
| `GET /v1/cloudbox-snapshots` | List Cloud Box Snapshots | Returns the Snapshots a Cloud Box can start from, the catalog's and the workspace's, newest first. Query: `status`, `source` (`catalog` or `box`), `source_box_id`, `metadata` (only Snapshots whose metadata contains this JSON object: each key matches when its value is equal, and a nested object matches when it contains the given keys), `limit` (1-200, default 50), `cursor`. Returns `{"snapshots": [...], "next_cursor": ...}`. |
| `GET /v1/cloudbox-snapshots/{id}` | Get Cloud Box Snapshot | Returns a Snapshot. |
| `PATCH /v1/cloudbox-snapshots/{id}` | Update Cloud Box Snapshot | Renames a saved Snapshot, or replaces its metadata (null clears it). Omitted fields keep their current values. |
| `DELETE /v1/cloudbox-snapshots/{id}` | Delete Cloud Box Snapshot | Deletes a saved Snapshot. 204. While a Cloud Box started from it exists, in any status, the response is 409 `cloudbox_snapshot_in_use`. |
| `POST /v1/cloudbox` | Create Cloud Box | Creates a Cloud Box from a ready Snapshot and answers once it is `running`: 202 with `{"cloudbox": {...}, "connection": {...}}`. A Cloud Box that does not start is deleted, and the response is 409 `cloudbox_start_failed`; create it again. |
| `GET /v1/cloudbox` | List Cloud Boxes | Returns the workspace's Cloud Boxes, newest first. Query: `status`, `snapshot_id`, `deleted` (`true` lists the Cloud Boxes deleted in the last 14 days), `metadata` (only Cloud Boxes whose metadata contains this JSON object: each key matches when its value is equal, and a nested object matches when it contains the given keys), `limit`, `cursor`. Returns `{"cloudboxes": [...], "next_cursor": ...}`. |
| `GET /v1/cloudbox/{id}` | Get Cloud Box | Returns a Cloud Box with its `connection`: the environment variables that point AWS tools at it. |
| `PATCH /v1/cloudbox/{id}` | Update Cloud Box | Renames a Cloud Box, or replaces its metadata (null clears it). Omitted fields keep their current values. |
| `POST /v1/cloudbox/{id}/stop` | Stop Cloud Box | Saves the Cloud Box's state and stops it. 202 with the Cloud Box, status `stopping`; read it until it is `stopped`. A stopped Cloud Box does not count toward the limit of running Cloud Boxes. Stopping a stopping or stopped Cloud Box returns it unchanged. |
| `POST /v1/cloudbox/{id}/start` | Start Cloud Box | Restores a stopped Cloud Box with the same ID, credential, and state. 202 with the Cloud Box as get returns it, `connection` included, status `starting`; read it until it is `running`. One that cannot be restored is `stopped` again, with `error`. |
| `GET /v1/cloudbox/{id}/public-addresses` | List Cloud Box public addresses | Returns `{"public_addresses": [{name, url, route}]}`: the public address of each internet-facing resource, such as an internet-facing load balancer. `name` is the resource's name, `url` the address, and `route` the name the address reaches inside the Cloud Box. A load balancer's `DNSName` is the host of its `url`. A stopped Cloud Box lists the addresses it had when it stopped; they answer once it is started. |
| `POST /v1/cloudbox/{id}/snapshot` | Save Cloud Box as Snapshot | Saves a running Cloud Box as a Snapshot. 201 with the Snapshot while `creating`. The Snapshot outlives the Cloud Box. |
| `DELETE /v1/cloudbox/{id}` | Delete Cloud Box | Deletes a Cloud Box in any status, with its credential. 204. Its Snapshots outlive it. |

`POST` calls take an optional `Idempotency-Key` header (up to 256 characters). A retry with the same key and body returns the first result. The same key with a different body returns 409 `idempotency_conflict`.

## Create a Cloud Box: body

| Field | Required | Notes |
| --- | --- | --- |
| `snapshot_id` | yes | A `ready` Snapshot. |
| `name` | no | Up to 128 characters. Generated when left out. Need not be unique. |
| `metadata` | no | Customer JSON metadata, up to 16 KiB and 64 nesting levels. |

## Save a Snapshot: body

`name` (optional, up to 128 characters) and `metadata` (optional customer JSON metadata, up to 16 KiB and 64 nesting levels).

## Cloud Box fields

- `id`: `box_...`. `snapshot_id`: the Snapshot it started from.
- `status`: `starting`, then `running`. `stopping` and `stopped` mean the Cloud Box is not serving requests, after a stop request or because it could not start or run; then `error` says why. `status_changed_at`: when the status last changed.
- `error`: why it stopped without being asked to (`cloudbox_start_failed`, `cloudbox_runtime_lost`, `box_quota_exceeded`), else null.
- `console_url`: opens a web console for the Cloud Box in a browser.
- `metadata`, `name`, `type` (`aws`), `created_at`, `last_active_at`, and `deleted_at` (set only on a deleted Cloud Box).
- `connection` (returned by get, create, and start): `type` (`aws`) and `env`, the environment variables ready to export. Export every variable in `env`, and do not build the values yourself.

## Snapshot fields

- `id`: `bxs_...` for saved Snapshots.
- `status`: `creating`, `ready`, `failed` (with `error.code` `cloudbox_snapshot_failed`), or `unavailable` (a catalog Snapshot a newer one replaced).
- `source`: `catalog` (published by Continuous) or `box` (saved in your workspace). `source_box_id`: the Cloud Box it was saved from.
- `name`, `metadata`, `created_at`, `type` (`aws`).

## Errors to handle

Use the stable `code` in programs and show `detail` to people. The [Errors](https://docs.continuouslabs.ai/api-reference/errors) page lists the codes every operation shares.

| Status | Code | Meaning |
| --- | --- | --- |
| 400 | `bad_request` | The `cursor` or a filter is invalid, or the JSON body is malformed. |
| 401 | `auth_invalid` | The API key is missing or invalid. |
| 403 | `auth_forbidden` | The resource belongs to another workspace, or the request changes or deletes a catalog Snapshot. |
| 404 | `cloudbox_not_found`, `cloudbox_snapshot_not_found` | The ID is unknown, in the path or in a create's `snapshot_id`. |
| 409 | `cloudbox_start_failed` | The Cloud Box did not start, so create deleted it. Create it again. |
| 409 | `cloudbox_snapshot_not_ready` | Create names a Snapshot that is not `ready`. |
| 409 | `cloudbox_starting` | Save or stop a Cloud Box that is still starting. Wait until it is `running`. |
| 409 | `cloudbox_stopped` | Save a Cloud Box that is not running. Start it first. |
| 409 | `cloudbox_not_stopped` | Start a Cloud Box that is not stopped. |
| 409 | `cloudbox_customer_hosted` | Create in a workspace that runs in its own cloud, where Cloud Boxes are not available yet. |
| 409 | `cloudbox_snapshot_in_use` | Delete a Snapshot that Cloud Boxes started from. Delete them first. |
| 409 | `idempotency_conflict` | A create reuses an `Idempotency-Key` with a different request. |
| 422 | `validation` | The request violates the schema, for example a missing `snapshot_id`. |
| 429 | `box_quota_exceeded` | Create or start finds the workspace at its limit of running Cloud Boxes. `detail` names the limit and usage ([Quotas and limits](https://docs.continuouslabs.ai/api-reference/quotas)). |
| 503 | `cloudbox_unreachable` | The Cloud Box did not answer a public-addresses call. Retry after a short delay. |
| 503 | `internal_unavailable`, `auth_provider_unavailable` | A dependency is unavailable. Retry, with the same `Idempotency-Key` for a create. |
