# Deploy to a Cloud Box

Read this when a task deploys infrastructure or an application to a Cloud Box, or tests an application against one. It covers what differs from deploying to AWS. It uses Setup, `use_box`, Snapshots, and public addresses from [SKILL.md](../SKILL.md).

## Before you deploy, compare the project with the limits

Read what a Cloud Box does not do, and what to use instead, in the [Limits](https://docs.continuouslabs.ai/concepts/cloud-box#limits) section of the docs. Get it with `curl`, because a web page tool may shorten it:

```bash
curl -sSf https://docs.continuouslabs.ai/concepts/cloud-box.md | awk '/^## /{p = $0 == "## Limits"} p'
```

Compare each limit with the project. Before you start, tell the user which ones it meets, and what you will do instead. If the command prints nothing, tell the user that you could not read the limits, and go on carefully: check that each part works, not only that the deploy succeeded.

Whatever the limits say:

- **Never put real cloud keys in a Cloud Box**, in a function's or container's settings or on an instance. A program in it could use them on the real account.
- **Packer can build in the user's real AWS account.** Use only the `amazon-ebs` builder, with `version = ">= 1.8.0"` for the Amazon plugin in `required_plugins`, and no template that names a `profile`, keys or `assume_role`.
- **`terraform.sh` does not stop provisioners**, such as `remote-exec` and `file`. Read the project for them first.
- **Never swap a system silently**, such as Linux for Windows. If another one would still be useful to the user, propose it, say plainly what it is not, and wait for a yes.

## Deploy infrastructure

Use the same tool and code that deploy to AWS, against a Cloud Box created from the `aws` catalog Snapshot (an empty AWS account).

- Run `use_box "$BOX_ID"` in the same shell before every plan, apply, or deploy. If it fails, stop.
- **Terraform**: always [run it in a copy of the project](#run-terraform-in-a-copy-of-the-project), whatever its provider blocks say.
- **CloudFormation, SAM, and CDK**: a current CLI reads `AWS_ENDPOINT_URL`; otherwise pass `--endpoint-url "$AWS_ENDPOINT_URL"`.
- **Build for x86_64**, also when the project sets ARM (Graviton, `ARM64`, `arm64`): `docker build --platform linux/amd64`.
- **Container images** go to the Cloud Box's own ECR: `aws --endpoint-url "$AWS_ENDPOINT_URL" ecr get-login-password | docker login --username AWS --password-stdin <registry>`, where `<registry>` is the host of the repository's `repositoryUri`. Run `docker logout <registry>` when you are done. Workloads in the Cloud Box may name the registry by another host: to roll a new image, keep the name a workload already uses and change only its tag.
- **Save the result** as a Snapshot, as in [Save a Snapshot](../SKILL.md#save-a-snapshot). Later Cloud Boxes can then start with the infrastructure (and any seed data) in place; find it as in [Pick a Snapshot](../SKILL.md#pick-a-snapshot). Each copy has its own ECR repository URIs and load balancer DNS names, so push images and deploy the backend in each Cloud Box, not before the save.

### Run Terraform in a copy of the project

Never run Terraform in the project's own folder: its state, its backend, and the `profile`, keys, `assume_role` or `endpoints` in its provider blocks belong to a real deploy. This script makes a temporary copy in which all of these point at the Cloud Box, runs your command there, and deletes the copy. It needs Terraform 1.6 and works with AWS provider 4 and later. After `use_box`, in the folder you plan in:

```bash
bash "$SKILL_DIR/scripts/terraform.sh" plan   # then apply -auto-approve, output, destroy, and so on
```

- The copy has the project as it is on disk, with changes that are not committed and files that git ignores, but not its state. A project that reads its commit, tag or branch from git can do so there, but cannot push. Git can call a clean project changed there, for example when its lock file lacked a checksum. A file that Terraform writes there goes with it.
- When the script stops, do what its message says, and never run Terraform another way instead. It stops, for example, when the project uses a provider that could change something real, such as `cloudflare`.
- It does not cover commands that Terraform runs itself, in `local-exec` or an `external` data source, or a file that the project writes to a full path outside its folder. Read them first: they can hold keys or addresses of their own, or overwrite a file of the user. `~` is an empty folder there.
- Never let Terraform migrate or copy state: do not answer yes to that, and never use `-migrate-state` or `-force-copy`.
- It uses the Terraform workspace that is selected in the project's folder, or the one you name: `TF_WORKSPACE=dev bash "$SKILL_DIR/scripts/terraform.sh" plan`. Each workspace has its own state in the Cloud Box.
- A project that works in several accounts through `assume_role`: first make the accounts (`aws organizations create-account --role-name <role>`) and their roles in the Cloud Box, then put `KEEP_ROLES=1` in front of the command from the first run on. Without it, every AWS provider works in the main account.
- The state goes in a bucket in the Cloud Box, so a Snapshot saves it with the resources, and a fresh clone plans only what changed.
- In a Cloud Box started from a Snapshot, some addresses differ, such as those of load balancers and ECR repositories, so the first plan changes the values that hold them. Read that plan before you apply it. If it destroys something that your change does not explain, stop and tell the user.
- Terraform does not notice the new URL of an SQS queue. If the project passes that URL to something else, recreate the queue: `apply -replace=aws_sqs_queue.NAME`.

### Simple fixes when a project does not run as written

Many projects are older than the versions that AWS and other makers support today. Fix that, and small mistakes, by these rules:

- **Whose fault is it?** Fix what AWS refuses too, or what its maker no longer supports or offers. Check that in AWS's answer or on the maker's page, not from memory. If AWS would accept it and only the Cloud Box does not, it is one of the [limits](https://docs.continuouslabs.ai/concepts/cloud-box#limits), which say what to use instead, or a gap in Cloud Box: tell the user, and do not bend the project around a gap, unless the table below says how.
- **Make the smallest change** that keeps the application doing the same thing, in a copy of the repository with its `.git`, so that the state stays the same. Change the project itself only if the user wants to keep the fix. Say first what the next real `terraform plan` would replace or delete because of it. In CI, only report it.
- **Tell the user every change:** from what, to what, and why. Never quietly replace the thing that the user wants to test: ask first.

| What stops it | Fix |
| --- | --- |
| A version that is no longer supported, such as of Kubernetes, a Lambda runtime, a build image or a chart | The nearest supported one, with what depends on it: for EKS, the add-ons, the node image type and the charts. `aws eks describe-cluster-versions --version-status STANDARD_SUPPORT` lists the versions. A real cluster goes up one minor version at a time |
| AWS provider before version 4: the script stops | `~> 5.35`, before anything else. After any change of a provider's version, also delete `.terraform.lock.hcl` in the copy, or `init` stops at the old one. Never run Terraform without the script instead: before 5.35, the provider ignores `AWS_ENDPOINT_URL` and calls the real AWS |
| Old syntax, or an argument that the newest provider removed | What replaced it, such as `tags = {` for `tags {`, or `domain = "vpc"` for `vpc = true`. If the project names no provider version, naming the major version it was written for can be the smaller change |
| An AMI ID that is not found | Work out the system from the name, a comment or the login user (`ec2-user`, `ubuntu`, `admin`). Look up its newest image by owner and name, with the same release and architecture. Say so if the system is a guess. Only for the copy: the ID can still work on AWS, where another image replaces the server |
| A launch configuration | A launch template with the same settings: AWS refuses launch configurations to new accounts |
| A service or feature that AWS has closed to new customers and the Cloud Box does not do. It may give no error: the Cloud Box accepts a message data protection policy in Amazon SNS, but masks and blocks nothing | Find the page in AWS's own documentation that says it is closed. If the user named that part as what to test, ask first; if nobody can answer, leave it in and report that the Cloud Box cannot test it. Otherwise, do not ask: remove only that part, only in the copy, and keep the rest working. Tell the user what you left out and why, with the page: an account that already used it may still have it on AWS |
| A download that has moved: a package source, its signing key, a base image or a chart | The address that its maker names now. For Istio's charts it is `https://blob.istio.io/istio-release/charts`: the old `https://istio-release.storage.googleapis.com/charts` answers 403 |
| A provider for Kubernetes or Helm that needs a cluster which is not there yet | Two applies: first `apply -target=` with the cluster's module or resource, then `apply` |
| A sign-in to Amazon's public registry, `public.ecr.aws`, that is refused with a token from the Cloud Box: the registry is the real one, and does not know that token | Leave the sign-in out, only in the copy: pulls from it need none. In Terraform, remove the `aws_ecrpublic_authorization_token` and what uses it: the Helm provider's entry for that host in `registries` (`registry` before version 3), or `repository_username` and `repository_password` of its charts. In a script, remove `docker login` or `helm registry login` for that host. Keep sign-ins to every other registry |
| A pod gets `AccessDenied` on `AssumeRoleWithWebIdentity`, and the project builds the name of the cluster's OIDC provider from the cluster's endpoint: in a Cloud Box, the two have different IDs | Take it from the cluster's issuer instead, in Terraform `replace(aws_eks_cluster.<name>.identity[0].oidc[0].issuer, "https://", "")`. This is right on AWS too, so it can go into the project |
| `Kubernetes cluster unreachable`, or `kubectl` finds no host, for an EKS cluster that only certain addresses may reach (`public_access_cidrs`): in a Cloud Box, such a cluster has no public address | Make the whole list `["0.0.0.0/0"]`, AWS's default, for the Cloud Box only: as `-var` if the project has a variable for it, else in the copy, never in the project itself or on a real cluster. In the Cloud Box, the cluster still asks every caller to sign in. Then run `update-kubeconfig` again |
| A missing value | A harmless test value, as `-var=NAME=VALUE`. Never a real secret. If it must be a vendor's key, say what you could not check |
| A mistake of the project, such as a file that does not exist, or a task with no way to fetch its image | The smallest correction |

### When a project answers only to its own host name

A request to a public address must carry that address's own host: one that names the project's host is refused. So where a listener rule, an Ingress, an HTTPRoute, an Istio Gateway or the application itself compares the host, the page answers 404, a default page or a redirect to the project's name. Make the project answer to the public address too:

- **Add the public address's host beside the project's name** in every place that compares it, such as the rule and the application's list of allowed hosts. Keep other rules as they are, so that one does not take another's requests.
- **Where the host comes from:** in Terraform, a load balancer's `dns_name` is that host, so one apply is enough. A load balancer that Kubernetes makes has it only after the first deploy, in the `ADDRESS` or `EXTERNAL-IP` that `kubectl get ingress,svc -A` shows, or `kubectl get gateway -A` if the project uses the Gateway API. For an EC2 instance, or in CloudFormation and CDK, take it from the [list of public addresses](../SKILL.md#work-with-what-is-in-the-cloud-box) after the first deploy. Set it then, and deploy again.
- **Set the application's own base URL** to the public address, with sign-in callbacks and allowed origins. Otherwise its links, redirects and sign-in lead to the project's name, which outside the Cloud Box can be the real site.
- **Leave the certificate, the hosted zone and its records on the project's name:** a public address has its own certificate. So do not change a domain variable that also makes those; change only the places above.
- **CloudFront** needs no change to answer: its public address stands for the first name without a wildcard in the distribution's `Aliases`, which the origin then sees if the distribution forwards the host. If another name should answer there, make it the only one.
- **With Argo CD or another tool that deploys from git**, a change to its object in the cluster is undone. Add an object of your own beside it instead, such as a second HTTPRoute, or a second Ingress of a shared controller like nginx, with the public address's host and the same backends. A second Ingress of the AWS Load Balancer Controller gets a load balancer and an address of its own: give it no host, and open that address.

Do this only in the copy, or in variables that you pass for the Cloud Box, never in the project's own settings: on AWS its name is right. Then open the page at the public address from outside. In your report, name each setting that you changed, and say that it is for the Cloud Box only.

## Deploy and test an application

The backend runs in the Cloud Box, on the infrastructure above, deployed as it would be to AWS. Everything else, such as a test suite, a local frontend, or a hosted preview, runs outside and reaches the backend at its load balancer's [public address](../SKILL.md#work-with-what-is-in-the-cloud-box).

- On EKS, write the kubeconfig to a file of the Cloud Box's own, so `kubectl` never acts on a real cluster: `aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$CB_DIR/$BOX_ID.kubeconfig"` (if `CB_DIR` cannot be written, use a folder from `mktemp -d`). The kubeconfig gets its token from the AWS CLI, so run `kubectl` in a shell where `use_box` has run. `kubectl` reaches the cluster from outside only when its endpoint has public access, as in AWS. Right after the Cloud Box starts, `describe-cluster` can return an `amazonaws.com` endpoint for a short time; wait until it changes before `update-kubeconfig`.
- A value the backend hands to an outside client, such as a presigned S3 URL, must use an address that client can reach. In a Lambda function without a VPC in a Cloud Box, build the link to a public file in S3 as `$AWS_ENDPOINT_URL_S3/<bucket>/<key>`; on AWS, where that variable is not set, use the file's normal AWS name. Do not use the `Location` that `Upload` in the AWS SDK for JavaScript v3 returns, which opens nowhere for a small file; a link that the SDK presigns in such a function works as it is. In other workloads in the Cloud Box the variable is not set either, and a link with the AWS name does not open outside.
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
