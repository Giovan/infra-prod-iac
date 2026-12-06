# ECR build pipelines — repeatable kit

Stamps out one CodePipeline per repository that builds a **multi-architecture**
Docker image — `linux/amd64` and `linux/arm64` under one tag — and pushes it to
its own ECR repo, mirroring the working `urbaniqa-auth` pipeline.

Why both architectures: Fargate in this account runs **ARM64** (Graviton,
~20% cheaper), while the team develops on **x86** laptops. One tag serves both;
each side pulls the half that matches its CPU. The managed `ECRBuildAndPublish`
action cannot do this — it offers no control over architecture and always
produces amd64 — so each unit has a small CodeBuild project with an inline
buildspec that runs `docker buildx` with QEMU for the non-native half.

## What each unit creates (per app)

| Resource | Name |
|---|---|
| ECR repository | `urbaniqa/<app>` (scan-on-push, immutable off) |
| Pipeline | `urbaniqa-<app>` (Source → Build → Deploy → Test) |
| CodeBuild project | `urbaniqa-<app>-build` (ARM standard 3.0, privileged, inline buildspec, 60 min) |
| CodeBuild role | `urbaniqa-<app>-build-role` (ECR push scoped to `urbaniqa/<app>` only, own logs, read artifacts) |
| Deploy project | `urbaniqa-<app>-deploy` (ARM small, inline buildspec: force a new ECS deployment, wait for the rollout) |
| Deploy role | `urbaniqa-<app>-deploy-role` (`ecs:UpdateService` and `DescribeServices` on this app's one service, own logs) |
| Artifact bucket | `urbaniqa-<app>-pipeline-artifacts-701179923456` (SSE-KMS, TLS-only, public-blocked) |
| Pipeline role | `urbaniqa-<app>-pipeline-role` |
| Source action role | `urbaniqa-<app>-source-action-role` |
| Build action role | `urbaniqa-<app>-build-action-role` (start/watch the build project) |
| Deploy action role | `urbaniqa-<app>-deploy-action-role` (start/watch the deploy project and the shared `urbaniqa-qa-api-tests`) |

## Deploy and Test

**Deploy** runs `aws ecs update-service --force-new-deployment` on
`urbaniqa-qa-<app>-svc` and polls the rollout until ECS says `COMPLETED` or
`FAILED`. Terraform keeps owning the task definition: nothing is registered,
the service simply starts new tasks that pull `:latest` again. A `FAILED`
rollout means the deployment circuit breaker rolled back; the stage goes red
and prints the service's recent events. A unit whose service does not exist
yet (image built before `make app-apply`) passes with a notice, so the image
pipelines of apps still being set up stay green.

**Test** starts the shared runner from [`stacks/35-ci`](../../stacks/35-ci)
with `API_TEST_APPS=<app>`, so only that app's folders of
[`tests/api`](../../tests/api) run. The stage is added only when the runner
project exists: create a unit before `make ci-apply` and it has three stages;
run `make ecr-pipelines-migrate` afterwards to add the fourth. Pipelines are
compared by stage list, so the migrate is a no-op for units already in shape.

Shared across all units: the CodeConnections connection `urbani-qa-connection`
(`AVAILABLE`), the account, and the region.

## Use

From the repository root, through the Makefile:

```bash
AWS_PROFILE=urbani-qa make ecr-pipelines-check   # validate every row, create nothing
AWS_PROFILE=urbani-qa make ecr-pipelines         # create what is missing
AWS_PROFILE=urbani-qa make ecr-pipelines-migrate # also move existing pipelines onto CodeBuild
```

`migrate` is the one that changes a live pipeline: it rewrites its stages to
what the script produces today — Build on the CodeBuild project, then Deploy,
then Test when the runner exists. Pipelines already in that shape, and
pipelines owned by a CloudFormation stack (`urbaniqa-auth`), are reported and
left alone. A migrated pipeline does not build until something triggers it —
push to the branch, or:

```bash
aws codepipeline start-pipeline-execution --name urbaniqa-<app>
```

The build log's last step prints the manifest list; it must show both
`linux/amd64` and `linux/arm64`, or the arm64 task in ECS will loop with
"Exec format error". Only then set (or leave) `cpu_architecture = "ARM64"` in
the app's tfvars.

Or directly, from this directory:

```bash
AWS_PROFILE=urbani-qa ./create-all.sh --dry-run
AWS_PROFILE=urbani-qa ./create-all.sh

# one unit
AWS_PROFILE=urbani-qa ./create-ecr-pipeline.sh checkout Urbani-App/urbani_app_checkout qa-main
```

Edit `units.tsv` to list your repositories: three whitespace-separated fields,
`app  full_repo_id  branch`. Tabs or spaces both work — an editor that converts
tabs to spaces used to make the whole line parse as the app name and fail with
a confusing "missing full_repo_id". `auth` is commented out because it already
exists; the script would skip it anyway (it never overwrites a live pipeline).

**App names must be lowercase** letters, digits and hyphens, 2-24 characters.
ECR repository names and S3 bucket names both reject capitals, so `delRio`
fails at repository creation *after* its bucket and roles exist. The same rule
is what `stacks/30-app` enforces for app slugs, so a name that works here will
work there. Every row is validated before anything is created.

## Notes / decisions baked in

- **Idempotent.** Re-running reuses existing ECR/bucket/roles/pipeline. It will
  **not** overwrite an existing pipeline (protects the working `urbaniqa-auth`).
  A unit that fails does not stop the rest; the failures are listed at the end.
- **`units.tsv` is the record.** It is the only place that says which GitHub
  repository feeds which ECR repository, so it is tracked in git alongside the
  infrastructure code. Commit it with every unit you add.
- **Per-app scoping.** Each build role can push only to its own `urbaniqa/<app>`
  repo — matching this environment's `ecr_repository_arns` ethos. No shared,
  broad ECR role.
- **`:latest` tag.** Every build overwrites `latest`, and the Deploy stage is
  the `aws ecs update-service --force-new-deployment` that picks it up. A
  rollback is therefore "build the previous commit again"; per-build tags or
  digest pinning would make it a one-line change instead.
- **Dockerfile.** Read from the repo root of the built branch (`./Dockerfile`).
  `six` and `del-rio` fail for that reason today. Change `-f ./Dockerfile` in
  the buildspec, or add `DOCKERFILE_PATH` as a per-unit column, for a repo
  that keeps it elsewhere.
- **Build time.** The arm64 half runs under QEMU on an x86 builder, so a build
  takes several times longer than a native one; the project timeout is 60 min.
  Native aarch64 CodeBuild compute would make arm64 the fast half instead —
  worth switching to if builds start hitting the limit.
- **Buildspec changes.** The buildspec is inline in each project; re-running
  the kit (`make ecr-pipelines`) pushes the current one to every project via
  `update-project`, so a fix here reaches all units at once.
- **Raw CLI, not CloudFormation.** These resources are NOT managed by any CFN
  stack. That was the chosen tradeoff. The `urbaniqa-auth` pipeline remains
  owned by its CFN stack and is left untouched.
- **Trigger.** `create-pipeline` sets up the pipeline; to also auto-run on push
  to the branch, add a `triggers` block (the `urbaniqa-auth` pipeline has one).
  Left out here so first runs are manual — start one with
  `aws codepipeline start-pipeline-execution --name urbaniqa-<app>`.
