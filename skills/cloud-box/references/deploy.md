# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It covers what differs from deploying to AWS. It uses Setup, `use_box`, Snapshots, and public addresses from [SKILL.md](../SKILL.md).

## What does not work yet, and what to do instead

Read the project for these before you deploy. Where it needs one, use the other way, or tell the user before you start.

- **You can't reach an instance's public IP or public DNS name from outside the Cloud Box**, for example with SSH, Ansible, Packer, or Terraform's `remote-exec` and `file` provisioners. `terraform.sh` does not stop provisioners, so read the project for them first. Only when `CLOUD_BOX_PROXY_URL` is not empty after `use_box` does it [send them through the Cloud Box's proxy](#run-terraform-in-a-copy-of-the-project). Instead:
  - Run commands with a shell script in user data.
  - Or use `aws ssm send-command` with `AWS-RunShellScript`, or `aws ssm start-session`, on Amazon Linux or Ubuntu. The instance needs a role with `AmazonSSMManagedInstanceCore`.
  - Or use `ssh` or Packer [through Session Manager](#ssh-and-packer-through-session-manager).
  - Call a web server at its [public address](../SKILL.md#work-with-what-is-in-the-cloud-box).
- **Inside the Cloud Box**, reach an instance by its private address, or from the same VPC by its public DNS name. Its public IP does not lead to it.
- **An open TCP connection proves nothing** between machines in the Cloud Box: it can be accepted although a security group closes the port or nothing listens, and then closes or stays silent. Check a service or a security group with a request that gets an answer, such as `curl`, `redis-cli ping` or `pg_isready`, with a time limit, not with `nc -z`.
- **Packer can build in the user's real AWS account.** Its Amazon plugin ignores `AWS_ENDPOINT_URL` before version 1.8.0, and in every version for the `amazon-instance` and `amazon-chroot` builders. Run neither an older plugin nor those builders, and no template that names a `profile`, keys or `assume_role`.
- **Never put real cloud keys in a Cloud Box**, in a function's or container's settings or on an instance. A program in it could use them on the real account.
- **Plain `http://` to the internet** is refused; `https://` works. So `apt-get` works on Ubuntu 22.04 and 24.04 instances, but fails in containers and on other Debian and Ubuntu images with the usual sources, and `yum` fails on Amazon Linux 2. Use Amazon Linux 2023 or one of those two, or a container image that already has the packages.
- **User data that is `#cloud-config`** works on Amazon Linux 2023 and Ubuntu 22.04 and 24.04. On Amazon Linux 2, and everywhere in a Cloud Box from an older release, it is ignored without an error, except its `bootcmd`: write a shell script that starts with `#!`.
- **IPv6** carries no traffic: blocks, addresses and routes are accepted, but connections between instances or to the internet fail. Use IPv4.
- **EKS Auto Mode** is only a stored setting: it starts no nodes, so pods stay `Pending`, and its own storage and load balancer classes do nothing. Use a managed node group or a Fargate profile. On a node group, use the `aws-ebs-csi-driver` add-on with a storage class for `ebs.csi.aws.com` for volumes, and a `LoadBalancer` Service without a class for a load balancer.
- **A vendor's image**, such as a firewall from AWS Marketplace: a search by name can find a stand-in, and the deploy succeeds. The instance runs plain Amazon Linux 2023, without the vendor's software or its API, and Run Command does not reach it. A shell script in user data still runs. In a new Cloud Box the instance also passes on traffic that a route sends to it from other EC2 instances, once its source/destination check is off, but it does no NAT or filtering until you set that up. Traffic from ECS tasks and Lambda functions goes past it. Install the software on Amazon Linux 2023, or tell the user.
- **Docker in CodeBuild:** the AWS build images have no `docker` here, also in privileged mode. Build the image where you are, and push it to the Cloud Box's ECR.
- **Bedrock answers** do not come from a real model: a text reply repeats the last user message, and no tool is called unless the request forces one, which is not a bug in the app. To test a tool call, name the tool in `toolChoice`; its input is only placeholder values. Test that the call works, not what it says, and tell the user if the task depends on the answer.

## ssh and Packer through Session Manager

This works on Amazon Linux 2023 (`ec2-user`) and Ubuntu 22.04 and 24.04 (`ubuntu`), and needs no inbound rule. As on AWS, it needs:

- AWS's `session-manager-plugin` on the user's machine. If it is missing, ask the user to install it.
- An instance profile whose role has `AmazonSSMManagedInstanceCore`.

Run `use_box "$BOX_ID"` in the same shell first. For `ssh`, the host is the instance ID:

```bash
ssh -i <key-file> -o StrictHostKeyChecking=accept-new \
  -o "ProxyCommand=aws ssm start-session --target %h --document-name AWS-StartSSHSession --parameters portNumber=%p" \
  ec2-user@<instance-id>
```

If `sudo` fails or `ubuntu` is refused, the Cloud Box, or the Snapshot it came from, is probably from an older release. Create a new Cloud Box from the `aws` catalog Snapshot.

For Packer, use only the `amazon-ebs` builder, with `version = ">= 1.8.0"` for the Amazon plugin in `required_plugins`, and first check the template as in [What does not work yet](#what-does-not-work-yet-and-what-to-do-instead). Add two lines to the source:

```hcl
ssh_interface        = "session_manager"
iam_instance_profile = "<profile-name>"
```

## Deploy infrastructure

Use the same tool and code that deploy to AWS, against a Cloud Box created from the `aws` catalog Snapshot (an empty AWS account).

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop.
- **Terraform**: always [run it in a copy of the project](#run-terraform-in-a-copy-of-the-project), whatever its provider blocks say.
- **CloudFormation, SAM, and CDK**: a current CLI reads `AWS_ENDPOINT_URL`; otherwise pass `--endpoint-url "$AWS_ENDPOINT_URL"`.
- **Build for x86_64**, also when the project sets ARM (Graviton, `ARM64`, `arm64`): a Cloud Box accepts those settings but runs x86_64. Use `docker build --platform linux/amd64`, because a newer Mac builds for ARM by default. An image or binary only for ARM fails, for example with `exec format error` or an error that the image cannot be pulled.
- **Container images** go to the Cloud Box's own ECR: `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the repository's `repositoryUri`. Run `docker logout <registry>` when you are done. Workloads in the Cloud Box may name the registry by another host: to roll a new image, keep the name a workload already uses and change only its tag.
- **Save the result** as a Snapshot, as in [Save a Snapshot](../SKILL.md#save-a-snapshot). Later Cloud Boxes can then start with the infrastructure (and any seed data) in place; find it as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot). Each copy has its own ECR repository URIs and load balancer DNS names, so push images and deploy the backend in each Cloud Box, not before the save.

### Run Terraform in a copy of the project

Never run Terraform in the project's own folder: its state, its backend, and the `profile`, keys, `assume_role` or `endpoints` in its provider blocks belong to a real deploy. This script makes a temporary copy in which all of these point at the Cloud Box, runs your command there, and deletes the copy. It needs Terraform 1.6 and works with AWS provider 4 and later. After `use_box`, in the folder you plan in:

```bash
bash "$SKILL_DIR/scripts/terraform.sh" plan   # then apply -auto-approve, output, destroy, and so on
```

- The copy has the project as it is on disk, with changes that are not committed and files that git ignores, but not its state. A file that Terraform writes there goes with it.
- When the script stops, do what its message says, and never run Terraform another way instead. It stops, for example, when the project uses a provider that could change something real, such as `cloudflare`.
- It does not cover commands that Terraform runs itself, in `local-exec` or an `external` data source, or a file that the project writes to a full path outside its folder. Read them first: they can hold keys or addresses of their own, or overwrite a file of the user. `~` is an empty folder there.
- When `CLOUD_BOX_PROXY_URL` is not empty after `use_box`, the script sends SSH provisioners through the Cloud Box's proxy: it adds the `proxy_` settings to each `connection` block that names a `public_ip` or `public_dns`, only in the copy, and says which files. A file that sets a proxy itself, or has a `connection` block that the script cannot read, stays as it is, and the script names it.
  - Not covered: a block that gets the address under another name, such as `var.host`, `.tf.json` files, and WinRM. Use Session Manager there, or tell the user.
  - A connection that `use_box` saved before the Cloud Box offered a proxy has none: delete `$CB_DIR/$BOX_ID.json` and run `use_box` again.
  - Only ports that the security groups open to everyone (`0.0.0.0/0`) are reached. The proxy's answer says why it refuses.
  - The password of the proxy crosses the network unencrypted, because Terraform speaks only plain HTTP to a proxy. SSH itself is encrypted. Never copy the password into the project. To leave the proxy out, run `unset CLOUD_BOX_PROXY_URL` first.
- Never let Terraform migrate or copy state: do not answer yes to that, and never use `-migrate-state` or `-force-copy`.
- The state goes in a bucket in the Cloud Box, so a Snapshot saves it with the resources, and a fresh clone plans only what changed.
- In a Cloud Box started from a Snapshot, some addresses differ, such as those of load balancers and ECR repositories, so the first plan changes the values that hold them. Read that plan before you apply it. If it destroys something that your change does not explain, stop and tell the user.
- Charts and images on `public.ecr.aws` are public, and the real registry refuses a login with a token from a Cloud Box. If the project logs in there, propose leaving out `repository_username` and `repository_password` in `helm_release`, and the Helm provider's `registries` block for it.
- Terraform does not notice the new URL of an SQS queue. If the project passes that URL to something else, recreate the queue: `apply -replace=aws_sqs_queue.NAME`.

### Update an outdated project

When something outdated in the project fails here, or AWS refuses it, propose a small update that is also right on AWS and keeps the application doing the same thing. Try it in a copy of the repository first. Then tell the user what changes, whether AWS needs it or only advises it, and what the next real `terraform plan` would do because of it. Say first if it would replace or delete anything there. Edit the project only after they agree, and in CI only report it. If the Cloud Box lacks something that AWS has, tell the user, and do not change what the project deploys to AWS.

| Outdated | Update |
| --- | --- |
| AWS provider before version 4 | AWS still accepts it, but a Cloud Box needs 4 or later. `~> 5.35` is a major upgrade, to plan as a change of its own: leave it to the user |
| An AMI ID that is not found | Never replace it: on AWS, a new image makes Terraform replace the server. Make the ID the default of a variable, unless it is one already, and pass a current image of the same system only here: `-var=ami=ID` |
| An EKS version that AWS no longer offers | One in standard support: `aws eks describe-cluster-versions --version-status STANDARD_SUPPORT`. A real cluster goes up one minor version at a time |
| A Lambda runtime for which AWS creates no new functions, such as `nodejs14.x` | A supported version of the same language. For `go1.x`, build for `provided.al2023` |
| An argument that AWS provider 6 removed, such as `vpc = true` in `aws_eip` | Its replacement, here `domain = "vpc"` |
| A launch configuration | A launch template with the same settings. AWS refuses launch configurations to accounts created since October 1, 2024; for others, it is advice |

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

- Find the branch's Cloud Box by metadata, and create one only if none exists: `cb -G "$API/v1/cloud-boxes" --data-urlencode "metadata[purpose]=preview" --data-urlencode "metadata[branch]=$BRANCH" | jq -r '[.data[].id][0] // empty'`. Two preview jobs for one branch running at once can create two.
- Deploy the preview with the backend's public address as its API base URL, such as `vercel deploy --build-env "API_URL=$BACKEND_URL" --env "API_URL=$BACKEND_URL"`. A backend-only change, deployed to the same Cloud Box, needs no new preview deploy: the public address stays the same.
- If the frontend's server code calls AWS itself, pass it the `connection.env` variables too.
- Share the preview URL, optionally with the Cloud Box's `console_url` so reviewers can look at the backend's AWS resources, and delete the Cloud Box when the preview is no longer needed.
