# Security posture

How UrbaniQA is protected, what each layer is for, and the one design rule
that decides where a control has to live.

## The rule

**A control must sit outside the blast radius of the thing it watches.**

An administrator of an account can stop that account's CloudTrail, delete its
GuardDuty detector and disable its Config recorder. So can an attacker who has
become that administrator — and stopping the trail is the first thing they do.
Every control that lives *inside* UrbaniQA is therefore fast, useful, and
ultimately optional to whoever holds the account.

The controls that are not optional live one level up. An organization trail is
created by the management account and cannot be stopped from a member. A
service control policy denies `cloudtrail:StopLogging` to every principal in
the account, including its administrators, and cannot be changed from inside
it. That is why this repo has two security stacks and not one.

## The layers

| Layer | Stack | Runs as | What it stops |
|---|---|---|---|
| Account baseline | [`15-account-security`](../stacks/15-account-security) | UrbaniQA credentials | The mistake: a public bucket, an unencrypted volume, an instance without IMDSv2. Records everything, detects attacks, pages within minutes. |
| Workload guardrails | [`20-workload`](../stacks/20-workload), [`30-app`](../stacks/30-app) | UrbaniQA credentials | The over-grant: a KMS key policy IAM cannot override, secrets that never leave the VPC, tasks reachable only from the load balancer. |
| Organization guardrails | [`40-organization-guardrails`](../stacks/40-organization-guardrails) | **Management account** | The insider or the intruder-turned-admin: cannot switch any of the above off, cannot erase the record, cannot leave. |
| Identity | [`45-identity`](../stacks/45-identity), [`20-workload/access.tf`](../stacks/20-workload/access.tf), [`ecs-app`](../modules/ecs-app/deploy-role.tf) | **Management account** (permission sets), UrbaniQA (policies, OIDC) | The stolen credential: there is none to steal. Humans hold Identity Center sessions that expire, CI holds a GitHub-signed token for an hour, and the SCP forbids creating an IAM user or key. |

The first two are applied from this repo with the credentials you already
have. The third needs the management account, and it is the one that makes the
other two mean something against a determined adversary.

## What the account baseline does

Applied once per account, before the workload, so the first apply of anything
else is already on the record.

**CloudTrail** — every management event in every region, two copies. The S3
copy is the record: KMS-encrypted with a key no workload role can use, log
file validation on, and **Object Lock in COMPLIANCE mode** so that no one —
not an administrator, not the root user, not `terraform destroy` — can erase a
log file for a year. The bucket's own policy denies deleting the bucket or the
policy to everyone, and changing the default retention to everyone except the
administrator permission sets that run Terraform (`administrator_permission_sets`);
objects already written keep their retention whatever happens to the default.
The CloudWatch copy exists for alarming. Object-level reads of the Terraform
state bucket are recorded too, because reading state is reconnaissance.

**Eleven alarms derived from the trail**, always on: root usage, console
sign-in without MFA, repeated failed sign-ins, bursts of AccessDenied, IAM
policy and credential changes, changes to the trail itself, changes to
GuardDuty/Security Hub/Config, KMS key disable or deletion, S3 bucket policy
changes, Organizations changes. Five more on network changes, off by default
because Terraform would trip them daily.

**GuardDuty** with S3, RDS, malware and **Runtime Monitoring** for Fargate —
the last sees processes and connections inside the containers themselves, not
only the account's API calls. Medium and above pages.

**AWS Config** recording every resource, with ~45 managed rules chosen for this
stack's shape. Two of them will flag the placeholder nginx (root user, writable
root filesystem) until an app is hardened; that is the rule working.

**Security Hub** scoring against AWS Foundational Security Best Practices and
CIS 3.0. High and critical findings page; GuardDuty's are excluded there
because they already paged directly.

**Account defaults**: S3 public access blocked account-wide, EBS encryption by
default, IMDSv2 required by default, a password policy for the IAM users there
should not be, and an IAM Access Analyzer that reports anything a principal
outside the account can reach.

**Its own KMS key and SNS topic.** Security alerts go to whoever owns the
response to an intrusion, not to whoever is on call for the load balancer.

## What the workload guardrails do

**The KMS key policy is a second authorization layer.** The account root keeps
administration only. Using the key is granted to roles this repo creates
(matched by the `urbaniqa-qa-*` naming convention, so app stacks need no
policy edit), to AWS services building infrastructure through `kms:ViaService`
— and deliberately *not* to Secrets Manager for arbitrary principals. A role
with `kms:Decrypt` on `*` and `secretsmanager:GetSecretValue` on `*` still
cannot read a database password; the key refuses.

One consequence worth knowing: the `read_password` command `make connect`
prints works on the bastion and nowhere else, because the bastion's role is a
workload role and a laptop's is not. That is the intended shape.

**Secrets never leave the VPC.** A Secrets Manager interface endpoint with
private DNS, and an endpoint policy limiting it to this account's principals
and this account's secrets.

**Execution roles pull only their own image.** `ecr_repository_arns` replaces
the AWS managed policy — which allows pulling any repository in the account —
with one scoped to the app's repositories.

## What the organization guardrails do

From the management account, against the organization Urbani already has.

**An organization trail**, every account, every region, written to a bucket in
a Log Archive account nobody logs in to, under a key only the security
accounts can decrypt, Object Lock COMPLIANCE. A workload account cannot stop
it, cannot read it, cannot erase it.

**Delegated administration** of GuardDuty, Security Hub and Config to an Audit
account, with auto-enable set to ALL — every existing member and every account
that joins later, enabled the moment it arrives.

**Four SCPs**, attached at two levels. See the next section.

## OU or organization-wide?

Both, and the split is not a matter of taste — it follows from what each kind
of control is.

**Detection is organization-wide.** An organization trail covers every account
or none; it cannot be scoped to an OU. GuardDuty and Security Hub delegated
administration auto-enables members at the organization level. This is what
you want: the value of an organization trail is precisely that a new account
cannot escape it, and an OU-scoped one would leave the accounts outside the OU
— including whichever one an attacker creates — unwatched. There is no OU
option here, and you would not take it if there were.

**Prevention is at the OU.** SCPs attach to the root, an OU or an account, and
different OUs genuinely need different ceilings:

| Policy | Attach at | Why |
|---|---|---|
| `baseline-guardrails` — no leaving the org, no root user | **Root** | Every member without exception, security accounts included |
| `protect-security-telemetry` — cannot stop the trail, delete the detector, disable the hub, destroy the audit key | **Workload OUs only** | The Audit account *administers* GuardDuty and Security Hub for everyone and has to reconfigure them; attaching this to the Security OU would break the delegated administrator |
| `region-restriction` | **Workload OUs** | Security accounts may need a region for aggregation that workloads never should |
| `workload-guardrails` — IMDSv2, encrypted volumes, account defaults stay on, no IAM users or access keys | **Workload OUs** | Rules for accounts that run things, not for accounts that watch them |

The management account is exempt from every SCP by design, which is also why
nothing should ever be deployed into it — including the trail's bucket, which
is why there is a Log Archive account.

The recommended structure:

```
Root
├── Security OU
│   ├── Log Archive      the organization trail's bucket and key; nothing else
│   └── Audit            delegated admin for GuardDuty, Security Hub, Config
└── Workloads OU
    ├── UrbaniQA         this repo
    └── ...              production, staging, whatever comes next
```

## Order of operations

1. **Root user, by hand, once.** Hardware MFA on the root user of every account.
   Delete any root access keys. Never use it again — the root-usage alarm now
   pages on any use, and the baseline SCP denies it outright.
2. `make backend-apply ENV=qa` — the state bucket.
3. `make security-apply ENV=qa` — the account baseline. Set `alert_emails`
   first and click the confirmation links.
4. `make workload-apply ENV=qa` — the platform, including the two developer
   policies and the GitHub identity provider.
5. From the management account: `make identity-apply`. Paste `cli_config`,
   `aws sso login --profile urbani-qa`, `make whoami`. Steps 2–4 were run as
   the predefined `AdministratorAccess` set through the same Identity Center,
   so there is no key to delete; remove that assignment once `UrbaniQA-Admin`
   works, or keep it on purpose. From here on, every human is an Identity
   Center session and every pipeline is a GitHub token. Identity Center is in us-east-2; the stack runs there and
   the roles it provisions work in us-east-2 — see the stack's README.
6. `make app-apply APP=...` per app, with `github_repository` set so each one
   gets its deploy role; commit the workflow `make app-output` prints.
7. From the management account: create the Log Archive and Audit accounts,
   enable trusted access for CloudTrail and Config (two CLI commands, in the
   stack's README), then `make org-guardrails-apply`. The workload SCP's
   `DenyLongLivedCredentials` lands here — after steps 5 and 6, nothing
   depends on a key any more, so it forbids only what is already unused.

After step 7, `terraform destroy` of the security baseline from inside
UrbaniQA is denied. Removing the audit trail becomes a management-account
decision made in a plan somebody reads, which is the point.

**For every workload account after this one: baseline first, OU second.** The
`workload-guardrails` SCP denies `s3:PutAccountPublicAccessBlock`, which is
both how the account-level block gets weakened and how it gets set. An account
moved into the Workloads OU before `make security-apply` has run there will
fail that apply on the public access block. Create the account, apply the
baseline with its credentials, then move it into the OU. This is the order a
landing zone's account vending follows, and it is the only ordering constraint
between the two stacks.

## Verifying it works

```bash
make security-output                       # manual_steps, unconfirmed addresses
make security-alarms                       # anything in ALARM right now
terraform -chdir=stacks/15-account-security output -raw cloudtrail | grep validate
aws guardduty create-sample-findings --detector-id <id> --finding-types Backdoor:EC2/C&CActivity.B!DNS
```

The sample finding is severity 8 and should reach the security topic within
fifteen minutes. If it does not, the topic's subscriptions are unconfirmed or
the KMS key policy is missing a publisher — `security-output` shows which.

## Costs

| | Monthly, roughly |
|---|---|
| CloudTrail | First copy of management events is free; the state bucket's data events ~$1; the CloudWatch copy ~$3 |
| GuardDuty | ~$5–15 on this account's event volume; Runtime Monitoring adds ~$0.005 per vCPU-hour of monitored tasks (~$4 for two half-vCPU tasks) |
| AWS Config | ~$0.003 per recorded change and $0.001 per rule evaluation; ~$5–15 here |
| Security Hub | ~$0.001 per check; ~$10–20 with two standards |
| Organization trail | The second copy of management events in each member, $2 per 100k events; small |
| **Total** | **~$30–60** on top of the workload |

## Still manual, still gaps

- **Terraform from CI.** App deploys run through per-app OIDC roles, but the
  infrastructure itself is still applied by a person holding `UrbaniQA-Admin`.
  A plan-on-pull-request / apply-on-merge role for this repository is a
  larger grant (it creates roles and keys) and is deliberately left for after
  the first applies, when the SCP set is settled and there is a plan to review
  it against.
- **Identity Center's MFA policy** ("Always-on") and group membership are
  console or identity-provider settings; `make identity-output` lists them as
  `next_steps`.
- **The GitHub organization id.** `github_organization_id` is optional. Set
  it: a released organization name can be re-registered, an id cannot, and
  the app output prints the one command that makes the token carry it.
- **The WAF is Cloudflare's.** Proxy every hostname (orange cloud, Full
  strict) and set `alb_ingress_preset = "cloudflare"` so the load balancer
  answers only Cloudflare's ranges — without that last step the edge is
  decorative, because the ALB's own name resolves publicly. AWS WAF on the ALB
  remains an option for a second layer behind Cloudflare.
- **Break-glass.** Name a break-glass role in `kms_administrator_arns` before
  removing root from the key policies, and keep its credentials offline.
