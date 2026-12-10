# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It uses the Setup block, `use_box`, Snapshots, and public addresses from [SKILL.md](../SKILL.md). "Local" below means outside the Cloud Box: the user's machine, a dev box, an agent sandbox, or a CI runner.

## Deploy infrastructure

Use the same tool and code that deploy to AWS. Create a Cloud Box from the `aws` catalog Snapshot (an empty AWS account), as in [SKILL.md](../SKILL.md#create-a-cloud-box), then apply.

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop: the tool would otherwise use the user's real AWS credentials.
- **Terraform**: use a current AWS provider, which reads `AWS_ENDPOINT_URL`. No provider block, aliases included, may set `profile`, `assume_role`, `endpoints`, or keys: each overrides the Cloud Box's settings. When `AWS_ENDPOINT_URL` has no path, also set `s3_use_path_style = true`. Keep a separate state per Cloud Box, never a backend that real deploys use.
- **CloudFormation, SAM, and CDK**: a current CLI reads `AWS_ENDPOINT_URL`; otherwise pass `--endpoint-url "$AWS_ENDPOINT_URL"`.
- **Container images**: push them to the Cloud Box's own ECR. Log in with `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the repository's `repositoryUri`. Reference each image as `<repositoryUri>:<tag>`, such as tagged with its commit.
- **Secrets**: put test values in the Cloud Box's Secrets Manager or SSM Parameter Store.
- **Save the result** as a Snapshot with metadata that identifies the infrastructure code, such as `{"infra": "<git rev-parse HEAD:infra>"}`, and again after you load seed data if tests need it. Later Cloud Boxes start from it, so only the application needs a deploy. Find it as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot).

## Deploy and test an application

Every scenario has the same three steps:

1. Get a Cloud Box with the infrastructure: from your infrastructure Snapshot, or, if there is none for the current code, from `aws` plus an apply.
2. [Run the backend in it](#run-the-backend-in-the-cloud-box).
3. Test the backend from outside the Cloud Box, at its public address.

Pick the scenario by what you test and how. Interactive means driven step by step, by a person or by you; automated means a test suite.

| What you test | Interactive | Automated |
| --- | --- | --- |
| The backend's API | [1](#1-interactive-backend-test) | [2](#2-automated-backend-test) |
| A frontend on a local dev server | [3](#3-interactive-frontend-test) | [4](#4-automated-frontend-test) |
| A frontend in a hosted preview, such as Vercel | [5](#5-hosted-frontend-preview) | |

Rules for every scenario:

- Give each Cloud Box `metadata` that says what it is for, such as `{"purpose": "e2e", "commit": "<sha>"}`, so you, later jobs, and people in the workspace can find it and see why it exists.
- Keep the user's real AWS profile out of the shell and the test process.
- A value the backend hands to an outside client, such as a presigned S3 URL, must use an address that client can reach.
- For a frontend, prefer to forward API calls through the frontend's own server (a dev server proxy, or Next.js rewrites): the browser then talks to one origin, so the backend needs no CORS setup and keeps its cookies. Otherwise its CORS settings must allow the frontend's origin.

### Run the backend in the Cloud Box

Repeat this after each backend change.

1. Run `use_box "$BOX_ID"`, then build the backend's image and push it as under Container images in [Deploy infrastructure](#deploy-infrastructure). `$IMAGE_URI` is its `<repositoryUri>:<tag>`.
2. Roll it out. On EKS, use a kubeconfig of the Cloud Box's own, so `kubectl` never acts on a real cluster (the cluster endpoint needs public access, as in AWS):

   ```bash
   aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$CB_DIR/$BOX_ID.kubeconfig"
   export KUBECONFIG="$CB_DIR/$BOX_ID.kubeconfig"
   kubectl set image "deployment/$DEPLOYMENT" "$CONTAINER=$IMAGE_URI"
   kubectl rollout status "deployment/$DEPLOYMENT"
   ```

   On ECS: `aws ecs update-service --force-new-deployment`, then `aws ecs wait services-stable`. On Lambda: `aws lambda update-function-code`.
3. Wait until `aws elbv2 describe-target-health` shows the targets `healthy`.
4. Read the backend load balancer's [public address](../SKILL.md#work-with-what-is-in-the-cloud-box).

When something fails, read the backend's logs in the Cloud Box's CloudWatch Logs. Tests may seed or inspect data through the AWS APIs after `use_box`.

### 1. Interactive backend test

Call the backend's API at its public address and check the results. When a person drives, give them that address and the Cloud Box's `console_url`, and delete the Cloud Box only when they say they are done. During a long pause you can stop the Cloud Box and start it later: it keeps its state, ID, and credential.

### 2. Automated backend test

1. In the suite's global setup, create a Cloud Box from a Snapshot with the infrastructure and seed data, so every run starts from the same state. Each parallel run, such as a CI shard, creates its own.
2. Run the backend in it, and give its public address to the suite as the base URL.
3. Run the tests. Keep tests apart with unique resource names or key prefixes.
4. Delete the Cloud Box in global teardown, also when tests fail. In a shell script: `trap 'cb -X DELETE "$API/v1/cloudbox/$BOX_ID"' EXIT` right after the create.

To save time across shards, one job can deploy the backend and save the Cloud Box as a Snapshot; each shard then creates its Cloud Box from it and reads its own public address.

### 3. Interactive frontend test

As scenario 1, with the frontend's dev server running locally against the backend's public address, used in a browser.

### 4. Automated frontend test

As scenario 2, with a browser test suite driving a local dev server. Pass the backend's public address to the dev server before it starts, give each parallel run its own port, and wait for the backend's health check to answer before the tests run.

### 5. Hosted frontend preview

A branch, with or without a pull request, gets a hosted frontend preview and its own Cloud Box for the backend. Run these steps locally or in CI, such as on each push. Vercel is the example; other hosts work the same way.

1. Find the branch's Cloud Box: `cb -G "$API/v1/cloudbox" --data-urlencode "metadata=$(jq -cn --arg b "$BRANCH" '{purpose: "preview", branch: $b}')"`. Create it with that metadata only if none exists, and run one branch's preview jobs one at a time.
2. Run the backend in it.
3. Deploy the preview with the backend's public address in the variable the frontend reads, passed for both build and run time. The command prints the preview URL.

   ```bash
   vercel deploy --token "$VERCEL_TOKEN" \
     --build-env "API_URL=$BACKEND_URL" --env "API_URL=$BACKEND_URL"
   ```

4. Share the preview URL and the Cloud Box's `console_url`, such as on the pull request.
5. Delete the Cloud Box when the preview is no longer needed, such as when the branch is deleted. A CI job should also delete preview Cloud Boxes whose branches are gone.

A backend-only change needs only step 2: the public address stays the same. If the frontend's server code calls AWS itself, also pass the `connection.env` variables with `--env`.
