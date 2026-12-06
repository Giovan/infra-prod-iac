> **Historical note.** This file records a Q&A from when the repo was pointed
> at a previous account and shipped two environments (`infra` and
> `development`). The repo now builds one environment, `qa`, into UrbaniQA
> (`701179923456`). The reasoning below still holds; the commands and names
> have been updated to the current ones. See the README for anything current.

Your four questions
Connecting to the databases — through the bastion, already built:

make connect ENV=qa                  # prints everything with real values
make tunnel  ENV=qa DB=primary       # localhost:5432
psql "host=localhost port=5432 sslmode=require dbname=appdb user=dbadmin"
make tunnel holds the foreground, so use a second terminal. sslmode=require is mandatory — rds.force_ssl = 1 rejects plaintext. Password comes from Secrets Manager (make connect prints the exact command); it's never in state. make connect is empty until the apply completes — Terraform only writes outputs on success.

Redis — you already have it. ElastiCache Valkey 8.0 is the Redis fork, wire-compatible, and your tasks already get REDIS_ENDPOINT/REDIS_PORT/REDIS_USER/REDIS_TLS. Left as-is per your answer.

ECS logs — already enabled at main.tf:57: awslogs → /aws/ecs/urbaniqa-qa/app, KMS-encrypted, 30-day retention, plus a separate exec group and Container Insights. aws logs tail /aws/ecs/urbaniqa-qa/app --follow. If you saw nothing, it's because the apply hasn't placed tasks yet.

The 10 tasks — 10 identical replicas of a placeholder nginx image, inherited from this repo's original premise. Now properly tweakable: I split the autoscaling floor out from the initial count, since task_count was doing both jobs.

What I changed
Task count. New task_min_count (defaults to task_count, so nothing breaks). Development drops to task_count = 2, min = 2, max = 10 — two still exercises rolling deployments and ALB health checks, which is the point of having more than one. Production unchanged at 10, but now documented as a baseline to load-test rather than a measurement. The "tasks below floor" alarm follows the real floor.

One account per environment. Switched development.tfvars to manage_ecs_account_settings = true and manage_account_session_defaults = true — I'd defensively set those false assuming a shared account, but with separate accounts each environment owns its own. Its budget also needs no tag filter now, since a whole-account budget is that environment's bill. Run make backend-apply once per account and set each backends/<env>.hcl to its own bucket.

DocumentDB module — MongoDB-compatible, enable_documentdb = false by default. Isolated subnets, no internet path, TLS enforced in the parameter group, audit + profiler logs, and manage_master_user_password so the credential is AWS-generated and rotated. I checked the provider schema rather than guessing: DocumentDB supports that (unlike some Aurora-adjacent resources), so the "passwords never enter state" rule holds. One honest difference from RDS — it takes no KMS key for the secret, so that's encrypted with the account's AWS-managed Secrets Manager key, not your CMK.

Six alarm types wired in, plus two dashboard widgets and a make tunnel DB=mongodb path. db.serverless is supported for an idling dev environment.

On MongoDB, the recommendation you asked for
DocumentDB is right if you need MongoDB itself — existing code, aggregation pipelines, ad-hoc queries, a driver you won't rewrite. It's a poor generic "somewhere to put documents", because it bills per instance-hour whether or not anything queries it, and it's the second-largest line here after MSK.

If you're starting fresh, DynamoDB is usually the better fit for this stack: on-demand billing means idle costs ~nothing, no cluster to size or fail over, no VPC footprint. The cost is real though — no ad-hoc queries, no joins, no aggregation framework, and access patterns you must design up front.

I deliberately did not ship a DynamoDB module. A table is a handful of lines and its shape depends entirely on your access patterns; a generic module would be a liability. Ask me when you know the access pattern and I'll add the table plus a task-role policy.

I haven't quoted DocumentDB pricing because it also charges for I/O, which no config file predicts — price it in the calculator against your own read volume.

First: two different things get called "a database"
Extra RDS instance	Extra logical database on an existing instance
Change	one block in qa.tfvars	one CREATE DATABASE through the bastion
Cost	~$25/mo each (db.t4g.micro + 20 GiB)	$0
Isolation	own CPU, RAM, storage, credential, alarms	shares all of it
Wiring	automatic	manual
For QA, the logical database is usually the right answer — a parallel test stream needs a separate namespace, not separate hardware. Take the instance when you need a different lifecycle (restored from a prod snapshot, destroyed nightly) or a noisy neighbour kept away from appdb.

Adding an RDS instance
One block in the databases map:


databases = {
  primary   = { ... }
  reporting = { ... }

  warehouse = {
    db_name           = "warehousedb"
    instance_class    = "db.t4g.micro"
    allocated_storage = 20
    multi_az          = false
  }
}
Nothing about the security posture needs touching, and that's by design rather than luck. The module puts every instance behind one shared security group (rds-postgres/main.tf:33), and the two ingress rules in data-access.tf attach to that group, not to instances. So the new database inherits exactly the same reachability: ECS tasks and the bastion, port 5432, nothing else. It lands in the same data subnets, whose route tables carry no default route.

Everything else derives from the map key too — for_each over var.databases — so one apply also gets you:

An AWS-generated master password in Secrets Manager, encrypted with the workload CMK, rotation owned by AWS. It never enters state.
A port-forward document urbaniqa-qa-forward-warehouse with the endpoint baked into the document (session.tf:59), so the tunnel can't be repointed by whoever opens it.
The secret added to the bastion's readable set and the task execution role.
WAREHOUSE_DB_HOST/PORT/NAME/USER plus a WAREHOUSE_DB_PASSWORD secret reference on the ECS task.
Five alarms (CPU, storage, memory, connections, and CPU credits since it's burstable).
One real gotcha. Local tunnel ports are assigned by index over sorted keys (main.tf:355), so a key that sorts before an existing one renumbers the others. I verified this:


before:            primary→5432  reporting→5433
add "analytics":   analytics→5432  primary→5433  reporting→5434   ← shifted
add "warehouse":   primary→5432  reporting→5433  warehouse→5434   ← stable
Only the document's default local port moves, not security — but it silently invalidates whatever your team has in their psql history. Name new databases so they sort after primary/reporting, or accept the renumber and tell everyone.

Adding a logical database

make tunnel ENV=qa DB=primary                    # terminal 1, holds the foreground
make connect                                     # prints the password command
PGPASSWORD=$(...) psql "host=localhost port=5432 sslmode=require dbname=appdb user=dbadmin"

CREATE DATABASE checkout_suite OWNER dbadmin;
Costs nothing and needs no Terraform. The catch: container_environment is fully derived from the modules (main.tf:296) with no passthrough from tfvars, so if the application needs to reach that database you'll need a code change to inject the env var. For a test harness that builds its own connection string, nothing is needed.

Managing connections for 10 developers
What you'd get by default today, and why it isn't good enough. create_bastion_operator_policy = true gives each developer a logged session, correctly scoped. But operator_may_read_secrets defaults to true (bastion/variables.tf), so that same policy grants secretsmanager:GetSecretValue on every database secret. All ten people end up holding the dbadmin master password. Postgres log_connections is on, so every connection is logged — as dbadmin, ten times over. No per-person attribution, and revoking one developer means rotating the master.

That's fine for two infra engineers. It doesn't scale to ten.

The shape I'd recommend, three independent layers:

Getting to the network — already built and correct. One IAM role, bastion_access.operator_policy attached, all ten assume it. The policy pins them to this bastion and refuses any document that isn't a logged one, so it can't become a general tunnel.

Identity inside the database — turn on RDS IAM authentication and give each developer their own Postgres user. This is the missing piece: iam_database_authentication_enabled is not set anywhere in the repo today, so it's off.

Retire the shared master — set operator_may_read_secrets = false. The master credential goes back to being something only Terraform and AWS rotation touch, plus break-glass.

Layers 2 and 3 need a small code change: one argument and a variable in rds-postgres, and a variable to flip the bastion flag. Note that apply_immediately is false, so enabling IAM auth lands in the Sunday maintenance window unless you force it.

Per developer, once:

CREATE ROLE qa_readwrite;
GRANT CONNECT ON DATABASE appdb TO qa_readwrite;
GRANT USAGE, CREATE ON SCHEMA public TO qa_readwrite;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO qa_readwrite;

CREATE USER "giovanni.alfaro" WITH LOGIN;
GRANT rds_iam TO "giovanni.alfaro";
GRANT qa_readwrite TO "giovanni.alfaro";
Then connecting is passwordless:


make tunnel ENV=qa DB=primary
TOKEN=$(aws rds generate-db-auth-token \
  --hostname urbaniqa-qa-primary.xxxx.us-east-2.rds.amazonaws.com \
  --port 5432 --username giovanni.alfaro --region us-east-2)
PGPASSWORD="$TOKEN" psql "host=localhost port=5432 sslmode=require dbname=appdb user=giovanni.alfaro"
The non-obvious bit: generate the token against the real RDS hostname even though you connect to localhost — the token is signed for the endpoint, and the tunnel is transparent to it.

Three things worth knowing before you commit to this:

Tokens last 15 minutes. Established connections survive; new ones need a fresh token. GUI clients that reconnect silently will need a token helper.
Attribution comes from the Postgres log, not CloudTrail. Token generation is local signing with no API call, so there's no CloudTrail event for it. What you get is log_connections recording the database username — which is worth something only because step 2 makes those usernames per-person. CloudTrail still records who started which session on the bastion.
A port-forward session has no transcript. The session log group captures shell sessions; a tunnel logs that it opened, not the SQL that went through it. The Postgres log is your query record, and at log_min_duration_statement = 1000 it only captures slow queries — lower that if you want QA SQL auditable.
One capacity note: db.t4g.micro allows roughly 112 connections, and the connections alarm fires at 80 (observability/variables.tf:313). Ten developers with GUI clients that open pools of 5–10 each will hit that alongside the running tasks. Either brief the team to use psql over pooled clients, or move to db.t4g.small before it becomes a mystery outage.

------------------

The template is built and all four stacks validate.

How you create a new app

make app-new   APP=checkout      # scaffolds envs/checkout.tfvars + backends/checkout.hcl
$EDITOR stacks/30-app/envs/checkout.tfvars
make app-apply APP=checkout
Three fields actually differ per app — the rest have working defaults:


container_image        = "701179923456.dkr.ecr.us-east-2.amazonaws.com/checkout:qa"
ecr_repository_arns    = ["arn:aws:ecr:us-east-2:701179923456:repository/checkout"]
host_headers           = ["checkout.qa.urbani.mx"]
listener_rule_priority = 100

What I built
modules/ecs-app/ — the template. It does not reimplement ECS: it calls the same ecs-service module your platform service uses, so every app gets identical cluster settings, encrypted ECS Exec logging, circuit-breaker rollback and autoscaling. On top it adds a target group, a host-based listener rule, opt-in data-tier reachability, and five alarms on the shared SNS topic.

stacks/30-app/ — one state file per app, reading the platform through a single platform output I added to 20-workload/outputs.tf. app-destroy touches one app and nothing else.

Per app you get its own cluster, service, task role, execution role, security group, two log groups and alarms. Shared: VPC, ALB, Postgres/Valkey/MSK, KMS key, bastion, NAT.

Security, since you asked for it specifically
ecr_repository_arns is the meaningful one. Naming repos replaces the AWS managed execution policy — which grants pull on every repo in the account — with one scoped to that app's repos plus its own log groups. This is new in ecs-service; opt-in, so your existing service is unchanged.
Container hardening added and on in the example: readonly_root_filesystem, container_user, drop_linux_capabilities, writable_volumes. Left opt-in because a read-only root breaks images that write at runtime — including your current nginx placeholder.
An app reaches nothing by default. database_access, enable_cache_access, enable_kafka_access are each a security group rule and a credential grant.
egress_cidrs still defaults to 0.0.0.0/0, flagged in the example as the most useful thing to narrow.
Two decisions you should know about
ALB egress ports live in the shared stack, not the app stack. A security group rule is identified by protocol/port/source, so if each app added "egress to VPC on 8080", the second app on 8080 would fail on a duplicate. I added alb_target_ports = [8080, 3000, 5000, 8000] to the platform; an app on an unlisted port fails at plan with a message naming the allowed set.

Listener priorities are manual. Each app's state can't see the others, so nothing can allocate these. They're recorded in stacks/30-app/README.md. A collision fails loudly with PriorityInUse rather than misrouting.

This does scatter data-tier rules across app states, which breaks the repo's "one file to review exposure" principle. I traded it for a command — make data-access lists every ingress rule on the Postgres, cache and Kafka groups with the app name in each description.

Verification and caveats
terraform fmt -check clean; all four stacks validate. I also stubbed the platform state in a scratch copy and evaluated the app stack's locals against it, confirming the output shape matches what the module indexes (name_prefix → urbaniqa-qa-checkout, database resolution, port checks). I fixed two bugs found on the way: one() erroring with two databases, and target-group name truncation past 32 chars (now a precondition that says what to shorten).

Not verified: no terraform plan ran against AWS — credentials are still expired, and the platform's platform output doesn't exist until you re-apply 20-workload. Apply the platform first; the app stack's remote state read has nothing to find until then.

Before the first of those: root MFA and delete root keys by hand, and fill alert_emails in both 15-account-security and 20-workload — both are [] and both fire into silence otherwise. Want me to rewrite HOW-TO-RUN-IT.md into that?

What "secure" means at each stage. After the security and workload stacks: a strong account — audit trail an attacker can't erase, detection inside the containers, a key policy IAM can't override, secrets that never leave the VPC. But an intruder who becomes account admin can still switch the telemetry off. The org guardrails stack is what removes that option, and it's the one layer these credentials can't apply. 

Cloudflare's WAF is real only once hostnames are proxied and alb_ingress_preset = "cloudflare" is set. Still open: IAM Identity Center and OIDC for CI — the workload SCP denies access keys, so CI needs OIDC before that SCP lands.

Service Control Policies (SCPs) are AWS Organizations features that act as permission guardrails, defining the maximum available permissions for IAM users and roles across member accounts.  Unlike IAM policies, SCPs do not grant permissions; they only restrict them, applying to all identities including the root user, while exempting the management account and service-linked roles. 

SCPs are attached to the organization root, Organizational Units (OUs), or individual member accounts, with permissions inherited down the hierarchy.  The effective permissions are the logical intersection of SCPs and IAM policies; if an SCP denies an action, it is blocked regardless of IAM grants. 

Key operational details include:

Scope: SCPs affect all IAM users and roles in member accounts but do not impact resource-based policies or external accounts. 
Quotas: As of May 2026, you can attach up to 10 SCPs per node (root, OU, or account), with a maximum policy size of 10,240 characters. 
Default Policy: AWS automatically attaches the FullAWSAccess managed policy to allow all actions; removing this without replacement blocks all access. 
Best Practices: Use deny-lists (allowing all by default and explicitly denying risky actions) for most organizations to prevent accidental lockouts.

Two repo changes this exposes. Identity Center roles are named role/aws-reserved/sso.amazonaws.com/us-east-2/AWSReservedSSO_UrbaniQA-Developer_<random>. The UseByOperators statement in kms.tf:228 puts ARNs in the Principal element, which can't take wildcards, so a permission-set role can't be listed there today. It should take the same shape as UseByWorkloadRoles (Principal * + ArnLike aws:PrincipalArn), and the example ARN in qa.tfvars:257 is missing the path. Without this, an SSO user's ECS Exec session fails at the KMS step, which is the first thing a developer will hit.

New: access.tf (OIDC provider, urbaniqa-qa-developer policy), deploy-role.tf (per-app role, workflow renderer), the identity stack, make identity-*. Changed: the KMS UseByOperators statement now matches ARN patterns (kms.tf); the bastion operator policy has a fixed name so a permission set can attach it; the app stack's plan-time checks became preconditions, because a check block only warns and I had described it as failing the plan. README and SECURITY.md carry the new order: workload, then identity, then apps, then org guardrails.

Verified offline: all seven stacks validate; the trust policy, deploy permissions, developer policy and the key policy's operator statement were rendered to JSON and read; the workflow text renders; a repo set on a platform without the provider fails the plan with the message pointing at the fix. Nothing has been applied against AWS.

Before it works end to end:

github_organization and github_organization_id in qa.tfvars are null. Fill them.
Create urbaniqa-admins and urbaniqa-developers in Identity Center or your IdP, or set create_groups = true.
MFA "Always-on" is a console setting in Identity Center; Terraform can't set it.
Once aws sso login --profile urbani-qa && make whoami shows an AWSReservedSSO_ role, delete whatever credential you bootstrapped with.
One assumption to confirm on the first real deploy with the org id set: the subject format repository_owner_id:<id>:repo:<org>/<repo>:environment:qa follows GitHub's documented claim-key order. If STS refuses, the app README explains how to decode the token and compare.