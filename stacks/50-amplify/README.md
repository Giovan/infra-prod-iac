# 50-amplify — one Amplify Hosting app per state file

Amplify Hosting for Git-connected web frontends (e.g. the Flutter web CRM).
Applied once per app, with its own state, so one app is never in another's
plan — the same discipline `stacks/30-app` uses for ECS apps.

Amplify Hosting is standalone: no VPC, no load balancer, no dependency on the
`20-workload` platform. This stack owns the app shell — repository connection,
branch, environment variables, the SPA rewrite, cache headers and tags. The
build itself is driven by the repository's `amplify.yml` (kept authoritative
via `use_repo_build_spec = true`), so what the site is built with lives with
the code, not in the console.

```bash
cp envs/example.tfvars.example envs/<app>.tfvars
cp backends/example.hcl.example backends/<app>.hcl
$EDITOR envs/<app>.tfvars backends/<app>.hcl

TF_VAR_access_token=<github token> make amplify-apply APP=<app>
```

## The GitHub token

The repository connection needs a GitHub token with repo access. It is
**write-only** in the Amplify API — Terraform sends it once and never reads it
back, so it does not appear in later plans. Pass it out of band:

```bash
export TF_VAR_access_token=ghp_xxx
make amplify-apply APP=support-qa-crm
```

Leave it unset (null) to keep an existing connection untouched — useful right
after importing an app first connected in the console.

## Adopting an app created in the console

`support-qa-crm` (app id `d3bkk6q69m7zbs`) was first created in the console. To
bring it under Terraform without recreating it, import the app and its branch
before the first apply:

```bash
make amplify-init APP=support-qa-crm
terraform -chdir=stacks/50-amplify import -var-file=envs/support-qa-crm.tfvars \
  module.amplify.aws_amplify_app.this d3bkk6q69m7zbs
terraform -chdir=stacks/50-amplify import -var-file=envs/support-qa-crm.tfvars \
  module.amplify.aws_amplify_branch.this d3bkk6q69m7zbs/qa

make amplify-plan APP=support-qa-crm   # expect only in-place updates
make amplify-apply APP=support-qa-crm
```

The first plan after import will show the build spec moving to the repo's
`amplify.yml` (the console app carried an empty inline spec), the SPA rewrite,
the cache headers and the tags being set — which is the whole point: the drift
becomes managed.

## What one app owns

Its own Amplify app, one branch, its environment variables, rewrite rules,
custom headers and — optionally — a custom domain association. Its own state.

## Custom domain

Off by default; the app is reachable on `https://<branch>.<id>.amplifyapp.com`.
For a real hostname, set `domain_name` (and `domain_sub_domains`) — but note DNS
still lives in Cloudflare, so the validation records Amplify emits have to be
created there, the same as the ALB certificate flow in the main README.
