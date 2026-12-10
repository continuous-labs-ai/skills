# Deploy to a Cloud Box

Read this when a task deploys infrastructure and/or an application to a Cloud Box, or tests an application against one. It uses the Setup block, `use_box`, the Snapshot calls, and the public addresses from [SKILL.md](../SKILL.md).

## Terms

- **AWS services**: what the Cloud Box emulates, such as S3, SQS, DynamoDB, RDS, ECS, and Lambda.
- **Backend**: the application's own server code, such as an HTTP API or a worker.
- **Frontend**: code that runs in a browser.
- **Local**: outside the Cloud Box, such as on the user's machine, a dev box, an agent sandbox, or a CI runner.
- **In the Cloud Box**: deployed into the Cloud Box as an AWS compute resource, such as an ECS service, a Lambda function, or an EC2 instance.

## Deploy infrastructure

Deploy infrastructure to a Cloud Box with the same tool and code that deploys it to AWS. Create a Cloud Box from the `aws` catalog Snapshot (an empty AWS account), as in [SKILL.md](../SKILL.md#create-a-cloud-box), then apply the infrastructure to it.

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop: the tool would otherwise use the user's real AWS credentials.
- **Terraform**: use a current AWS provider, which reads `AWS_ENDPOINT_URL`. The provider block must set no `profile`, `assume_role`, `endpoints`, or hard-coded keys: each of them overrides the Cloud Box's settings. Check every provider alias, not only the default one. When `AWS_ENDPOINT_URL` is a hostname with no path, also set `s3_use_path_style = true`. Keep a separate state for each Cloud Box, such as a local state file in a directory named for the Cloud Box. Never point a Cloud Box deploy at a state backend that real AWS deploys use.
- **CloudFormation, SAM, and CDK**: pass `--endpoint-url "$AWS_ENDPOINT_URL"` where the CLI takes it, or rely on `AWS_ENDPOINT_URL` with a current CLI and SDK.
- **Container images**: build them locally and push them to the Cloud Box's own ECR. `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the `repositoryUri` that `create-repository` or `describe-repositories` returns. Tag each image, such as with the commit it was built from, and reference it by `<repositoryUri>:<tag>` in Kubernetes manifests, task definitions, and functions.
- **Secrets**: put test values in the Cloud Box's Secrets Manager or SSM Parameter Store.
- **Save the result**: when the infrastructure applies cleanly, save a Snapshot with metadata that identifies the infrastructure code, such as `{"infra": "<git tree hash of the infra directory>"}` (`git rev-parse HEAD:infra`). Later Cloud Boxes start from it with the infrastructure in place, so only the application needs a deploy. Save another Snapshot the same way after you load seed data, when tests need it. Look it up by that metadata, as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot).

## Deploy and test an application

The application runs on the infrastructure from [Deploy infrastructure](#deploy-infrastructure). Every scenario has the same three steps:

1. Get a Cloud Box that holds the infrastructure: create it from the infrastructure Snapshot you saved, or, when there is none for the current infrastructure code, from the `aws` catalog Snapshot and apply the infrastructure.
2. Deploy the backend to it, as you would deploy it to AWS (see [Run the backend in the Cloud Box](#run-the-backend-in-the-cloud-box)).
3. Test the backend from outside the Cloud Box.

Pick the scenario by what you test and how. An interactive test is driven step by step, by a person or by you; an automated test is a test suite that runs on its own.

| What you test | Interactive | Automated |
| --- | --- | --- |
| The backend's API | [1. Interactive backend test](#1-interactive-backend-test) | [2. Automated backend test](#2-automated-backend-test) |
| A frontend on a local dev server | [3. Interactive frontend test](#3-interactive-frontend-test) | [4. Automated frontend test](#4-automated-frontend-test) |
| A frontend in a hosted preview, such as a Vercel preview deployment | [5. Hosted frontend preview](#5-hosted-frontend-preview) | |

A Cloud Box for an interactive test lives until the testing is done. One for an automated test lives for one test run. One for a hosted frontend preview lives as long as the preview is needed.

### Rules for every scenario

- Give each Cloud Box `metadata` that says what it is for, such as `{"purpose": "e2e", "commit": "<sha>"}`, or `{"purpose": "preview", "branch": "<name>"}`. The metadata lets you or a later job find the Cloud Box, and lets people in the workspace see why it exists.
- Keep the user's real AWS profile out of the shell and the test process.
- A value the backend hands to a client outside the Cloud Box, such as a presigned S3 URL, must use an address that client can reach.
- Never give Cloud Box credentials to code that runs in a browser.

### Run the backend in the Cloud Box

Every scenario deploys the backend this way, behind an internet-facing load balancer. Repeat it after each backend change.

1. Run `use_box "$BOX_ID"`. Build the backend's image, and push it to the Cloud Box's ECR as described under Container images in [Deploy infrastructure](#deploy-infrastructure). `$IMAGE_URI` below is its `<repositoryUri>:<tag>`.
2. Deploy it. On EKS, point `kubectl` at the cluster, as in AWS, and roll the new image out:

   ```bash
   aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$CB_DIR/$BOX_ID.kubeconfig"
   export KUBECONFIG="$CB_DIR/$BOX_ID.kubeconfig"
   kubectl set image "deployment/$DEPLOYMENT" "$CONTAINER=$IMAGE_URI"
   kubectl rollout status "deployment/$DEPLOYMENT"
   ```

   `kubectl` reaches the cluster from outside the Cloud Box only when the cluster's endpoint has public access, as in AWS. Use a kubeconfig file of the Cloud Box's own, so that `kubectl` never acts on a real cluster. On ECS, use `aws ecs update-service --force-new-deployment`, then `aws ecs wait services-stable`. On Lambda, use `aws lambda update-function-code`.
3. Behind a load balancer, wait until `aws elbv2 describe-target-health` shows the targets `healthy`.
4. Read the backend load balancer's public address (see [Work with what is in the Cloud Box](../SKILL.md#work-with-what-is-in-the-cloud-box)). Clients outside the Cloud Box call the backend there.

When something fails, read the backend's logs in CloudWatch Logs in the Cloud Box. A test or setup step may also seed or inspect data through the AWS APIs, after `use_box`.

### 1. Interactive backend test

A person, or you, calls the backend's API step by step and checks the results.

1. Create a Cloud Box from a Snapshot that holds the infrastructure, and [run the backend in it](#run-the-backend-in-the-cloud-box).
2. Call the backend at its public address. When a person drives the test, give them the backend's public address and the Cloud Box's `console_url` (to see the resources).
3. Leave the Cloud Box running until the testing is done. During a long pause, you can stop it and start it again later: it keeps its state, ID, and credential. When a person drives the test, delete the Cloud Box only when they say they are done.

### 2. Automated backend test

A test suite calls the backend's API.

1. In the suite's global setup, create a Cloud Box from a Snapshot that holds the infrastructure and the seed data, so each run starts from the same state and tests that change data cannot affect the next run. Parallel runs, such as CI shards, each create their own Cloud Box.
2. [Run the backend in it](#run-the-backend-in-the-cloud-box), and give its public address to the suite as its base URL.
3. Run the tests. Within one run, keep tests apart with unique resource names or key prefixes.
4. Delete the Cloud Box in the suite's global teardown, also when tests fail. In a shell script, set `trap 'cb -X DELETE "$API/v1/cloudbox/$BOX_ID"' EXIT` right after the create succeeds.

Optionally, to save time with parallel runs, set up once and copy: one job deploys the backend in a Cloud Box and saves it as a Snapshot, and each shard creates its Cloud Box from that Snapshot instead of building and deploying again. Each copy has its own public address, so each shard reads its own.

### 3. Interactive frontend test

The frontend's dev server runs locally, and a person, or you, uses it in a browser.

1. Set up the Cloud Box and the backend as in scenario 1, step 1.
2. Set the frontend's API base URL to the backend's public address, and start the dev server. If the dev server can forward API calls (a proxy or rewrite), use that: the browser then talks to one origin, so there is no CORS setup and the backend's cookies are kept. Otherwise the backend's CORS settings must allow the dev server's origin.
3. Leave the Cloud Box running until the testing is done, as in scenario 1.

### 4. Automated frontend test

A browser test suite drives the local frontend.

1. In the suite's global setup, create the Cloud Box and run the backend in it, as in scenario 2, steps 1 and 2. Parallel runs each create their own Cloud Box and use their own dev server port.
2. Pass the backend's public address to the frontend's build or dev server before it starts, through the variable it reads.
3. Wait for the public address to answer the backend's health check, then run the tests.
4. Delete the Cloud Box in the suite's global teardown, as in scenario 2.

### 5. Hosted frontend preview

A branch gets a hosted preview deployment of the frontend, such as a Vercel preview deployment, and its own Cloud Box that runs the backend. People open the preview URL and use the frontend against that backend. You can make a preview for any branch, with or without a pull request. The steps below use Vercel as the example; other hosts work the same way. Run them from a local shell or from a CI workflow, such as on each push to the branch.

1. Look for the branch's Cloud Box by metadata: `cb -G "$API/v1/cloudbox" --data-urlencode "metadata=$(jq -cn --arg b "$BRANCH" '{purpose: "preview", branch: $b}')"`. Create one, with that metadata, only when none exists. Run the preview jobs of one branch one at a time, so two jobs do not create two Cloud Boxes.
2. [Run the backend in the Cloud Box](#run-the-backend-in-the-cloud-box), and read its public address.
3. Deploy the frontend preview with the backend's public address in the variable the frontend reads for its API base URL, `API_URL` in this example. Prefer to forward API calls through the frontend's own server, such as with Next.js rewrites to `API_URL`. The browser then talks only to the preview's origin, so the backend needs no CORS setup for preview URLs, and its cookies are kept. Otherwise, the backend's CORS settings must allow the preview's origin. A Vercel build inlines some variables, such as Next.js `NEXT_PUBLIC_*` ones, at build time, and server code reads others at run time, so pass the address both ways:

   ```bash
   vercel deploy --token "$VERCEL_TOKEN" \
     --build-env "API_URL=$BACKEND_URL" --env "API_URL=$BACKEND_URL"
   ```

   The command prints the preview URL.
4. Share the preview URL and the Cloud Box's `console_url`, such as in a comment on the pull request when there is one.
5. When the preview is no longer needed, such as when its pull request closes or its branch is deleted, delete its Cloud Box. A CI workflow should also delete preview Cloud Boxes whose branches are gone, in case an event was missed.

- A backend-only change needs only step 2: the preview keeps the same public address, so it does not need a new deploy.
- If the frontend's server code calls AWS itself, pass the variables of `connection.env` with `--env` as well. They are a secret of that Cloud Box only, and they stop working when it is deleted.
