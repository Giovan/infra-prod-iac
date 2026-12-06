# UrbaniProd — prod environment infrastructure

Terraform that builds the prod environment for Urbani in AWS account
**UrbaniProd (`562974826616`)**, `us-east-2`: a three-tier VPC running two ECS
tasks behind one load balancer against two Postgres databases, a Valkey cache
and an MSK cluster — none of which have a path to the internet — with a logged
bastion as the only human way in, alarms on every tier, and a budget that
shouts before the bill does.

It is production's topology at prod sizing. A prod environment that differs in
shape from production tests something other than production, so the tiers, the
isolation and the access path are identical; only the instance classes,
redundancy and retention are dialled down.

Built for AWS provider 6.x and Terraform (or OpenTofu) 1.10+.

## The account

One account, one environment:

| | |
|---|---|
| Account | UrbaniProd, `562974826616` |
| Region | `us-east-2` |
| Environment | `prod` — the only one, and it owns every account-wide setting |
| Resource prefix | `UrbaniProd-prod-` |
| VPC | `10.30.0.0/16`, 2 AZs |
| State | `s3://urbaniprod-tfstate-562974826616-us-east-2` |

Credentials decide where Terraform builds; nothing registers the account
anywhere. Export a profile for UrbaniProd and apply:

```bash
AWS_PROFILE=urbani-prod make workload-apply ENV=prod
```

`make whoami` prints the account those credentials actually resolve to, and is
worth running before the first apply of the day.

The real guard is in the env file rather than in your shell history:

```hcl
account_id = "562974826616"
```

With it set, the plan fails before creating anything if the credentials resolve
somewhere else. That is the whole reason it is there — it is what stops a
mistyped profile from building prod on top of something that is not prod.

`stacks/10-organization` builds an AWS Organization from a bare management
account. UrbaniProd already exists, and `aws_organizations_account` creates
accounts rather than adopting them, so that stack is **not** part of this path
and nothing here depends on it.

## What gets created

```
                          internet
                              │
                    ┌─────────┴─────────┐
   public subnets   │  ALB  (:80/:443)  │   NAT gateways
   one per AZ       └─────────┬─────────┘
                              │  sg ref, container port only
                    ┌─────────┴─────────┐
   private app      │  ECS, 2 tasks     │   bastion (no public IP,
   subnets          │  Fargate + Spot   │   logged Session Manager only)
                    └─────────┬─────────┘
                              │  sg ref, :5432 :6379 :9098
                    ┌─────────┴──────────────────┐
   private data     │ RDS pg   primary           │  no default route,
   subnets          │ Valkey   cluster mode      │  no internet,
                    │ MSK      SASL/IAM only     │  either way
                    └────────────────────────────┘
```

- Three subnet tiers across 2 AZs. The data tier's route tables carry no
  default route at all, so nothing down there has an internet path in either
  direction, independent of any security group.
- An S3 gateway endpoint on the app tier, plus a **Secrets Manager interface
  endpoint**: database credentials are resolved inside the VPC rather than out
  through NAT to the public endpoint, and an endpoint policy limits it to this
  account's principals and this account's secrets. The other interface
  endpoints (ECR, CloudWatch Logs, Session Manager) stay off because they bill
  per AZ per hour and that traffic has no comparable argument for privacy —
  see [Cost](#cost).
- ECS service with 2 tasks on ARM64 Fargate, deployment circuit breaker with
  rollback, ECS Exec, and CPU/memory target-tracking autoscaling between 2 and
  6. Two rather than one, because rolling deployments and ALB health checks are
  most of what prod exists to exercise and one task cannot show them.
- Two Postgres instances, `publicly_accessible = false`, KMS-encrypted storage,
  `rds.force_ssl = 1`, and master passwords generated and rotated by AWS in
  Secrets Manager — the plaintext never enters Terraform state.
- Optionally a MongoDB-compatible DocumentDB cluster, off by default. See
  [Document storage](#document-storage-mongodb).
- Valkey in cluster mode, encrypted in transit and at rest, with IAM
  authentication instead of a shared password. Valkey is the Redis fork and
  speaks the Redis wire protocol, so any Redis client works against it
  unchanged — the tasks receive it as `REDIS_ENDPOINT` and friends.
- MSK with SASL/IAM as the only listener, TLS in transit and between brokers, and
  a client policy scoped to this cluster's topics and consumer groups.
- A bastion with no inbound rules and no public IP, reachable only through
  Session Manager, with every shell session transcribed to CloudWatch and
  patched on a schedule. See [Reaching the data tier](#reaching-the-data-tier).
- Logs from every tier: container, ECS Exec, VPC flow, load balancer access,
  Postgres, Valkey slow and engine, MSK broker, and bastion session transcripts.
- Thirty kinds of CloudWatch alarm — around 35 actual alarms here, since the
  database, cache, broker and NAT ones are per instance — plus a dashboard, a
  monthly budget with a forecast alert, and per-service cost anomaly
  detection. `terraform output alarm_names` lists exactly what is
  watching. See [Monitoring](#monitoring-and-alarms) and
  [Cost guardrails](#cost-guardrails).

## Compute: Fargate, and the EC2 option

prod runs on Fargate Spot, every task of it:

```hcl
compute_mode           = "fargate"
fargate_on_demand_base = 0     # nothing pinned to on-demand
fargate_spot_weight    = 1     # everything on Spot, ~70% off
```

Fargate is the right answer for an environment that idles. There is no instance
to pay for when nobody is testing, and nothing to patch. Spot for all of it is
a cost decision made on 2026-09-29: with twelve single-task apps, an on-demand
base of one per app *was* the whole Fargate bill. What a reclaim costs is a
minute or two of 503 for that app while ECS places a replacement; an app whose
test run must not be interrupted sets `fargate_on_demand_base = 1` in its own
tfvars and pays about $10 a month more for it. Graviton tasks have been able to
run on Fargate Spot since October 2024.

The same module also runs Graviton EC2 behind an ECS capacity provider, which
is what a production environment wants once tasks run all the time: you pay for
the instance rather than a per-task premium, several tasks bin-pack onto each
host, and the Spot majority above the on-demand base is where the saving comes
from. Switching is `compute_mode = "ec2"` plus the `ec2_*` variables — no module
change. It is not worth it here, because there is nothing steady to bin-pack.

| | `prod`, as shipped | what a production environment would set |
|---|---|---|
| ECS compute | Fargate | EC2, Graviton, capacity provider |
| Placement | all tasks on Fargate Spot | 1 on-demand instance, rest Spot |
| NAT | one, shared | one per AZ |
| Interface endpoints | off | on |
| Postgres | `db.t4g.micro`, single-AZ | `db.t4g.medium`, Multi-AZ |
| Cache | `cache.t4g.micro`, no replica | `cache.m7g.large` + replica |
| Kafka | 2 brokers | 3 brokers |
| Deletion protection | off | on |

## Layout

```
modules/
  network/               VPC, three subnet tiers, NAT, endpoints, flow logs
  alb/                   ALB, target group, listeners, security group
  ecs-service/           cluster, task definition, service, autoscaling,
                         and the EC2 capacity provider when compute_mode = ec2
  rds-postgres/          subnet group, parameter group, N instances, shared SG
  documentdb/            MongoDB-compatible cluster, off by default
  elasticache-valkey/    cluster-mode Valkey, IAM auth users, client policy
  msk/                   brokers, configuration, SASL/IAM client policy
  bastion/               SSM-managed instance, logged session documents,
                         operator policy, patch schedule
  observability/         alert topic, alarms, dashboard, budget, anomaly
                         detection, log-derived metrics
  ecs-app/               one application on the shared platform: target group,
                         host rule, cluster and service, opt-in data access
  cloudtrail/            trail, locked log bucket, CIS-derived alarms
  guardduty/             detector, Fargate runtime monitoring, findings to SNS
  aws-config/            recorder, delivery bucket, managed rule set
  security-hub/          standards subscriptions, findings to SNS
  account-hardening/     account-wide defaults and IAM Access Analyzer
stacks/
  00-backend/            S3 state bucket (local state, run once)
    envs/prod.tfvars         bucket name and region for UrbaniProd
  15-account-security/   CloudTrail, GuardDuty, Config, Security Hub, account
                         defaults; applied once per account, before the workload
  20-workload/           the platform, applied once
    envs/prod.tfvars         every value that makes this prod rather than production
    backends/prod.hcl        where the state lives (gitignored; .example committed)
  30-app/                one application, applied once per app
    envs/<app>.tfvars      the image, the host name, the rule priority
    backends/<app>.hcl     its own state key, so apps never share state
  40-organization-guardrails/
                         org trail, delegated admins, SCPs — from the
                         MANAGEMENT account, against the existing organization
  45-identity/           Identity Center permission sets for UrbaniProd — from
                         the MANAGEMENT account, in Identity Center's region
  10-organization/       not used here — builds an org from scratch
tools/
  ecr-pipelines/         one CodePipeline per app repository, building into its
                         own ECR repo; units.tsv maps GitHub repo -> ECR repo
  team-kit.py            renders the shareable database-access kit
  db-user.sh             creates a teammate's Postgres role through the bastion
docs/
  SECURITY.md            the layers, why each lives where it does, OU vs org
  SCALING.md             what breaks first, and what to change when it does
```

The modules are deliberately environment-agnostic: everything that makes this
prod rather than production lives in `envs/prod.tfvars`. A second environment is a
second file, not a second copy of the modules — see
[Adding a second prod environment](#adding-a-second-prod-environment).

## Prerequisites

- Credentials for UrbaniProd (`562974826616`) that can create IAM roles, VPCs
  and RDS. `make whoami` confirms which account you actually have.
- The AWS CLI with the Session Manager plugin, for reaching the bastion.
- An email address for alerts. Put it in `alert_emails` before the first apply
  and click the confirmation link AWS sends; until somebody does, the alarms
  fire into a topic with no subscribers.
- On a brand new account, be ready for two things that are not the config's
  fault: Cost Explorer can take up to 24 hours to initialise, which makes
  `aws_ce_anomaly_monitor` fail on a day-one apply, and default service quotas
  are low. Check the Fargate vCPU, Elastic IP and MSK broker limits in Service
  Quotas if an apply is refused for capacity rather than permissions.

**Disk.** The AWS provider is ~760 MB, and Terraform installs one copy per
stack directory — twice, since `make validate` uses its own data dir — which
turns this checkout into 9 GB. The Makefile points every init at a shared
cache (`~/.terraform.d/plugin-cache`) so each stack holds a symlink instead.
If you run `terraform` directly rather than through `make`, add the same to
`~/.terraformrc`:

```hcl
plugin_cache_dir = "~/.terraform.d/plugin-cache"
```

`make slim` converts an already-bloated checkout without touching state or
backend records.

## Running it

### 1. State bucket, once

```bash
AWS_PROFILE=urbani-prod make backend-apply ENV=prod
```

Keeps local state on purpose — it is what creates the bucket everything else
stores state in, so it cannot store its own state there. It creates
`urbaniprod-tfstate-562974826616-us-east-2`: versioned, encrypted, public access
blocked, plaintext transport denied, old versions expired after 90 days.

Keep the resulting `stacks/00-backend/terraform.tfstate` somewhere durable. If
it is ever lost, `make backend-import ENV=prod BUCKET=<name>` adopts the existing
bucket back rather than trying to create a second one.

### 1b. Security baseline, once per account

```bash
$EDITOR stacks/15-account-security/envs/prod.tfvars   # alert_emails
AWS_PROFILE=urbani-prod make security-apply ENV=prod
```

Before the workload, so its first apply is already on the record. CloudTrail
with an Object-Locked bucket, GuardDuty, Config, Security Hub, account-wide
defaults, and eleven alarms on identity and tooling changes, all on a security
alert topic separate from the operational one. In prod, Config and Security Hub
have been off since 2026-10-16 (`enable_config`, `enable_security_hub`):
recording every resource continuously cost more than any workload service,
because every ECS deployment produces hundreds of configuration items. [docs/SECURITY.md](docs/SECURITY.md)
explains each and why the organization-level half also matters.

### 2. Fill in the two things only you know

```bash
$EDITOR stacks/20-workload/envs/prod.tfvars
```

- **`alert_emails`** — the one field that must not stay empty. Every alarm,
  budget threshold and cost anomaly routes to this topic; an empty list creates
  all of them with nobody subscribed, and Terraform reports success either way.
  AWS sends each address a confirmation link that a human has to click.
- **`container_image`** — the prod tag in your own ECR repository. It ships
  pointing at a placeholder nginx image so the first apply produces something
  that passes a health check.

The backend config is committed as `backends/prod.hcl.example` and already copied
into place at `backends/prod.hcl`. Edit it only if you changed the bucket name in
step 1.

### 3. Build it

```bash
make whoami                    # confirm 562974826616 before anything else
make workload-plan  ENV=prod
make workload-apply ENV=prod
```

`ENV=prod` is the default, so bare `make workload-plan` does the same thing. It
is spelled out here because the habit is what keeps a second environment
honest later.

Expect the first apply to take 30–40 minutes; MSK and RDS are most of that.

### 4. Find your way around

```bash
make workload-output ENV=prod   # everything
make connect                  # bastion and database commands, real values
make monitoring               # alert topic, dashboard link, log groups
make cost                     # the spend controls in force
make alarms                   # which alarms are in ALARM right now
```

`make connect` is empty until the apply completes — Terraform only writes
outputs on success.

## Access: humans and CI

The account has no IAM users and no access keys, and once the organization
guardrails are attached it cannot have any. Two things replace them.

### Humans: IAM Identity Center

Urbani's Identity Center lives in the management account, in **us-east-2**.
The workload is in us-east-2. That is not a conflict: Identity Center has one
home region per organization and its APIs answer only there, but what it
produces is an IAM role in the prod account, and IAM is global. The two regions
meet in exactly one file, `~/.aws/config`, where `sso_region` is Identity
Center's and `region` is the workload's.

[`stacks/45-identity`](stacks/45-identity) creates two permission sets and
assigns them to 562974826616, from the management account:

| Set | Grants | Session |
|---|---|---|
| `UrbaniProd-Admin` | AdministratorAccess — runs Terraform | 4 h |
| `UrbaniProd-Developer` | ViewOnlyAccess + `UrbaniProd-prod-developer` (logs, ECS Exec, redeploys) + `UrbaniProd-prod-bastion-operator` | 8 h |

The two named policies are created by the workload stack ([`access.tf`](stacks/20-workload/access.tf)),
so the order is workload first, identity second. The bootstrap is itself an
Identity Center login: `~/.aws/config` carries a `urbani-prod` profile that
signs in through the organization's instance as the predefined
`AdministratorAccess` set on 562974826616, and that is what applies the
first three stacks. No IAM user is ever created. Once `UrbaniProd-Admin` works,
remove that assignment or keep it deliberately:

```bash
AWS_PROFILE=urbani-management make identity-apply
make identity-output            # cli_config to paste, next_steps to do by hand
aws sso login --profile urbani-prod && make whoami
```

ECS Exec sessions are encrypted with the workload key, and the key policy
does not trust IAM alone: `kms_operator_permission_sets` in `envs/prod.tfvars`
lists both sets by name, which is the second half of the grant. MFA is an
Identity Center setting (Settings → Authentication → Always-on) that Terraform
cannot make for you.

### CI: GitHub Actions through OIDC

No key is stored in GitHub. A workflow asks GitHub for a signed token that
says which repository and environment it is running for, and trades it with
STS for one hour of a role. The platform registers GitHub's issuer once as an
identity provider; each app that sets `github_repository` gets its own
`<prefix>-<app>-deploy` role whose trust policy names that repository and the
`prod` environment only. The role can push that app's image and roll that app's
service, nothing else.

```bash
# stacks/20-workload/envs/prod.tfvars
enable_github_oidc     = true
github_organization    = "<org>"       # as in github.com/<org>
github_organization_id = "<numeric>"   # gh api orgs/<org> --jq .id — pins the trust to the id, not the name

# stacks/30-app/envs/auth.tfvars
github_repository = "auth"
```

`make app-output APP=auth` prints the complete workflow to commit, with the
role ARN, image, cluster and service filled in. Create a GitHub environment
named `prod` in the repository and give it required reviewers: a job outside it
is refused by AWS, not by GitHub. See
[stacks/30-app/README.md](stacks/30-app/README.md#deploying-from-github-actions)
for the details, including the one-line `gh api` call that puts the
organization id in the token when `github_organization_id` is set.

Terraform itself is still applied by a person holding `UrbaniProd-Admin`. A
plan-on-pull-request, apply-on-merge role is the next step once the first
applies are done; it is a larger role and deserves its own review.

### Testing deployments: the API test runner

[`tests/api`](tests/api) holds HTTP checks against the public prod hostnames,
run by newman from curated Postman collections: every app's health path, the
reads that need no identity, and a sign-in followed by reads with its token.
[`stacks/35-ci`](stacks/35-ci) runs them from CodeBuild after every ECS
deployment, on a schedule, and as the Test stage of each image pipeline
([`tools/ecr-pipelines`](tools/ecr-pipelines)), whose Deploy stage is what
rolls a freshly built image out.

```bash
make api-test APP=coupons                       # from here, through the hostnames
AWS_PROFILE=urbani-prod make ci-apply ENV=prod      # the runner; also ships tests/api to it
```

The same `tests/api/run.sh` runs in both places; nothing in it is specific to
CodeBuild, so moving the schedule to another CI is a matter of calling it.
Two things sit outside Terraform: a Cloudflare WAF rule that lets the runner
past the managed challenge, and the prod identities in the `prod/ci/api-tests`
secret. [`tests/api/README.md`](tests/api/README.md) has both.

### The AI troubleshooting assistant (proof of concept)

[`stacks/38-observability-poc`](stacks/38-observability-poc) is the backend
of the vendor proposal "Proactive Observability & AI Troubleshooting
Assistant", built with this repo's tools on this account's log sources. Every
five minutes a Lambda queries the ECS application log groups for error lines
and, only when there are some, asks Bedrock through a guardrail for an
evidence-based finding; a second Lambda validates it against the alert
contract, drops any quoted line that is not in the window, and stores it in
DynamoDB. A read-only API behind an API key serves live logs, stored alerts
and the service list to the dashboard, which is an application of its own.

```bash
make obs-test                                   # the Lambda unit tests, no credentials
AWS_PROFILE=urbani-prod make obs-apply ENV=prod     # also how a change under lambda/ ships
make obs-output                                 # API URL, key command, run-it-now command
```

Model calls are bounded three ways (no error lines means no call, one call
per error shape per service per hour, a daily cap) and a budget notifies the
alert topic. Anthropic models answer once model access is enabled in the
Bedrock console; until then the collector falls back to Amazon Nova. The
stack's [README](stacks/38-observability-poc/README.md) maps every step of the
proposal to what was built and lists where the two differ.

## Running more than one application

The platform above is built once. Applications are applied one at a time from
[`stacks/30-app`](stacks/30-app), each with its own state file, so creating,
redeploying or destroying one never puts another — or the platform — in the
plan.

```bash
make app-new   APP=checkout       # scaffolds the two files it needs
$EDITOR stacks/30-app/envs/checkout.tfvars
make app-apply APP=checkout

make apps                         # what exists
make app-output  APP=checkout     # URL, deploy, logs and exec commands
make app-destroy APP=checkout     # this app only
```

**Only three things differ between one app and the next**: the image, the host
name it answers on, and its listener rule priority. Everything else has a
working default.

```hcl
app                    = "checkout"
container_image        = "562974826616.dkr.ecr.us-east-2.amazonaws.com/checkout:prod"
ecr_repository_arns    = ["arn:aws:ecr:us-east-2:562974826616:repository/checkout"]
host_headers           = ["checkout.prod.urbani.mx"]
listener_rule_priority = 100

database_access     = ["primary"]
enable_cache_access = true
```

### What each app owns, and what it shares

| Per app | Shared |
|---|---|
| ECS cluster, service, task definition | VPC, subnets, NAT gateways |
| Task role, execution role, security group | Load balancer, its security group and listener |
| Target group and host listener rule | Postgres, Valkey, MSK |
| Two log groups, five alarms | KMS key, alert topic, bastion |
| Its own Terraform state | |

The ECS half is not a second implementation — `ecs-app` calls the same
[`ecs-service`](modules/ecs-service) module the platform's own service uses, so
an app gets the same cluster settings, encrypted ECS Exec logging, deployment
circuit breaker and autoscaling shape.

An app reaches nothing by default. `database_access`, `enable_cache_access` and
`enable_kafka_access` are each a security group rule *and* a credential grant,
and each injects the same `PRIMARY_DB_HOST`, `REDIS_ENDPOINT`, `KAFKA_*`
variables the platform's own service receives.

### Security defaults worth knowing

- **Image pull is scoped to the repositories you name.** `ecr_repository_arns`
  replaces the AWS managed execution policy — which allows pulling *any*
  repository in the account — with one limited to that app's repositories and
  its own log groups. Leave it empty only for a public image.
- **Container hardening is opt-in per app**, because it depends on the image:
  `readonly_root_filesystem`, `container_user`, `drop_linux_capabilities` and
  `writable_volumes`. The shipped example turns all of them on; if the app
  crash-loops on boot, its log group names the path it could not write.
  Fargate creates each writable volume owned by root, so an app running as
  another user gets `EACCES` on it; `chown_writable_volumes` fixes that with
  an init container that chowns the mounts to `container_user` before the
  app starts.
- **`egress_cidrs` defaults to the whole internet.** Narrowing it is the single
  most useful per-app change available, and it is per-app because the platform
  cannot know which third parties one application legitimately calls.
- **Tasks are reachable only from the load balancer's security group**, on one
  port, in private subnets with no public address — the same posture as the
  platform's own service. The one addition is Service Connect: with
  `enable_service_connect` on the platform, every app also admits the other
  apps' tasks on the proxy port, so they call each other as `http://<slug>`
  inside the VPC instead of through Cloudflare. See
  [Calling another app](stacks/30-app/README.md#calling-another-app).

### Two things that are shared state, and therefore have rules

**Listener rule priorities must be unique** across the load balancer, and
Terraform cannot allocate them: each app has its own state and cannot see the
others. Record them in
[`stacks/30-app/README.md`](stacks/30-app/README.md) before applying. A
collision is not silent — the second apply fails with `PriorityInUse`.

**Container ports come from a fixed list.** The load balancer may forward only
to the ports in `alb_target_ports` (`8080`, `3000`, `5000`, `8000` plus the
platform's own). A security group rule is identified by protocol, port and
source, so if each app added its own ALB egress rule, the second app on 8080
would fail on a duplicate. One list, one owner, no race. Needing another port
means adding it to `envs/prod.tfvars` and applying the platform first; the app
plan fails early with a message naming the allowed ports.

### Where data access is declared now

The platform's own rules are still one file,
[`data-access.tf`](stacks/20-workload/data-access.tf). Each app adds its own
from its own state, tagged and described with the app name. The single
reviewable view is now a command rather than a file:

```bash
make data-access
```

### Domain, TLS and Cloudflare

Hostnames look like `auth-prod.urbani.io`: one wildcard certificate on the apex,
one CNAME per app, all of it in Cloudflare. DNS is outside this repo on
purpose; what the repo gives you is every record to paste and the flags that
move the load balancer to HTTPS.

**1. Request the certificate.** In `envs/prod.tfvars`:

```hcl
create_certificate      = true
certificate_domain_name = "*.urbani.io"
```

Apply. The load balancer stays on HTTP; `make workload-output` shows
`cloudflare_records.certificate_validation` — the CNAMEs ACM needs.

**2. Create them in Cloudflare, DNS-only (grey cloud).** A proxied record
answers with Cloudflare's own addresses instead of the CNAME value, and
validation never completes.

**3. Attach it.** Set `certificate_validation_records_created = true` and apply
again. Terraform waits for ACM to issue, then the ALB gets an HTTPS listener
(TLS 1.2+) and port 80 becomes a permanent redirect. **Re-apply each app** —
that is what moves its host rule from the HTTP listener to the HTTPS one.

**4. Point each hostname at the load balancer.** `make app-output APP=auth`
prints `cloudflare_records` with the exact line:

```
auth-prod.urbani.io  CNAME  UrbaniProd-prod-alb-123456.us-east-2.elb.amazonaws.com
```

Proxied (orange cloud) with SSL/TLS mode **Full (strict)** gives you
Cloudflare's WAF and DDoS protection in front of the load balancer; the ACM
certificate satisfies "strict". Cloudflare passes the original `Host` header,
so the listener rule matches unchanged.

**5. Close the side door.** Once every hostname is proxied:

```hcl
alb_ingress_preset = "cloudflare"
```

The load balancer then accepts connections only from Cloudflare's published
ranges. Without this, anyone who resolves the ALB's own name connects to it
directly and the WAF protects nothing — it is the first thing anyone probing
the domain tries. Do the DNS first: switching the preset while a hostname is
still DNS-only breaks that hostname. `make cloudflare-ranges-check` confirms
the preset is still current against Cloudflare's published list.

Two things worth knowing before step 1:

- **A wildcard on the apex is valid for every `urbani.io` hostname, production's
  included.** If prod should not hold that, use `*.prod.urbani.io` and hostnames
  like `auth-prod.urbani.io`.
- **Before any DNS exists, an app is still testable.** The listener rule
  matches the `Host` header, not the address you connected to, so
  `curl -H 'Host: auth-prod.urbani.io' http://<alb-dns-name>/` works from step 1
  — until step 5 closes that path on purpose. `make app-output` prints the
  right smoke test for the platform's current state.

## Reaching the data tier

No database is reachable from anywhere but the ECS tasks and the bastion. The
bastion has **no inbound security group rules and no public IP**; sessions
arrive over the SSM agent's own outbound connection, so nothing has to be opened
towards it. Every human connection is authenticated by IAM, recorded in
CloudTrail, and — this is the part that is easy to leave half-built — logged.

```bash
make bastion ENV=prod              # logged shell
make tunnel  ENV=prod DB=primary   # Postgres on 127.0.0.1:15432
```

Then, in a second terminal:

```bash
psql "host=127.0.0.1 port=15432 sslmode=require dbname=appdb user=dbadmin"
```

The local ports start at 15432, not 5432, because most developers already run
a Postgres of their own on 5432 (Postgres.app, Docker): the tunnel would fail
to bind while `psql` connects to the local server and reports that it "does
not support SSL". `127.0.0.1` rather than `localhost` for the same reason —
`localhost` resolves to `::1` first, where a local server may be listening.
`make tunnel ... PORT=<n>` picks another port for one session.

`terraform output connect_commands` prints all of these with the real values
filled in, including the command to read each password out of Secrets Manager.

**GUI clients** (pgAdmin, DBeaver, TablePlus) connect the same way: keep
`make tunnel` running in a terminal and point the client at the fields
`connect_commands.gui` prints — host `127.0.0.1`, port `15432`, the database,
user `dbadmin`, SSL mode *require*. Do not use the
client's own SSH-tunnel feature; there is no SSH here, the tunnel is Session
Manager. The master password rotates every seven days, so a saved client
profile stops working weekly; the durable answer is a personal Postgres role
created with `dbadmin` once, with its own password and only the grants that
person needs.

### Giving the team access

Nobody on the team needs this repository. What they need is a permission
set, a database role of their own, and three small files:

```bash
make team-kit                                   # renders dist/team-kit/: prod-db, README.md, aws-config.ini
make db-user NAME=alice DB=primary              # her Postgres role; prints the password once
make db-user NAME=bob   DB=primary MODE=readonly
make db-user NAME=alice DB=primary DATABASES=all PASSWORD=keep   # later: the databases added by hand too, same password
```

`DB` names an instance; the role is granted on the database the platform
created there (`appdb`) unless `DATABASES` says otherwise. Table privileges
live inside each database, so one added by hand ([More logical
databases](DBA.md#more-logical-databases-on-the-same-instance)) needs naming
here before a teammate can read it, and they reach it with
`PGDATABASE=<name> ./prod-db psql primary`.

Share the `dist/team-kit/` folder as is; it holds no secrets (account id,
region, document names, the bastion's Name tag, database names, local ports).
The bastion instance id is discovered by tag at run time, so the kit survives
the bastion being rebuilt. A teammate then runs:

```bash
./prod-db check          # tools, sign-in, bastion
./prod-db login          # Identity Center, once a day
./prod-db psql primary   # tunnel + psql, tunnel closed on exit
./prod-db tunnel primary # or keep a tunnel for pgAdmin / DBeaver; ./prod-db gui primary prints the fields
```

Two things the kit cannot carry, both for the platform team to grant:

- **Membership of `UrbaniProd-developers`** in Identity Center. That group holds
  `UrbaniProd-Developer` on this account ([`stacks/45-identity`](stacks/45-identity)),
  which carries the bastion operator policy the tunnel needs and nothing that
  reads the master credential from a laptop.
- **A personal database role**, from `make db-user`. It is named after the
  person's username so `prod-db` finds it without configuration, it does not
  rotate, and `make db-user-drop` removes it when they leave. The master user
  is never handed out.

> **The master username.** `master_username` now defaults to `postgres`, which
> is what a `pg_dump` taken from a stock PostgreSQL expects to find as the owner
> of its objects. UrbaniProd's two instances were built before that and their
> master is still `dbadmin`: RDS has a `--master-username` on
> `create-db-instance` and none on `modify-db-instance`, so the name is fixed
> for the life of an instance and Terraform can only express a change to it as a
> replacement. Examples in this file that say `dbadmin` are correct for this
> account and will read `postgres` in the next one. A `postgres` role exists on
> both instances so restores that say `OWNER TO postgres` resolve.

### Why the access path is shaped this way

**The transcript is not optional.** Creating a log group does nothing on its
own: Session Manager only records a shell session if the *document* the session
was started with says to. The account-wide default document is a singleton, so
the bastion module ships its own — `<name>-bastion-shell` — which streams every
keystroke and every line of output to `/aws/ssm/<name>/bastion-sessions`,
encrypted with the workload KMS key. `AmazonSSMManagedInstanceCore` carries no
CloudWatch Logs permissions at all, so the instance role gets them explicitly;
without that the agent fails to stream and the log group stays convincingly
empty.

**Tunnels cannot be repointed.** The generic
`AWS-StartPortForwardingSessionToRemoteHost` document takes the remote host as a
parameter, which means anyone who can open a session can tunnel to anything the
bastion can reach. Instead there is one document per database with the endpoint
baked into the document body. `make tunnel DB=primary` reaches the primary and
nothing else.

**The operator policy enforces both.** `bastion_access.operator_policy` is the
IAM policy your humans need, and it is deliberately narrow:

- `ssm:StartSession` is scoped to this one instance, so it is not a key to every
  managed instance in the account.
- Its only usable documents are the logged ones, paired with
  `ssm:SessionDocumentAccessCheck`, which makes SSM **refuse** a session started
  with any document the caller was not explicitly granted. That is what closes
  the gap where somebody sidesteps the transcript, or tunnels elsewhere, by
  naming a different document.
- Terminating and resuming are limited to the caller's own sessions.

Attach it to whatever role your team assumes. Nothing else in the repo grants
session access, so until you attach it, only an administrator can connect.

**The password is read on the bastion, not on your laptop.** The workload key's
policy grants decrypt to workload roles — the bastion's is one, yours is not —
so the `read_password` command `make connect` prints works inside a bastion
shell and fails with `AccessDenied` from outside. That is deliberate. List the
roles your engineers assume in `kms_operator_principal_arns` only if they
genuinely need the credential on their own machines.

**Sessions expire.** 30 minutes idle and 4 hours maximum here — longer than a
production environment would allow, because a prod session is usually somebody
working through a failing test rather than an incident.

**The box is patched.** `AWS-RunPatchBaseline` runs weekly through Patch
Manager and reports compliance, so an unpatched long-lived bastion becomes
visible rather than merely likely. The user data only patches at first boot,
which for an instance that lives for months is not patching.

**sudo raises an alarm.** Because the transcript exists, a metric filter over it
turns privilege escalation inside a session into a CloudWatch alarm. Expected
during maintenance, and worth a second pair of eyes every time.

## Document storage (MongoDB)

`enable_documentdb = true` builds an Amazon DocumentDB cluster in the isolated
data tier. It speaks the MongoDB wire protocol, so an existing MongoDB driver
connects to it unchanged. It is **off by default**, because it is a cluster
rather than a single instance and is the second largest line this stack can add
after MSK.

Shaped like the Postgres module deliberately: no public endpoint, no route to
the internet, storage encrypted with the workload key, TLS enforced by the
cluster parameter group, audit and profiler logs to CloudWatch, and the master
password generated and rotated by AWS in Secrets Manager so it never enters
Terraform state. The tasks receive `MONGO_HOST`, `MONGO_PORT`, `MONGO_USER`,
`MONGO_TLS` and `MONGO_READER_HOST`, with `MONGO_PASSWORD` resolved from
Secrets Manager by the ECS agent at task start.

```hcl
enable_documentdb         = true
documentdb_instance_class = "db.serverless"   # or db.t4g.medium
documentdb_instance_count = 2
```

`db.serverless` bills per capacity unit-hour and falls back to
`documentdb_serverless_min_capacity` (0.5, the AWS floor) when idle, which
suits an environment like this one that goes quiet. `db.t4g.medium` is the
cheapest provisioned class and wins once load is steady enough that a fixed
instance beats a variable one. `documentdb_serverless_max_capacity` is the cost
ceiling, so set it deliberately.

Reach it through the bastion like anything else in the data tier:

```bash
make tunnel ENV=prod DB=mongodb    # 127.0.0.1:37017
mongosh --tls --tlsAllowInvalidHostnames --host 127.0.0.1:37017 --username docdbadmin
```

`--tlsAllowInvalidHostnames` is needed only because the tunnel presents the
cluster's certificate on `127.0.0.1`; the connection is still TLS.

### When DynamoDB is the better answer

DocumentDB is the right choice when you need MongoDB itself — an existing
codebase, aggregation pipelines, ad-hoc queries, or a driver you are not going
to rewrite. It is a poor choice as a generic "somewhere to put documents",
because it bills per instance-hour whether or not anything is using it.

If you are starting fresh and only need a document store, **DynamoDB is
usually the better fit for this stack**: on-demand billing means an idle table
costs essentially nothing, there is no cluster to size, patch or fail over, and
no VPC footprint at all. What you give up is real: no ad-hoc queries, no joins,
no aggregation framework, and access patterns you must design up front because
changing them later means a migration.

This repo does not ship a DynamoDB module — a table is a handful of lines and
its shape depends entirely on your access patterns, so a generic module would
be a liability rather than a convenience. The task role is the thing to grant
access to, the same way the cache and Kafka client policies are attached.

## Monitoring and alarms

`modules/observability` is handed only what the environment actually built, so
an environment without Kafka carries no Kafka alarms rather than a set that sits
in `INSUFFICIENT_DATA` forever. Everything publishes to one SNS topic per
environment — point a pager, a webhook or AWS Chatbot at
`monitoring.alert_topic_arn`.

| Tier | Alarms |
|---|---|
| Load balancer | ELB 5xx, target 5xx, p90 latency, unhealthy targets, **no** healthy targets |
| ECS | service CPU, memory, tasks below the autoscaling floor, tasks pinned at the ceiling |
| EC2 fleet | container instances at `ec2_max_size` |
| Postgres | CPU, free storage, freeable memory, connections, and CPU credit balance on `db.t*` |
| DocumentDB | per-instance CPU, connections, freeable memory, buffer cache hit ratio, CPU credits on `db.t*`, cluster replica lag |
| Valkey | engine CPU, memory usage, evictions, replication lag |
| MSK | per-broker disk, per-broker idle CPU, offline partitions, under-replicated partitions |
| NAT | bytes processed per hour, source port exhaustion |
| Bastion | status checks, sudo in a session |
| Logs | application error lines, rejected flows (opt-in) |

A few of these are deliberate rather than obvious:

- **`CPUCreditBalance` on burstable Postgres.** `db.t4g.*` runs on CPU credits,
  and a throttled instance looks *idle* — so the CPU alarm cannot catch this,
  and it is exactly the failure mode these instance classes have.
- **`HealthyHostCount` treats missing data as breaching.** An empty target group
  emits nothing, and that is precisely the outage this alarm exists to catch.
- **`EngineCPUUtilization`, not `CPUUtilization`, for Valkey.** It is
  single-threaded per shard, so the host-level figure understates saturation on
  a multi-core node.
- **`BufferCacheHitRatio` on DocumentDB.** The leading indicator for the memory
  alarm next to it: the cache stops absorbing reads before free memory bottoms
  out, so queries start hitting storage while CPU still looks healthy.
- **Tasks pinned at the autoscaling ceiling is an alarm.** Target tracking will
  happily sit at `task_max_count` for a week; otherwise the bill is the only
  thing that would tell you.

`alarm_thresholds` in `envs/prod.tfvars` overrides any single threshold; the
defaults are sized for the shipped instance types and are listed in
`modules/observability/variables.tf`. prod runs three evaluation periods and
looser thresholds on purpose — this environment is expected to be broken
sometimes, and a pager that cries wolf in prod gets muted in production too.

The dashboard (`monitoring.dashboard_url`) shows the same metrics the alarms
watch, in the order you would read them during an incident: what the user sees,
then what is serving them, then what they are reading from, then what it costs.

## Cost guardrails

Four layers, because they fail in different ways.

**The budget, and specifically its forecast threshold.** A monthly cost budget
with alerts at 50, 80 and 100 percent of actual spend, plus one at 100 percent
of *forecast*. The forecast alert is the only one that arrives while the month
is still running and something can be done about it; the actual-spend
thresholds mostly confirm it afterwards. prod forecasts at 90 percent, because a
non-production environment drifting upward is the most common way an account's
bill doubles without anybody deciding to.

**Cost anomaly detection.** A per-service monitor with a dollar threshold on
total impact. This catches the shape of peak a fixed budget cannot see: one
service quietly tripling while the account total stays under the limit.

**Alarms on the things that cost money before they cost money.** The ECS
autoscaling ceiling, the EC2 fleet maximum, and NAT bytes processed per hour —
NAT is billed per GiB and in this stack is already a larger line than the
compute. These fire in minutes, not on the next billing cycle.

**The spend brake, opt-in.** `enable_budget_action` attaches a deny policy to
the roles you name when the budget is crossed. It is the only control here that
refuses spend rather than reporting it, and it is off by default because it can
break a deployment. `budget_action_approval_model = "MANUAL"` (the default when
enabled) means AWS asks rather than acts, and a human applies it from the
console. It blocks *new* expensive resources — `ec2:RunInstances`,
`rds:CreateDBInstance`, `ecs:RunTask` and friends — and does not touch the
autoscaling already running, whose calls come from service-linked roles this
policy is not attached to. It is a brake, not a circuit breaker.

Two things worth knowing before you rely on any of it:

- **`enable_billing_alarm` is off by default.** The `AWS/Billing`
  `EstimatedCharges` metric is only published in the account that pays the
  bill. In a member account of an organization somebody else manages, it never
  has data and the alarm sits in `INSUFFICIENT_DATA`. Turn it on in a standalone
  or management account, after switching billing alerts on in the billing
  console. The budget and the anomaly monitor do work in a member account.
- **Budgets and Cost Explorer need billing access in the target account.** In an
  organization, member-account access to Cost Explorer is a setting in the
  management account. Without it, `enable_cost_anomaly_detection` will fail to
  apply — set it to `false` and rely on the budget.

## Account-wide settings

Most of what this stack creates is per-environment. Four things are not: they
belong to the account, and exactly one environment may own each.

prod is the only environment in UrbaniProd, so it owns all four and there is
nothing to coordinate:

| Variable | What it owns | Set here |
|---|---|---|
| `manage_ecs_account_settings` | The `awsvpcTrunking` ECS account setting | `true` |
| `manage_account_session_defaults` | The `SSM-SessionManagerRunShell` default document | `true` |
| `enable_cost_guardrails` | A budget, which counts the whole account | `true` |
| Cost anomaly monitor | Account-scoped | follows the above |

`manage_account_session_defaults` is the one worth understanding: it means even
a bare `aws ssm start-session` that names no document is transcribed, not only
sessions opened through this stack's own documents.

### Adding a second prod environment

The account is sized for more than one. Copy `envs/prod.tfvars` to
`envs/<name>.tfvars` and `backends/prod.hcl` to `backends/<name>.hcl`, then change
four things:

1. **`environment`** — every resource name carries it, so this is what keeps the
   two apart.
2. **`vpc_cidr`** — `10.31.0.0/16`, `10.32.0.0/16` and so on. Non-overlapping
   matters even inside one account, the moment anything is peered.
3. **`key`** in the backend config — `workload/<name>/terraform.tfstate`. Two
   environments sharing one state key is the single mistake here with no easy
   recovery.
4. **The account-wide settings above, set to `false`.** Otherwise the two state
   files overwrite each other's account settings on every apply.

The budget is the one that bites. A budget counts the account it lives in, not
the environment, so two whole-account budgets in one account means the smaller
fires on the larger's spend immediately. Either leave
`enable_cost_guardrails = false` in the new environment and let the `prod` budget
cover the account, or activate the `environment` cost allocation tag in the
management account and give each a filter:

```hcl
budget_tag_filter = { environment = "prod" }
```

## Design notes

**Why data-tier ingress lives in the stack, not the data modules.** The ECS
module consumes database endpoints, cache endpoints, Kafka bootstrap servers and
IAM policies from all three; if those modules also consumed the ECS security
group, they would depend on each other and Terraform would refuse to build the
graph. Every path into the data tier is declared in
[`data-access.tf`](stacks/20-workload/data-access.tf) instead, which has the side
benefit that reviewing data exposure means reading one short file.

**Why the cache is in cluster mode with one shard.** It costs nothing today and
it forces the client to be cluster-aware from the start, so adding shards later
is a change to `cache_shards` rather than a client rewrite. It is the cheapest
scaling decision in the stack and it is made by setting a variable.

**Why neither the cache nor Kafka has a password.** Valkey uses ElastiCache IAM
authentication and MSK uses SASL/IAM, so both authenticate the task role directly
and there is no long-lived credential to store, rotate or leak. The application
does need client libraries that support IAM auth and TLS.

**Why the ALB egresses to a CIDR rather than a security group.** Same reason in
the other direction. The tasks' ingress rule references the load balancer's
security group precisely; the return path is bounded to the VPC CIDR on the
container port.

**Why `desired_count` is ignored after creation.** The autoscaler owns the task
count once it exists. `task_count` sets both the initial count and the
autoscaling floor, so raising it still raises the number of running tasks — it
just gets there through the autoscaling target rather than a direct write.

**Why passwords are never variables.** `manage_master_user_password` has RDS
generate the credential, store it in Secrets Manager and own its rotation.
Terraform only ever handles the secret's ARN. The ECS agent resolves it at task
start, so it never appears in the task definition either.

**Why the KMS key policy names alerting services.** The alert topic is encrypted
with the workload key, and SNS refuses a publish from CloudWatch, Budgets or
Cost Explorer unless those principals can generate a data key for it. Without
those statements the alarms would appear to work and quietly deliver nothing,
which is the worst available failure mode.

**Why ALB access logs use SSE-S3 rather than the workload key.** The log
delivery path cannot be granted use of a customer-managed key without also
making that key usable by a service principal with no source condition worth
writing.

## Cost

Rough monthly figures for this environment in `us-east-2`, at the committed
defaults. Estimates, not a quote — verify against the pricing calculator.

| Line | Monthly | Notes |
|---|---|---|
| Postgres | ~$125 | `primary` only: `db.t4g.large` (~$94) + 270 GiB gp3 (~$31) |
| ECS compute, apps | ~$55 | 12 apps × 1 task, 0.5 vCPU / 1 GiB, all Fargate Spot |
| NAT gateway | ~$35 | one, shared across both AZs, plus per-GiB processing |
| ALB | ~$20 | plus LCU |
| Secrets Manager endpoint | ~$15 | 2 AZs; keeps credential traffic inside the VPC |
| Valkey | ~$12 | 1 × `cache.t4g.micro`, no replica |
| Logs, alarms, dashboard | ~$10 | ~80 alarms at $0.10 and log ingestion; Container Insights off |
| Secrets Manager, KMS, ECR | ~$8 | |
| Bastion | ~$7 | `t4g.micro`, running whether or not anyone connects |
| ECS compute, platform | ~$5 | 1 Fargate Spot task behind the default target group |
| MSK | $0 | `enable_kafka = false` |
| Other interface endpoints | $0 | disabled; that traffic takes NAT instead |
| **Total** | **~$285** | budget set at $350 |

Where the money actually goes, and what to do about it:

- **The primary database is nearly half the bill**, and a quarter of that is
  storage: 270 GiB from the production import, which RDS cannot shrink; it
  only goes away by dumping into a fresh, smaller instance. The class is the
  next lever: `db.t4g.medium` is about $47 a month less for half the memory,
  and the resize attempted on 2026-09-29 was refused only because the AZ had
  no capacity of that class at the time. `reporting` was removed the same
  day: no app named it and nobody connected to it.
- **Every app task was on-demand until 2026-09-29.** `fargate_on_demand_base`
  defaults to 1, and with one task per app that base *was* the task, at about
  $14 a month each. Spot for all of it is roughly $120 a month less; see
  [Compute](#compute-fargate-and-the-ec2-option) for what a reclaim costs.
- **Container Insights was most of the CloudWatch line.** It bills custom
  metrics per cluster, and there is a cluster per app: thirteen of them at
  roughly $10 each. `container_insights = false` in the platform tfvars turns
  it off everywhere, and the task-count alarms read the target groups instead.
  Flow logs are the other real dial: `flow_logs_traffic_type = "REJECT"` at a
  600-second interval cuts their ingestion by an order of magnitude. Retention
  is *not* a lever — ingestion is $0.50 per GiB and storage $0.03, so cutting
  `log_retention_days` saves cents and loses the transcripts.
- **Valkey is already the smallest node there is**, and six apps reach it over
  IAM auth. Nothing to take from it.
- **NAT is billed per GiB processed, not only per hour.** A suite that pulls
  container images or fixtures on every run is the usual reason this line
  moves. That is what the NAT throughput alarm watches, and it is the crossover
  where adding `ecr.api`, `ecr.dkr` and `logs` to
  `interface_endpoint_services` starts paying for itself. Each endpoint is
  about $7.30 per AZ per month, so the module's full set of seven across two
  AZs is roughly $100 — most of a prod bill, which is why the list is explicit
  rather than all-or-nothing.
- **What is left is the shape.** NAT, the load balancer, the endpoint and the
  bastion are about $75 a month whatever runs behind them. Below that, the
  next lever is task size: `task_cpu = 256` / `task_memory = 512` halves the
  Fargate line again, and two weeks of `AWS/ECS` `MemoryUtilization` says
  which apps can take it.

## Tearing down

```bash
make workload-destroy ENV=prod
```

prod is meant to be destroyed and rebuilt, so nothing here refuses to go:
`db_deletion_protection` and `alb_deletion_protection` are off,
`db_skip_final_snapshot` is on, and `alb_access_logs_force_destroy` lets the
log bucket empty itself.

Two things survive a destroy on purpose:

- **The state bucket**, from `stacks/00-backend`. Destroy that only when you are
  finished with the account entirely.
- **Secrets Manager secrets** holding the database passwords, which AWS
  schedules for deletion after a recovery window rather than removing at once.
  A rebuild inside that window collides on the name; clear it with
  `aws secretsmanager delete-secret --force-delete-without-recovery`.

## Growing

[`docs/SCALING.md`](docs/SCALING.md) is the playbook: what runs out first
starting from these defaults, the metric and threshold that tells you it is
happening, and the variable in this repo to change. Most of its signal rows now
have an alarm behind them.

The short version of what to think about before you build, because it is much
cheaper now than later:

- **`subnet_newbits = 6`** instead of the default 8 if the environment will get
  large. Every task takes an IP from an app subnet; the default `/24`s hold about
  753 tasks across three AZs and subnets cannot be resized afterwards.
- **Keep VPC CIDRs non-overlapping.** prod holds `10.30/16`, clear of the
  `10.10/16` and `10.20/16` already in use elsewhere at Urbani. Overlapping
  ranges are what make Transit Gateway impossible later, and renumbering a
  live VPC is a rebuild.
- **Leave `kafka.t3.small` before it hurts.** It is burstable, and exhausting CPU
  credits does not degrade gracefully.
- **Pick `task_count` from a load test, not from this repo.** `task_count` is
  where the service starts, `task_min_count` how far autoscaling may shrink it,
  and `task_max_count` the ceiling — which is also the cost ceiling the
  `ecs-at-autoscaling-ceiling` alarm watches. prod ships at 2 because that is the
  smallest number that still exercises multi-task behaviour, not because it is
  a measurement of anything.

## Security

Three layers, in [docs/SECURITY.md](docs/SECURITY.md). The short version:

- **Inside the account** ([`15-account-security`](stacks/15-account-security)):
  CloudTrail on an Object-Locked bucket, GuardDuty with Fargate runtime
  monitoring, Config and Security Hub (both off in prod since 2026-10-16, on
  cost), account-wide defaults, alarms on every identity and tooling change.
  Fast, and — like anything an account
  administrator owns — switchable off by an account administrator.
- **In the workload** ([`20-workload`](stacks/20-workload)): a KMS key policy
  that IAM alone cannot override, a Secrets Manager endpoint with an account
  perimeter, image pulls scoped to the app's repository.
- **At the door** ([`45-identity`](stacks/45-identity), [`access.tf`](stacks/20-workload/access.tf)):
  no IAM users, no access keys. Humans hold Identity Center sessions that
  expire; CI holds a GitHub-signed token for an hour. Nothing to steal at rest.
- **Above the account** ([`40-organization-guardrails`](stacks/40-organization-guardrails)):
  an organization trail no member can stop, delegated GuardDuty and Security
  Hub for every account present and future, and SCPs that deny switching any
  of the above off. Runs from the management account; the one layer this
  repository's credentials cannot apply.

The design rule behind the split: a control has to sit outside the blast
radius of the thing it watches. Detection is organization-wide because a
trail scoped to an OU leaves the accounts outside it unwatched; prevention is
per OU because the Audit account has to be allowed to do what workload
accounts must not.

### Still open

- **Terraform from CI.** Humans apply through `UrbaniProd-Admin`; app deploys
  run through per-app OIDC roles. A plan/apply role for this repository is
  the piece not built yet — see [Access](#access-humans-and-ci).
- **Identity Center MFA and group membership** are console settings, printed
  as `next_steps` by `make identity-output`.
- **HTTPS is two applies away, not on.** `create_certificate` requests the
  certificate; the ALB serves plain HTTP until the validation CNAMEs exist in
  Cloudflare and `certificate_validation_records_created` is flipped. See
  [Domain, TLS and Cloudflare](#domain-tls-and-cloudflare).
- **The WAF is Cloudflare's, and only once `alb_ingress_preset = "cloudflare"`.**
  Until the load balancer answers Cloudflare alone, the edge can be bypassed.
  AWS WAF on the ALB itself remains an option for a second layer.

