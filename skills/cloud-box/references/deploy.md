# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It uses the Setup block, `use_box`, and the Snapshot calls from [SKILL.md](../SKILL.md).

## Terms

- **AWS services**: what the Cloud Box emulates, such as S3, SQS, DynamoDB, RDS, ECS, and Lambda.
- **Backend**: the application's own server code, such as an HTTP API or a worker.
- **Frontend**: code that runs in a browser.
- **Local**: outside the Cloud Box, such as on the user's machine, a dev box, an agent sandbox, or a CI runner.
- **In the Cloud Box**: deployed into the Cloud Box as an AWS compute resource, such as an ECS service, a Lambda function, or an EC2 instance.

## What can reach what

| From | To | How |
| --- | --- | --- |
| Local code | AWS APIs (S3, SQS, DynamoDB, ECR, and others) | `use_box`, then the AWS CLI or SDK with `AWS_ENDPOINT_URL`. |
| Local code or a browser | An internet-facing load balancer in the Cloud Box | Its public address (below). |
| Compute in the Cloud Box | AWS APIs and other resources in its VPC | As in AWS: AWS hostnames and the endpoints the AWS API reports. |
| Local code | A resource with no public address, such as a private database | Not reachable. Run the backend that uses it in the Cloud Box, or run that dependency locally. |

A Cloud Box can have many public addresses, one for each internet-facing resource. A browser reaches a backend in the Cloud Box only through one of them, such as the public address of the backend's internet-facing load balancer.

### Find a public address

An internet-facing load balancer's `DNSName` is the host of its public address. To list every public address:

```bash
cb "$API/v1/cloudbox/$BOX_ID/public-addresses" | jq -r '.public_addresses[] | "\(.name)\t\(.url)"'
```

- `name` is the load balancer's name and `url` is the address. Pick the address by `name`, never by position.
- The list is empty until an internet-facing load balancer exists. Poll for it after a deploy.
- As with an internet-facing load balancer in AWS, the backend must do its own authentication, and must allow the frontend's origin in CORS.

## Deploy infrastructure

Deploy infrastructure to a Cloud Box with the same tool and code that deploys it to AWS.

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop: the tool would otherwise use the user's real AWS credentials.
- **Terraform**: use a current AWS provider, which reads `AWS_ENDPOINT_URL`. The provider block must set no `profile`, `assume_role`, `endpoints`, or hard-coded keys: each of them overrides the Cloud Box's settings. Check every provider alias, not only the default one. When `AWS_ENDPOINT_URL` is a hostname with no path, also set `s3_use_path_style = true`. Keep a separate state for each Cloud Box, such as a local state file in a directory named for the Cloud Box. Never point a Cloud Box deploy at a state backend that real AWS deploys use.
- **CloudFormation, SAM, and CDK**: pass `--endpoint-url "$AWS_ENDPOINT_URL"` where the CLI takes it, or rely on `AWS_ENDPOINT_URL` with a current CLI and SDK.
- **Container images**: build them locally and push them to the Cloud Box's own ECR. `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the `repositoryUri` that `create-repository` or `describe-repositories` returns. Reference images by that URI in task definitions and functions.
- **Secrets**: put test values in the Cloud Box's Secrets Manager or SSM Parameter Store.
- **Save the result**: when the infrastructure applies cleanly, save a Snapshot with metadata that identifies the infrastructure code, such as `{"infra": "<git tree hash of the infra directory>"}` (`git rev-parse HEAD:infra`). Later Cloud Boxes start from it with the infrastructure in place, so only the application needs a deploy. Look it up by that metadata, as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot).

## Deploy and test an application

With the infrastructure in place, run and test the application against the Cloud Box. How depends on the scenario. Pick it by two things: where the backend runs, and who drives the test. A person tests by hand; a test suite tests automatically.

In every scenario, the Cloud Box stands in for the AWS account the application runs against. What differs is whether the backend itself also runs in the Cloud Box.

| Scenario | Backend runs | Frontend runs | The Cloud Box provides | Cloud Box lifetime |
| --- | --- | --- | --- | --- |
| 1. Manual backend test | Local | None | The AWS services the backend calls | Until the user is done |
| 2. Automated backend test | Local or in the Cloud Box | None | A fresh copy of the AWS services for each run, and the backend when it runs there | One test run |
| 3. Manual frontend test | Local or in the Cloud Box | Local | The backend's AWS services, and the backend when it runs there | Until the user is done |
| 4. Automated frontend test | Local or in the Cloud Box | Local, in a test browser | A fresh copy of the backend's AWS services for each run, and the backend when it runs there | One test run |
| 5. Hosted preview | In the Cloud Box | Hosted preview deployment | The pull request's backend and its AWS services | One pull request |

A local backend uses the Cloud Box's AWS services. Run the backend in the Cloud Box when it needs a resource that local code cannot reach (see [What can reach what](#what-can-reach-what)), or when the test must cover the deployed configuration.

### Rules for every scenario

- Start from a Snapshot that already holds the infrastructure (see [Deploy infrastructure](#deploy-infrastructure)), when one exists for the current infrastructure code. Otherwise start from the `aws` catalog Snapshot and apply the infrastructure.
- Give each Cloud Box `metadata` that says what it is for, such as `{"purpose": "e2e", "commit": "<sha>"}`, or `{"purpose": "preview", "pr": 123}`. The metadata lets you or a later job find the Cloud Box, and lets people in the workspace see why it exists.
- Connect the application through the environment variables in `connection.env`, never through values copied into code or committed files.
- Keep the user's real AWS profile out of the shell, the test process, and the application's environment.
- A value the backend hands to a client outside the Cloud Box, such as a presigned S3 URL, must use an address that client can reach.

### Run the backend in the Cloud Box

The scenarios below that run the backend in the Cloud Box deploy it this way, behind an internet-facing load balancer:

1. Build the backend's image, push it to the Cloud Box's ECR, and deploy it, for example with `aws ecs update-service --force-new-deployment` or `aws lambda update-function-code`.
2. Wait for the service to be healthy: for ECS, `aws ecs wait services-stable`; for a load balancer, `describe-target-health` until the targets are `healthy`.
3. Read the backend load balancer's public address (see [Find a public address](#find-a-public-address)). Clients outside the Cloud Box call the backend there.

When something fails, read the backend's logs in CloudWatch Logs in the Cloud Box before you delete it.

### 1. Manual backend test

The user runs the backend locally and tries it by hand against the Cloud Box's AWS services.

1. Create a Cloud Box and deploy the infrastructure, or start from a Snapshot that holds it.
2. Write the Cloud Box's settings to an env file that the backend's own start command loads, mode 600, and add it to `.gitignore`. Use the `AWS_*` keys of `connection.env`, and pass the endpoint to any SDK client the code builds itself.
3. Tell the user the Cloud Box ID, its `console_url` (to see the resources), and how to start the backend with the file.
4. Leave the Cloud Box running. If the user pauses for a while, you can stop it and start it again later: it keeps its state, ID, and credential. Delete it, and the env file, only when the user says they are done.

### 2. Automated backend test

A test suite exercises the backend against the Cloud Box.

- **Backend local**: the suite runs the backend locally, or calls its code directly. Pass `connection.env` to the test process's environment. Do not write it to a file the suite does not delete.
- **Backend in the Cloud Box**: [run it in the Cloud Box](#run-the-backend-in-the-cloud-box), and give its public address to the suite as its base URL.
- Create the Cloud Box in the suite's setup and delete it in its teardown. In a shell script, use `trap 'cb -X DELETE "$API/v1/cloudbox/$BOX_ID"' EXIT` right after the create succeeds. In a test framework, use its global setup and teardown hooks.
- Start from a Snapshot that holds the infrastructure and the seed data, so each run starts from the same state. Tests that change data then cannot affect the next run.
- Parallel runs, such as CI shards, each need their own Cloud Box, and each counts against the workspace's quota. Within one run, keep tests apart with unique resource names or key prefixes.

### 3. Manual frontend test

The user runs the frontend's dev server locally and uses it in their browser.

- **Backend local**: run the backend as in scenario 1, and point the frontend at it as usual.
- **Backend in the Cloud Box**: [run it in the Cloud Box](#run-the-backend-in-the-cloud-box). Set the frontend's API base URL to the backend's public address. If the dev server can forward API calls (a proxy or rewrite), use that: the browser then talks to one origin, so there is no CORS setup and the backend's cookies are kept. Otherwise the backend's CORS settings must allow the dev server's origin.
- Never give Cloud Box credentials to code that runs in the browser. Only the backend holds them.
- Leave the Cloud Box running until the user is done, as in scenario 1.

### 4. Automated frontend test

A browser test suite drives the local frontend.

- Set up the backend as in scenario 3, but create the Cloud Box in the suite's global setup and delete it in its global teardown, as in scenario 2.
- Pass the backend's address to the frontend's build or dev server before it starts, through the variable it reads.
- For a backend in the Cloud Box, wait for its public address to answer the backend's health check before the first test.
- Parallel runs each need their own Cloud Box and their own dev server port.

### 5. Hosted preview

Each pull request gets a hosted frontend preview deployment and a Cloud Box that runs its backend.

1. When the pull request opens or changes, look for its Cloud Box by metadata: `cb -G "$API/v1/cloudbox" --data-urlencode "metadata=$(jq -cn --argjson pr "$PR" '{purpose: "preview", pr: $pr}')"`. Create one only when none exists. Run the preview jobs of one pull request one at a time, so two jobs do not create two Cloud Boxes.
2. [Run the backend in the Cloud Box](#run-the-backend-in-the-cloud-box).
3. Give the preview the backend's public address as its API base URL, then build the preview. Some hosts read this setting at build time and others at run time; set both when you are not sure. The backend's CORS settings must allow the preview's origin, unless the preview forwards API calls through its own server.
4. Post the preview URL and the Cloud Box's `console_url` on the pull request.
5. When the pull request closes or merges, delete its Cloud Box. Also delete preview Cloud Boxes whose pull requests are closed, in case a close event was missed.

- If the frontend also has server code that calls AWS, set `AWS_ENDPOINT_URL` and the Cloud Box's keys as preview-only environment variables. They are a secret of that Cloud Box only, and they stop working when it is deleted.
- Keep the number of open previews within the workspace's quota. When create returns 429 `box_quota_exceeded`, tell the pull request's author, and do not delete another pull request's Cloud Box to make room.
