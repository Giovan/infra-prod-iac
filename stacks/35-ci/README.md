# 35-ci: the API test runner

One CodeBuild project per environment that runs [`tests/api`](../../tests/api)
against the public QA hostnames, plus the three things that start it and one
alarm when it fails.

| Trigger | What runs | Why |
|---|---|---|
| An ECS deployment of any app completing (EventBridge, `SERVICE_DEPLOYMENT_COMPLETED`) | that app, every tier | a `make app-apply` or a manual force-new-deployment gets tested like a pipeline deployment |
| The image pipelines' Test stage ([`tools/ecr-pipelines`](../../tools/ecr-pipelines)) | the app the pipeline just deployed | the pipeline goes red on a functional failure, not only on a failed rollout |
| A schedule (default 05:00 Monterrey) | every app, every tier | catches what changes between deployments: data, certificates, Cloudflare, a dependency |

A pipeline deployment is therefore tested twice while
`run_on_deployment_events` is on. Turn it off once every app deploys through
a pipeline; until then it is the only coverage for Terraform-driven
deployments.

## What it creates

- `urbaniqa-qa-api-tests`: the CodeBuild project, ARM small, in the
  platform's app subnets so its traffic leaves through the NAT gateways. Those
  two addresses are what a Cloudflare WAF rule allow-lists (`make ci-output`
  prints them).
- `urbaniqa-qa-api-tests-<account>`: a bucket holding `tests/api`, uploaded by
  every apply. **An apply of this stack is how a change to the collections
  reaches CI.** `make ci-apply` runs `make api-check` first.
- `qa/ci/api-tests`: an empty Secrets Manager secret for the QA identities
  and the Cloudflare header. Set it once with the `put_identities` command
  from `make ci-output`; Terraform never reads it, so it is in no state file.
- An EventBridge rule for deployments, one for the schedule, and the role
  they use to start builds.
- A CloudWatch alarm on `FailedBuilds`, on the platform alert topic.
- The JUnit output becomes a CodeBuild report group,
  `urbaniqa-qa-api-tests-api-tests`, with per-request pass/fail history.

## Use

```bash
cp stacks/35-ci/backends/example.hcl.example stacks/35-ci/backends/qa.hcl
AWS_PROFILE=urbani-qa make ci-plan ENV=qa
AWS_PROFILE=urbani-qa make ci-apply ENV=qa
AWS_PROFILE=urbani-qa make ci-output ENV=qa      # commands, addresses, secret name
```

Then, outside Terraform: the Cloudflare WAF rule, and the secret value. Until
both exist, runs report every request as blocked by the challenge, and the
authenticated tier as skipped.

After the first apply, re-run `make ecr-pipelines-migrate` so each image
pipeline gains its Test stage; the pipeline script only adds the stage when
this project exists.

## Running it by hand

```bash
aws codebuild start-build --project-name urbaniqa-qa-api-tests
aws codebuild start-build --project-name urbaniqa-qa-api-tests \
  --environment-variables-override name=API_TEST_APPS,value=coupons,type=PLAINTEXT
```

Logs are in `/aws/codebuild/urbaniqa-qa-api-tests`; the report group lists
each request with its assertions.

## Cost

Builds bill per minute on the smallest ARM host; a full run is a few minutes.
With the schedule and a handful of deployments a day this is well under a
dollar a month. The bucket and the secret are cents.
