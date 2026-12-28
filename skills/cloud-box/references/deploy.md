# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It covers what differs from deploying to AWS. It uses the Setup block, `use_box`, Snapshots, and public addresses from [SKILL.md](../SKILL.md).

## Deploy infrastructure

Use the same tool and code that deploy to AWS, against a Cloud Box created from the `aws` catalog Snapshot (an empty AWS account).

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop.
- **Terraform**: the AWS provider reads `AWS_ENDPOINT_URL` from 5.35.0 on. [Older ones](#terraform-aws-provider-before-5350) need a step first. No provider block, aliases included, may set `profile`, `assume_role`, `endpoints`, or keys: each overrides the Cloud Box's settings. When `AWS_ENDPOINT_URL` has no path, also set `s3_use_path_style = true`. Never share a state backend with real deploys.
- **CloudFormation, SAM, and CDK**: a current CLI reads `AWS_ENDPOINT_URL`; otherwise pass `--endpoint-url "$AWS_ENDPOINT_URL"`.
- **Container images** go to the Cloud Box's own ECR: `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the repository's `repositoryUri`. Run `docker logout <registry>` when you are done. Workloads in the Cloud Box may name the registry by another host: to roll a new image, keep the name a workload already uses and change only its tag.
- **Save the result** as a Snapshot, as in [Save a Snapshot](../SKILL.md#save-a-snapshot). Later Cloud Boxes can then start with the infrastructure (and any seed data) in place; find it as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot). Each copy has its own ECR repository URIs and load balancer DNS names, so push images and deploy the backend in each Cloud Box, not before the save.

### Keep Terraform's state in the Cloud Box

Then a Snapshot saves the state with the resources, and a fresh clone plans only what changed. Without it, the next agent plans to create everything again. This needs Terraform 1.6 or later. In the folder you plan in, in every new shell after `use_box`:

```bash
export TF_DATA_DIR="$CB_DIR/$BOX_ID.terraform"   # not .terraform, which a real deploy uses
s3() { aws --endpoint-url "$AWS_ENDPOINT_URL" --region us-east-1 s3api "$@" --bucket cloud-box-terraform-state; }
s3 head-bucket >/dev/null 2>&1 || s3 create-bucket >/dev/null
cat >cloudbox_state_override.tf <<EOF
terraform {
  backend "s3" {
    bucket    = "cloud-box-terraform-state"
    key       = "$(git rev-parse --show-prefix)terraform.tfstate"
    region    = "us-east-1"
    endpoints = { s3 = "$AWS_ENDPOINT_URL", sts = "$AWS_ENDPOINT_URL" }
  }
}
EOF
terraform init -input=false
```

In a Cloud Box started from a Snapshot, first apply the commit it was saved from, unchanged, because some addresses differ in each copy, such as those of load balancers and ECR repositories. Then the plan for the current code shows only what changed. Terraform does not notice the new URL of an SQS queue. If the project passes that URL to something else, recreate the queue: `terraform apply -replace=aws_sqs_queue.NAME`.

The file replaces the project's own backend, so nothing reads or writes the state of a real deploy. Delete it when you are done, and never commit it: `rm cloudbox_state_override.tf`. State can hold secrets, such as a generated database password, and everyone in the workspace can start a Cloud Box from the Snapshot and read them.

### Terraform AWS provider before 5.35.0

These versions call the real cloud, not the Cloud Box: up to 5.26 for every service, and from 5.27 to 5.34 for many of them. The calls fail there with an error such as `InvalidClientTokenId`, because the Cloud Box's key is not valid, or they change a real account if the project sets its own credentials. The version is in `terraform version`, after `terraform init`. If it is older:

1. Set `SKILL_DIR` to this skill's folder. If you have only this page, download [the script](https://raw.githubusercontent.com/continuous-labs-ai/skills/main/skills/cloud-box/scripts/terraform-endpoints.sh), read it, and run that. Run it in the folder you plan in, after `use_box`, with the alias of each aliased `aws` provider block, if any:

   ```bash
   bash "$SKILL_DIR/scripts/terraform-endpoints.sh"   # or: ... terraform-endpoints.sh west east
   ```

   It writes `cloudbox_override.tf`, which Terraform merges over the project's provider blocks. If a module has its own `aws` provider block, copy the file into its folder and keep only the blocks that the module has. Run it again for each new Cloud Box, whose address differs.
2. Plan, apply, and destroy as usual.
3. Delete the file and its copies when you are done, and never commit them: `rm cloudbox_override.tf`.

Do not upgrade the provider to avoid this, even if the project's version constraint allows it: that changes the project. Tell the user if you think it should be upgraded.

## Deploy and test an application

The backend runs in the Cloud Box, on the infrastructure above, deployed as it would be to AWS. Everything else, such as a test suite, a local frontend, or a hosted preview, runs outside and reaches the backend at its load balancer's [public address](../SKILL.md#work-with-what-is-in-the-cloud-box).

- On EKS, write the kubeconfig to a file of the Cloud Box's own, so `kubectl` never acts on a real cluster: `aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$CB_DIR/$BOX_ID.kubeconfig"` (if `CB_DIR` cannot be written, use a folder from `mktemp -d`). The kubeconfig gets its token from the AWS CLI, so run `kubectl` in a shell where `use_box` has run. `kubectl` reaches the cluster from outside only when its endpoint has public access, as in AWS. Right after the Cloud Box starts, `describe-cluster` can return an `amazonaws.com` endpoint for a short time; wait until it changes before `update-kubeconfig`.
- A value the backend hands to an outside client, such as a presigned S3 URL, must use an address that client can reach.
- Workloads in the Cloud Box, such as pods, tasks, and functions, get credentials from their IAM roles and use the default AWS endpoints, as in AWS. Do not give them `connection.env`.
- The backend's logs are in the Cloud Box's CloudWatch Logs, and its data is reachable through the AWS APIs after `use_box`.
- `metadata` that says what a Cloud Box is for, such as `{"purpose": "e2e", "commit": "<sha>"}`, lets you, later jobs, and people in the workspace find it and see why it exists.
- Keep the user's real AWS profile out of the shell and the test process.

### Keep a long-lived Cloud Box small

A Cloud Box that is deployed to again and again, such as a preview's, keeps what each deploy leaves behind, and so does every Snapshot saved from it. Cleanup settings work as in AWS. Which ones apply depends on the services the application uses. Two illustrative examples:

- **ECR**: a lifecycle policy deletes the images it expires, and their layers no longer take space.
- **EKS**: nodes keep unused images until the disk fills. Kubelet's `imageMaximumGCAge`, set in the node group's launch template, removes them by age.

### Example scenarios

These are examples, not a fixed list: adapt or combine them to fit the task. They differ in what calls the backend's public address (the backend's own API, or a frontend), who drives the test (a person, you, or a test suite), and so how long the Cloud Box lives.

A Cloud Box helps most when what you check depends on the whole system running together, such as real data in a real browser layout, released clients against a new backend, load balancers and caches, or what each user or tenant can access. For logic that unit tests already cover, the tests are quicker.

Each part of the system can run in more than one way, with different trade-offs. Some common ones, among others that depend on the task and the machine:

- A local dev server picks up edits fastest, and a local browser can drive it. It uses your machine's CPU and memory, which adds up when many agents run at once.
- A hosted preview builds remotely, and others can open it. Each change needs a new build.
- For the backend, build and deploy the image that ships. A push uploads only the layers that changed.

**Interactive backend test.** You, or a person, call the backend's API at its public address step by step and check the results. The Cloud Box lives until the testing is done. When you drive, delete it when you are done. When a person drives, give them the public address and the Cloud Box's `console_url`, and delete the Cloud Box only when they say they are done. During a long pause you can stop the Cloud Box and start it later: it keeps its state, ID, and credential.

**Automated backend test.** A test suite calls the backend at its public address. Create a Cloud Box per run from a Snapshot with the infrastructure and any seed data, so every run starts from the same state, and delete it afterwards, also when tests fail. Parallel runs, such as CI shards, each need their own. Shards can share one Snapshot with the infrastructure; each deploys the backend in its own Cloud Box.

**Interactive frontend test.** The frontend's dev server runs locally with the backend's public address as its API base URL, and you, or a person, use the frontend in a browser. The Cloud Box lives as in the interactive backend test; a person also gets the local frontend's URL.

**Automated frontend test.** A browser test suite drives a local dev server that uses the backend's public address. The Cloud Box lives as in the automated backend test.

**Hosted frontend preview.** Any branch, including a local one that is not pushed, gets a hosted frontend preview, such as a Vercel preview deployment, with its own Cloud Box for the backend that lives as long as the preview is needed.

- Find the branch's Cloud Box by metadata, and create one only if none exists: `cb -G "$API/v1/cloud-boxes" --data-urlencode "metadata[purpose]=preview" --data-urlencode "metadata[branch]=$BRANCH" | jq -r '.data[0].id // empty'`. Two preview jobs for one branch running at once can create two.
- Deploy the preview with the backend's public address as its API base URL, such as `vercel deploy --build-env "API_URL=$BACKEND_URL" --env "API_URL=$BACKEND_URL"`. A backend-only change, deployed to the same Cloud Box, needs no new preview deploy: the public address stays the same.
- If the frontend's server code calls AWS itself, pass it the `connection.env` variables too.
- Share the preview URL, optionally with the Cloud Box's `console_url` so reviewers can look at the backend's AWS resources, and delete the Cloud Box when the preview is no longer needed.
