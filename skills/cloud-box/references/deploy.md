# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It covers what differs from deploying to AWS. It uses the Setup block, `use_box`, Snapshots, and public addresses from [SKILL.md](../SKILL.md).

## Deploy infrastructure

Use the same tool and code that deploy to AWS, against a Cloud Box created from the `aws` catalog Snapshot (an empty AWS account).

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop: the tool would otherwise use the user's real AWS credentials.
- **Terraform**: a current AWS provider reads `AWS_ENDPOINT_URL`. No provider block, aliases included, may set `profile`, `assume_role`, `endpoints`, or keys: each overrides the Cloud Box's settings. When `AWS_ENDPOINT_URL` has no path, also set `s3_use_path_style = true`. Never share a state backend with real deploys.
- **CloudFormation, SAM, and CDK**: a current CLI reads `AWS_ENDPOINT_URL`; otherwise pass `--endpoint-url "$AWS_ENDPOINT_URL"`.
- **Container images** go to the Cloud Box's own ECR: `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the repository's `repositoryUri`.
- **Save the result** as a Snapshot, with metadata that identifies the infrastructure code, such as `{"infra": "<git rev-parse HEAD:infra>"}`. Later Cloud Boxes can then start with the infrastructure (and any seed data) in place; find it as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot).

## Deploy and test an application

The backend runs in the Cloud Box, on the infrastructure above, deployed as it would be to AWS. Everything else, such as a test suite, a local frontend, or a hosted preview, runs outside and reaches the backend at its load balancer's [public address](../SKILL.md#work-with-what-is-in-the-cloud-box).

- On EKS, write the kubeconfig to a file of the Cloud Box's own, so `kubectl` never acts on a real cluster: `aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$CB_DIR/$BOX_ID.kubeconfig"`. `kubectl` reaches the cluster from outside only when its endpoint has public access, as in AWS.
- A value the backend hands to an outside client, such as a presigned S3 URL, must use an address that client can reach.
- The backend's logs are in the Cloud Box's CloudWatch Logs, and its data is reachable through the AWS APIs after `use_box`.
- `metadata` that says what a Cloud Box is for, such as `{"purpose": "e2e", "commit": "<sha>"}`, lets you, later jobs, and people in the workspace find it and see why it exists.
- Keep the user's real AWS profile out of the shell and the test process.

What you test decides what calls the public address. How you test decides how long the Cloud Box lives.

| What you test | Interactive (a person or you) | Automated (a test suite) |
| --- | --- | --- |
| The backend's API | Call the public address | The suite's base URL is the public address |
| A frontend on a local dev server | The dev server's API base URL is the public address; use the frontend in a browser | A browser suite drives that dev server |
| A frontend in a hosted preview | See [Hosted frontend previews](#hosted-frontend-previews) | |

### Interactive tests

The Cloud Box lives until the testing is done. When you drive the test yourself, delete the Cloud Box when you are done. When a person drives it, give them the public address (or the local frontend's URL) and the Cloud Box's `console_url`, and delete the Cloud Box only when they say they are done. During a long pause you can stop the Cloud Box and start it later: it keeps its state, ID, and credential.

### Automated tests

Create a Cloud Box per run from a Snapshot with the infrastructure and any seed data, so every run starts from the same state, and delete it afterwards, also when tests fail. Parallel runs, such as CI shards, each need their own. To save time across shards, one job can deploy the backend and save the Cloud Box as a Snapshot for each shard to start from; each copy has its own public address.

### Hosted frontend previews

A branch, with or without a pull request, can get a hosted frontend preview, such as a Vercel preview deployment, with its own Cloud Box for the backend.

- Find the branch's Cloud Box by metadata, and create one only if none exists: `cb -G "$API/v1/cloudbox" --data-urlencode "metadata=$(jq -cn --arg b "$BRANCH" '{purpose: "preview", branch: $b}')"`. Two preview jobs for one branch running at once can create two.
- Deploy the preview with the backend's public address as its API base URL, such as `vercel deploy --build-env "API_URL=$BACKEND_URL" --env "API_URL=$BACKEND_URL"`. A backend-only change needs no new preview deploy: the public address stays the same.
- If the frontend's server code calls AWS itself, pass it the `connection.env` variables too.
- Share the preview URL with the Cloud Box's `console_url`, and delete the Cloud Box when the preview is no longer needed.
