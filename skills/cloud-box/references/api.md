# Cloud Box API reference

Base URL: `https://api.continuouslabs.ai`. Every request except the two `connect` calls sends the API key as `Authorization: Bearer <api-key>`; the key resolves to one workspace ([Authentication](https://docs.continuouslabs.ai/api-reference/authentication)). Request and response bodies are JSON. Lists return `{"data": [...], "next_cursor": ...}` and page with `limit` (default 50, at most 200) and an opaque `cursor`, the previous page's `next_cursor`, which is `null` on the last page ([Pagination](https://docs.continuouslabs.ai/api-reference/pagination)). Errors are JSON with a stable `code` and a human-readable `detail` ([Errors](https://docs.continuouslabs.ai/api-reference/errors)).

## Calls

| Call | Operation | What it does |
| --- | --- | --- |
| `POST /v1/connect` | Start connecting an agent | Asks for an API key, which a person then allows in the Continuous app. `scripts/connect.sh` makes this call and the next one. |
| `POST /v1/connect/token` | Get the agent's API key | Returns the key once, after the person allowed it. |
| `GET /v1/cloud-box-snapshots` | List Cloud Box Snapshots | Returns the `ready` Snapshots a Cloud Box can start from, the catalog's and the workspace's, newest first. Query: `source` (`catalog` or `box`), `source_box_id`, `metadata[key]=value` (only Snapshots whose metadata has each given key with the given value), `limit`, `cursor`. |
| `GET /v1/cloud-box-snapshots/{id}` | Get Cloud Box Snapshot | Returns a Snapshot. |
| `PATCH /v1/cloud-box-snapshots/{id}` | Update Cloud Box Snapshot | Renames a saved Snapshot, or replaces its metadata (null clears it). Omitted fields keep their current values. |
| `DELETE /v1/cloud-box-snapshots/{id}` | Delete Cloud Box Snapshot | Deletes a saved Snapshot. 204. While a Cloud Box started from it exists, in any status, the response is 409 `snapshot_in_use`. |
| `POST /v1/cloud-boxes` | Create Cloud Box | Creates a Cloud Box from a Snapshot and answers 201 with the Cloud Box, `connection` included, once it is `running`. Still starting after about 60 seconds: 409 `box_starting`; send the same create with the same `Idempotency-Key` to wait again. A Cloud Box that does not start is deleted, and the response is 500 `box_start_failed`; create it again with a new key. |
| `GET /v1/cloud-boxes` | List Cloud Boxes | Returns the workspace's Cloud Boxes, newest first, without `connection`. Query: `status`, `snapshot_id`, `deleted` (`true` lists the Cloud Boxes deleted in the last 14 days), `metadata[key]=value`, `limit`, `cursor`. |
| `GET /v1/cloud-boxes/{id}` | Get Cloud Box | Returns a Cloud Box with its `connection`: the environment variables that point AWS tools at it. |
| `PATCH /v1/cloud-boxes/{id}` | Update Cloud Box | Renames a Cloud Box, or replaces its metadata (null clears it). Omitted fields keep their current values. |
| `POST /v1/cloud-boxes/{id}/stop` | Stop Cloud Box | Saves the Cloud Box's state, stops it, and answers 200 with the Cloud Box once it is `stopped`. Still stopping after about 60 seconds: 409 `box_stopping`; send the stop again. A stopped Cloud Box does not count toward the limit of running Cloud Boxes. Stopping a stopped Cloud Box returns it unchanged. |
| `POST /v1/cloud-boxes/{id}/start` | Start Cloud Box | Restores a stopped Cloud Box with the same ID, credential, and state, and answers 200 with the Cloud Box, `connection` included, once it is `running`. Still starting after about 60 seconds: 409 `box_starting`; send the start again. One that cannot start answers 500 `box_start_failed` and is stopped again. |
| `GET /v1/cloud-boxes/{id}/public-addresses` | List Cloud Box public addresses | Returns a page of `{name, url, route}`: the public address of each internet-facing resource, such as an internet-facing load balancer. `name` is the resource's name, `url` the address, and `route` the name the address reaches inside the Cloud Box. A load balancer's `DNSName` is the host of its `url`. A stopped Cloud Box lists the addresses it had when it stopped; they answer once it is started. |
| `POST /v1/cloud-boxes/{id}/snapshot` | Save Cloud Box | Saves a Cloud Box, running or stopped, as a Snapshot and answers 201 with the Snapshot once it is `ready`. Still saving after about 60 seconds: 409 `save_in_progress`; send the same save with the same `Idempotency-Key` to wait again. A failed save answers 500 `save_failed`; save again with a new key. The Snapshot outlives the Cloud Box. |
| `DELETE /v1/cloud-boxes/{id}` | Delete Cloud Box | Deletes a Cloud Box in any status, with its credential. 204. Its Snapshots outlive it. |

Create and save take an optional `Idempotency-Key` header (up to 256 characters). A retry with the same key and body returns the first result. The same key with a different body returns 409 `idempotency_conflict`.

## Create a Cloud Box: body

| Field | Required | Notes |
| --- | --- | --- |
| `snapshot_id` | yes | A Snapshot from the list. |
| `name` | no | Up to 128 characters. Generated when left out. Need not be unique. |
| `metadata` | no | String keys and values: up to 50 keys of up to 40 characters, each value up to 500 characters, 16 KiB in all. |

## Save a Snapshot: body

`name` (optional, up to 128 characters) and `metadata` (optional, with the same limits as a create's).

## Cloud Box fields

- `id`: `box_...`. `snapshot_id`: the Snapshot it started from.
- `status`: `starting`, then `running`. `stopping` and `stopped` mean the Cloud Box is not serving requests, after a stop request or because it could not start or run; then `error` says why. `status_changed_at`: when the status last changed.
- `error`: why it stopped without being asked to, with a `code` (`box_start_failed`, `box_runtime_lost`, `box_quota_exceeded`) and a `detail`; else null.
- `console_url`: opens a web console for the Cloud Box in a browser.
- `metadata`, `name`, `type` (`aws`), `created_at`, `last_active_at`, and `deleted_at` (set only on a deleted Cloud Box).
- `connection` (returned by get, create, and start): `type` (`aws`) and `env`, the environment variables ready to export. Export every variable in `env`, and do not build the values yourself.

## Snapshot fields

- `id`, `status` (always `ready`), `name`, `metadata`, `created_at`, `type` (`aws`).
- `source`: `catalog` (published by Continuous) or `box` (saved in your workspace). `source_box_id`: the Cloud Box it was saved from.

## Errors to handle

Use the stable `code` in programs and show `detail` to people. The [Errors](https://docs.continuouslabs.ai/api-reference/errors) page lists every code.

| Status | Code | Meaning |
| --- | --- | --- |
| 400 | `bad_request` | The `cursor` or a filter is invalid, or the JSON body is malformed. |
| 400 | `validation` | The request violates the schema, for example a missing `snapshot_id` or metadata past its limits. |
| 401 | `auth_invalid` | The API key is missing, wrong or revoked. See [Connect](../SKILL.md#connect). |
| 402 | `out_of_credit` | Create or start in an organization that has used all its credit. Its Cloud Boxes are stopped and keep their data. Show the user `detail`, which says what an organization admin can do, and stop. Never go on in a real cloud account instead. |
| 403 | `auth_forbidden` | The request changes or deletes a catalog Snapshot. |
| 404 | `box_not_found`, `snapshot_not_found` | The ID is unknown, in the path or in a create's `snapshot_id`. |
| 409 | `box_starting` | A create or start still starting after about 60 seconds: send it again. A save or stop of a Cloud Box that is still starting: wait until it is `running`. |
| 409 | `box_stopping` | A stop still stopping after about 60 seconds: send it again. A start of a Cloud Box that is still stopping: retry. |
| 409 | `save_in_progress` | A save still running after about 60 seconds, or another save of the same Cloud Box. Send the same save with the same key. |
| 409 | `box_state_lost` | Save a stopped Cloud Box that has no saved state, such as one that did not start. |
| 409 | `box_customer_hosted` | Create in a workspace that runs in its own cloud, where Cloud Boxes are not available yet. |
| 409 | `snapshot_in_use` | Delete a Snapshot that Cloud Boxes started from. Delete them first. |
| 409 | `idempotency_conflict` | A request reuses an `Idempotency-Key` with a different request. |
| 413 | `state_too_large` | Save a Cloud Box whose state is over the state limit. |
| 429 | `box_quota_exceeded` | Create or start finds the workspace at its limit of running Cloud Boxes. Stop or delete one you created, or tell the user ([Quotas and limits](https://docs.continuouslabs.ai/api-reference/quotas)). Never go on in a real cloud account instead. |
| 429 | `box_quota_exceeded` | Save finds the workspace at its limit of saved Snapshots, which is 5 on the free plan, Hobby. Delete one you saved and no longer need, or ask the user which one may go. |
| 500 | `box_start_failed` | The Cloud Box did not start. A create deleted it: create it again with a new key. A start left it stopped. |
| 500 | `save_failed` | The save failed. Save again with a new `Idempotency-Key`. |
| 503 | `box_unreachable` | The Cloud Box did not answer a public-addresses call. Retry after a short delay. |
| 503 | `internal_unavailable`, `auth_provider_unavailable` | A dependency is unavailable. Retry, with the same `Idempotency-Key` for a create or save. |
