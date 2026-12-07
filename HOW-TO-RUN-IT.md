# DO NOT Use Terraform commands, only apply make

## TODO: Add an explain about the terraform behaviour against the make one, within the project, makefile and the S3 bucket for state

Before to run the following commands, edit the next files:

/stacks/15-account-security/envs/prod.tfvars
/stacks/20-workload/envs/prod.tfvars

aws sso login --profile urbani-prod
make whoami
make security-apply ENV=prod

Expect the apply to take a few minutes. If it ends with rule_count = 45 and a GuardDuty detector id, the baseline is on, and make workload-apply ENV=prod is next.

make workload-output

export AWS_PROFILE=urbani-prod

make backend-apply  ENV=prod       # state bucket

make security-apply ENV=prod       # CloudTrail, GuardDuty, Config, Security Hub — first, so everything after is on the record

AWS_PROFILE=urbani-prod 
make workload-plan  ENV=prod
make workload-apply ENV=prod       # platform; requests the certificate, prints cloudflare_records

AWS_PROFILE=urbani-prod make app-plan APP=main
make app-apply      APP=auth     # per app

What goes in FIREBASE_SERVICE_ACCOUNT

The entire service-account JSON — the same content as the files in src/keys/. For QA that's the dev project (urbani-dev-b5b4e). Base64 is safer than raw: private_key contains literal newlines that get mangled by Terraform/CloudFormation templates and shell quoting.

base64 -i src/keys/proyecto-ruta-f8800-firebase-adminsdk-gc9ak-d871b63b3c.json | tr -d '\n' > /tmp/fb.b64

aws secretsmanager create-secret \
  --name prod/UrbaniApp/FIREBASE_SERVICE_ACCOUNT \
  --secret-string file:///tmp/fb.b64 \
  --region us-east-2

rm /tmp/fb.b64

{
    "ARN": "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/FIREBASE_SERVICE_ACCOUNT-PjVBnr",
    "Name": "prod/UrbaniApp/FIREBASE_SERVICE_ACCOUNT",
    "VersionId": "0cc83fc5-7969-4f97-b5de-1fbde23cf4a7"
}

Then in the QA task definition:

"secrets": [
  { "name": "FIREBASE_SERVICE_ACCOUNT",
    "valueFrom": "arn:aws:secretsmanager:us-east-1:ACCOUNT:secret:dev/UrbaniApp/FIREBASE_SERVICE_ACCOUNT" }
]

aws secretsmanager create-secret --name prod/urbaniAppMain/Firebase --secret-string '{
        "FIREBASE_KEYS": "prod",
}'
{
    "ARN": "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniAppMain/Firebase-75roNy",
    "Name": "prod/urbaniAppMain/Firebase",
    "VersionId": "25801621-5e17-4f8a-8ea2-43c1af23379f"
}

# then from the management account: stacks/40-organization-guardrails

Before you apply — in this order
Root MFA and delete root keys, by hand. The alarm and the SCP both assume root is never used.
alert_emails in 15-account-security/envs/prod.tfvars — empty means every alarm fires into silence.
make security-apply ENV=prod, then workload-apply, then apps.
Management account: create Log Archive + Audit, run the two enable-aws-service-access commands in the stack README, then make org-guardrails-apply.

How a GitHub repo connects
No key is stored anywhere. The sequence per deploy:

The workflow declares permissions: id-token: write. GitHub mints a short-lived JWT for that job saying sub = repo:urbani/auth:environment:prod, aud = sts.amazonaws.com.
aws-actions/configure-aws-credentials calls sts:AssumeRoleWithWebIdentity with the token and the role ARN, which is not a secret.
STS verifies GitHub's signature through the provider the platform registered, checks the role's trust policy (this repository, this environment, nothing else), and returns one hour of credentials.
The job pushes the image to that app's ECR repo and runs update-service --force-new-deployment. Terraform stays the owner of the task definition.
Per repository you set one line, github_repository = "auth"; the organization is fixed once on the platform so no app can point its trust elsewhere. make app-output APP=auth prints the complete workflow. The manual gate is a GitHub environment named prod with required reviewers: a job outside it is refused by AWS. Setting github_organization_id additionally pins the trust to the org's numeric id, so a released name can't be re-registered against you. That variant needs one gh api call per repo, which the output prints.

Before it works end to end:

github_organization and github_organization_id in prod.tfvars are null. Fill them.
Create urbaniprod-admins and urbaniprod-developers in Identity Center or your IdP, or set create_groups = true.
MFA "Always-on" is a console setting in Identity Center; Terraform can't set it.
Once aws sso login --profile urbani-prod && make whoami shows an AWSReservedSSO_ role, delete whatever credential you bootstrapped with.
One assumption to confirm on the first real deploy with the org id set: the subject format repository_owner_id:<id>:repo:<org>/<repo>:environment:prod follows GitHub's documented claim-key order. If STS refuses, the app README explains how to decode the token and compare.

-----------------

You're two commands from a psql prompt. Nothing about the databases is reachable from the internet; the path is an encrypted Session Manager tunnel through the bastion, then psql to localhost over TLS. I checked the pieces: the bastion is online in Session Manager, and your role can read the database credential from your laptop (I verified the call succeeds without displaying the value).

One-time setup. I installed psql (libpq 18.6) and put it on your PATH. The Session Manager plugin is still missing, and its installer asks for your macOS password, so run this yourself:

brew install --cask session-manager-plugin

Connect. Terminal 1 opens the tunnel and holds it open:

export AWS_PROFILE=urbani-prod          
make tunnel ENV=prod DB=primary         # localhost:5432 → urbaniprod-prod-primary

Terminal 2 fetches the password and connects:

export AWS_PROFILE=urbani-prod
make connect ENV=prod                   # prints every command below with real values

aws secretsmanager get-secret-value --secret-id 'arn:aws:secretsmanager:us-east-2:562974826616:secret:rds!db-83a44f93-1ce8-4b2c-a4e5-1ebb8111f2eb-oeIJhE' --region us-east-2 --query SecretString --output text | jq -r .password
psql "host=localhost port=5432 sslmode=require dbname=appdb user=dbadmin"

Paste the password at the prompt. For a GUI (DBeaver, TablePlus, pgAdmin): host localhost, port 5432, database appdb, user dbadmin, SSL mode require, and keep the tunnel terminal open while you work.

Things to know:

sslmode=require is not optional. The server rejects plaintext connections.
The password changes every 7 days. RDS manages the master credential and rotates it automatically (last rotation September 9). Don't save it in a client profile; when a login fails, re-run the get-secret-value command.
The tunnel document has the database endpoint baked in, so it cannot be pointed anywhere else, and every session is recorded in CloudTrail and the bastion's session log group.
Reading the credential from a laptop works because your permission set is listed in kms_operator_permission_sets. Without that, the same command works only from the bastion shell (make bastion).
For the team. dbadmin is the master account; hand it to nobody. Once you're connected, create a Postgres role per developer with only the grants they need. They then use the same tunnel through the developer permission set, which carries the bastion operator policy, with their own password. In prod the developer set is also allowed to read the master secret so ECS Exec works; if you'd rather they couldn't, remove Urbaniprod-Developer from kms_operator_permission_sets in prod.tfvars and let the per-developer roles be the only door.

user=dbadmin db=appdb server=16.13 ssl=true host=10.30.21.99

export AWS_PROFILE=urbani-prod
make tunnel ENV=prod DB=primary PORT=15432       # terminal 1, leave open
psql "host=127.0.0.1 port=15432 sslmode=require dbname=appdb user=dbadmin"   # terminal 2

export AWS_PROFILE=urbani-prod
make tunnel ENV=prod DB=primary

Client settings (make connect ENV=prod now prints these under gui):

Field	Value
Host	127.0.0.1
Port	15432
Database	appdb
User	dbadmin
SSL mode	require
Password	the read_password.primary command from make connect

pgAdmin: Register → Server. Connection tab: host, port, maintenance database appdb, username. SSL tab: SSL mode Require.
DBeaver: New Connection → PostgreSQL. Main tab: the fields above. SSL tab: tick Use SSL, mode require. Leave the SSH tab alone.
TablePlus: same fields, SSL mode Required.

CREATE ROLE giovanni LOGIN PASSWORD '<strong password>';
GRANT CONNECT ON DATABASE appdb TO giovanni;
GRANT USAGE ON SCHEMA public TO giovanni;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO giovanni;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO giovanni;

The tunnel closes after 20 idle minutes, or 4 hours regardless. When the client reports the connection dropped, re-run make tunnel and reconnect. Both limits are the bastion's session_idle_timeout_minutes and session_max_duration_minutes if you want them different for prod.

--------------------------------------------------------

Share a generated kit, not the repository. It's built now and tested.

What to share. After aws sso login --profile urbani-prod, run:

make team-kit                          # renders dist/team-kit/

rendered dist/team-kit/prod-db, aws-config.ini, README.md  (databases: primary; bastion by tag urbaniprod-prod-bastion)

  Share dist/team-kit/ as is (no secrets inside). Each teammate also needs:
    - membership of urbaniprod-developers in Identity Center  (stacks/45-identity assigns Urbaniprod-Developer to it)
    - a database role:  make db-user NAME=<username> DB=primary

That folder is what teammates get. Three files, no secrets in any of them:

prod-db: a bash script (works on macOS's default bash) with the account, region, database names, local ports and tunnel document names baked in. The bastion's instance id is not baked in; it looks the bastion up by tag each run, so the kit keeps working when the bastion is rebuilt.
aws-config.ini: the ~/.aws/config block for Identity Center, profile urbani-prod-dev as the Urbaniprod-Developer set.
README.md: setup, daily use, GUI settings, and a troubleshooting table.
A teammate's day:

./prod-db check           # tools, sign-in, bastion answers
./prod-db login           # Identity Center, once a day
./prod-db psql primary    # opens the tunnel, runs psql as them, closes the tunnel on exit
For pgAdmin, DBeaver or TablePlus: ./prod-db tunnel primary stays open in a terminal, ./prod-db gui primary prints what to paste: host 127.0.0.1, port 15432, database, their user and password, SSL mode require. Not the client's SSH-tunnel feature, since there is no SSH here.

Two things the kit cannot carry, both yours to grant:

Group membership. The tunnel is allowed by the bastion operator policy, which the Urbaniprod-Developer set attaches. That set comes from stacks/45-identity, applied from the management account, and it is not applied yet. Until it is, nobody but you can open a tunnel, because the only assignment on the account today is AdministratorAccess. That stack is the gating item for the team.

A personal database role, one per person, so dbadmin never leaves your hands:

make db-user NAME=alice DB=primary                 # read-write; prints her password once
make db-user NAME=bob   DB=primary MODE=readonly
make db-user-drop NAME=alice DB=primary            # when she leaves

It runs through the bastion as dbadmin, creates the role with grants on the schema plus default privileges for future tables, and never stores the password. Roles are named after the person's username so prod-db finds them without configuration. They do not rotate; only the master password does.

Verified so far. Your session expired again mid-way, so I rendered the kit from a fixture of the outputs printed earlier and exercised the script: help, the GUI card, unknown-database and not-signed-in errors, and the tool checks all behave. The live render and the first make db-user need your login; both are one command each. The README's data-tier section now documents the whole flow.

--------------

Why per-app is not wasteful. 

On Fargate the cluster object is free; you pay for task vCPU and memory. The one per-cluster charge is Container Insights, which bills its custom metrics per cluster (roughly 10 USD a month each), so twelve clusters cost twelve times what one would — which is why it is off in prod (container_insights = false in the platform tfvars, 2026-09-29). What you get for the separation: ECS Exec audit logging scoped per application, make app-destroy APP=x that cannot touch anything else, and no two app stacks writing to a shared resource. That is the choice already built into modules/ecs-app, which names each one urbaniprod-prod-<app>-cluster.

Deploying one, end to end:

export AWS_PROFILE=urbani-prod

make app-new APP=eventos   # scaffolds envs/eventos.tfvars and backends/eventos.hcl
$EDITOR stacks/30-app/envs/eventos.tfvars
make app-plan  APP=eventos
make app-apply APP=eventos

make app-output APP=eventos   # the smoke test, with real values
curl -sSI -H 'Host: eventos-prod.urbani.io' http://urbaniprod-prod-alb-1567641204.us-east-2.elb.amazonaws.com/healthz

Use the new workflow

AWS_PROFILE=urbani-prod make ecr-pipelines-migrate

cp stacks/50-dns/backends/prod.hcl.example stacks/50-dns/backends/prod.hcl
terraform -chdir=stacks/50-dns init -reconfigure -backend-config=backends/prod.hcl

## Force redeploy of the Apps

export AWS_PROFILE=urbani-prod
export REGION=us-east-2
export APPS="auth coupons eventos gps info main media-manager oxxo payments recharges rpm seven static-cdd static stp support wallet"
for a in $APPS; do
  cl="urbaniprod-prod-${a}-cluster"
  svc="urbaniprod-prod-${a}-svc"
  out=$(aws ecs update-service --cluster "$cl" --service "$svc" --force-new-deployment --region $REGION \
        --query 'service.{svc:serviceName,deployId:deployments[?status==`PRIMARY`].id|[0]}' --output text 2>&1)
  if [ $? -eq 0 ]; then
    printf "%-16s OK   %s\n" "$a" "$out"
  else
    printf "%-16s FAIL %s\n" "$a" "$(echo "$out" | head -1)"
  fi
done

Important — import the 3 existing records first, or the apply will collide (auth/main/support already exist in Cloudflare). The README has the exact terraform import commands (with an API snippet to fetch
each record id). info does not exist, so apply will create it:

# after importing auth/main/support:
terraform -chdir=stacks/50-dns plan  -var-file=envs/prod.tfvars   # should show ONLY info to add
terraform -chdir=stacks/50-dns apply -var-file=envs/prod.tfvars

Then verify:

dig +short @anderson.ns.cloudflare.com info-prod.urbani.io   # expect 172.66.x / 104.20.x

Four fields matter per app:

Field	Value for auth
container_image	562974826616.dkr.ecr.us-east-2.amazonaws.com/urbaniprod/auth:latest
ecr_repository_arns	["arn:aws:ecr:us-east-2:562974826616:repository/urbaniprod/auth"]
container_port	one of 80, 3000, 5000, 8000, 8080
listener_rule_priority	unique per app; record it in stacks/30-app/README.md

Four things to know before you start:

Ten of thirteen repositories have images. main failed on docker push, and six and del-rio have no Dockerfile at the repository root. Those three cannot be deployed yet.
Everything is tagged latest. Terraform sees no change after a push, so a redeploy needs the deploy command the app output prints. Pinning by digest or per-build tag is the durable fix, and it makes rollbacks possible.
HTTPS is not on yet. certificate_validation_records_created is still false, so app rules attach to the HTTP listener. After you create the validation CNAMEs in Cloudflare and flip that flag, re-apply the platform and then each app so its rule moves to the HTTPS listener.
urbaniprod-rpm-prod-cluster is a hand-made leftover, matching the empty urbaniprod/rpm-prod repository. Nothing references it. Worth deleting so it is not mistaken for a real deployment.

How to prove it's working once the new image ships
  
After the Valkey-aware image deploys, re-run this exact check — it's the unambiguous signal:

AWS_PROFILE=urbani-prod aws cloudwatch get-metric-statistics --region us-east-2 \
  --namespace AWS/ElastiCache --metric-name CurrConnections \
  --dimensions Name=CacheClusterId,Value=urbaniprod-prod-valkey-001 \
  --start-time <t0> --end-time <t1> --period 300 --statistics Maximum

CurrConnections should jump above the ~4 baseline (by roughly tasks × pool size) — that's the proof the apps connected. And the app logs will stop showing 127.0.0.1 and show the Valkey endpoint instead.

brew install awscli libpq && brew link --force libpq
brew install --cask session-manager-plugin

cat aws-config.ini >> ~/.aws/config     # from the kit

./prod-db login          # opens the browser, once a day
./prod-db check          # must end with OK
./prod-db psql primary   # tunnel + psql, closes itself on quit

For pgAdmin or DBeaver: ./prod-db tunnel primary in one terminal, then ./prod-db gui primary prints the exact fields. Host 127.0.0.1, port 15432, database appdb, SSL mode require, and no SSH tunnel configured in the client — there is no SSH here.

The one thing that will generate support questions: prod-db defaults the Postgres user to their laptop's whoami, not their Identity Center username. Unless their machine login happens to be arturo_lara, they need export PGUSER=<the role you created>. Say it when you hand over the password and you will not hear about it again.

export AWS_PROFILE=urbani-prod
make db-user NAME=USER_NAME DB=primary PORT=25444

If port is busy:

for pid in $(pgrep -f session-manager-plugin); do       
  port=$(lsof -nP -iTCP -sTCP:LISTEN -a -p "$pid" 2>/dev/null | awk 'NR>1{print $9}' | sed 's/.*://')
  echo "  pid $pid  port ${port:-none}  age $(ps -o etime= -p "$pid" | tr -d ' ')"
done

Then kill the pid using the port: 25444

What exists now

tests/api/: generate.py builds the prod environment and a health collection from the app tfvars, so a new app is covered when its tfvars land. curate.py extracts the prod-safe reads from the export into public and authenticated collections, with hosts and tokens as Postman variables, as you wanted. run.sh is the portable runner, with make api-test, make api-check and make api-collections on top. The README has the full contract.
stacks/35-ci/: CodeBuild runner in the app subnets, started by ECS deployment-completed events, a daily schedule, and the pipelines. It ships tests/api on every apply, creates the empty secret prod/ci/api-tests, and alarms on failed runs through the platform topic. It validates.
create-ecr-pipeline.sh: pipelines are now Source → Build → Deploy → Test. Deploy forces a new ECS deployment and waits for the circuit breaker's verdict, so Terraform keeps the task definition. Test runs only that app's folders and is added once the runner exists.
I ran the real thing against prod. It surfaced something useful about Cloudflare: every health path and static-cdd's /api/... got the challenge, but static's /app/v2/support/url and gps's /app/kmz passed. The challenge looks scoped by path, not by client, so the rule you add should key on the runner's NAT addresses or the CI header rather than on paths. Also, coupons-prod, rpm-prod and stp-prod have no DNS yet.

Rollout order

cp stacks/35-ci/backends/example.hcl.example stacks/35-ci/backends/prod.hcl, then make ci-plan ENV=prod and make ci-apply ENV=prod.
make ci-output ENV=prod prints the NAT addresses for the Cloudflare rule and the command that sets the identities secret.
make ecr-pipelines-migrate rewrites existing pipelines to the four stages. The CloudFormation-owned urbaniprod-auth is skipped and needs the stages by hand.
Two behavior changes to be aware of. A push to a unit's branch will now deploy to prod, not just build. And a pipeline deployment is tested twice while run_on_deployment_events is on, which the tfvars documents.

On an agnostic CI. The portable piece is already here: run.sh plus Newman, driven only by environment variables, with JUnit output. CodeBuild is just the scheduler, and any CI that can run bash and node can call it unchanged. If you want the pipeline definition itself to be portable, Dagger is the tool built for that: pipelines as code that run identically on a laptop and inside any CI. Self-hosted, provider-agnostic runners such as Woodpecker or Buildkite agents are the other route. I would not add one until a second CI actually exists.

The dry run shows every unit still at Source,Build, with main still on the managed build action and push with no pipeline yet. So:

AWS_PROFILE=urbani-prod make ecr-pipelines          # creates push, and every unit's deploy project
AWS_PROFILE=urbani-prod make ecr-pipelines-migrate  # rewrites the 20 existing pipelines to add Deploy
The Test stage only appears after make ci-apply ENV=prod, then one more migrate. I moved the backend file you had copied into envs/ to stacks/35-ci/backends/prod.hcl, which is where make ci-init looks.

# REDIS
To run it locally, open the Valkey tunnel next to your Postgres one (or run make tunnel DB=valkey in envs-iac), then start the app as usual:

aws ssm start-session --profile urbani-prod --region us-east-2 \
  --target $(aws ec2 describe-instances --profile urbani-prod --region us-east-2 \
    --filters Name=tag:Name,Values=urbaniprod-prod-bastion Name=instance-state-name,Values=running \
    --query 'Reservations[0].Instances[0].InstanceId' --output text) \
  --document-name urbaniprod-prod-forward-valkey


aws ssm start-session --target i-045ea8d451c9e143a

redis-cli -h 127.0.0.1 -p 16379 --tls \     
  --sni master.urbaniprod-prod-valkey.eaw2ez.use1.cache.amazonaws.com \
  --user urbaniprod-prod-appuser --pass "$(./tools/valkey-token.py)" PING

## Logs

How to look at them reliably:

aws logs tail /aws/ecs/urbaniprod-prod-<app>/app --follow --since 1h --profile urbani-prod
Or in Logs Insights with every group under the prefix /aws/ecs/urbaniprod-prod- selected, which is the collector's own query:

fields @timestamp, @log, @message
| filter @message like /(?i)(error|exception|fatal|ECONNREFUSED|ETIMEDOUT)/
| sort @timestamp desc | limit 200


The variable should hold the base URL of the recargas API, scheme and host only, and the app appends paths like /urbani/customer. In this platform that can only be the public hostname, https://recharges-prod.urbani.io, because there is no internal load balancer, no service discovery, and every task's security group accepts traffic only from the ALB. The value you have is correct. I did not read the secret; the URL comes from the payments log line you pasted.

The 403 came from Cloudflare, confirmed end to end:

payments logged the POST at 04:57:34Z, answered 403 in 60 ms with an empty body.
recargas now logs every request. In that second it logged only its health checks.
The ALB access logs between 04:50Z and 05:05Z contain no request to recharges-prod at all, except a favicon from your own browser at 05:04:59Z. The request never reached AWS.
The ALB has no AWS WAF and no fixed-response rule, and its security group admits only Cloudflare's published ranges. Nothing else could have answered.
From my laptop the same URL passes Cloudflare with every user agent I tried, including an axios one, and reaches the app. GET returns the app's own 404 JSON with an x-request-id, since the route exists for POST and PUT only.
So Cloudflare rejects the call because it originates from the VPC's NAT address, which is an AWS datacenter IP, not because of the path or the headers. The empty body fits a Cloudflare block page that the payments logger serialized as an object.

The fix under the current design. Add a Cloudflare WAF custom rule with action Skip, covering the managed challenge and bot protection, for source IP equal to the NAT address. That is the same rule the CI runner already needs; make ci-output prints it under cloudflare_allowlist. Every service-to-service call egresses through that address, so one rule covers all nine apps that call recargas. The secret stays as it is.

NAT egress address: 52.0.33.190

The cost of this design is that internal calls hairpin out through the NAT and Cloudflare and back in, which adds a few milliseconds and NAT data charges. In prod that is negligible.

If you want east-west traffic to stay inside the VPC, two options in order of effort:

Private DNS override. Route 53 private hosted zones that resolve each app hostname to the ALB from inside the VPC, plus the NAT address added to the ALB security group. The apps keep their URLs and the wildcard certificate still validates. Cloudflare leaves the path, the NAT stays in it. It needs one zone per hostname because a single private urbani.io zone would shadow every other urbani.io name the apps resolve, and those live in secrets I cannot inspect. About 40 lines of Terraform across the workload preset and the app module.
ECS Service Connect. A Cloud Map namespace, a proxy sidecar in every task, task-to-task security group rules, and the URL secrets change to plain http://recharges:3000. This is the AWS-native answer with retries and per-call metrics, but the proxy takes CPU and memory from tasks that are sized 512/1024 today, and all 21 services must be re-applied.
My recommendation is the Cloudflare rule today, since CI needs it anyway, and option 1 only if the hairpin ever shows up in latency or the NAT bill. Say which one you want and I will write it.

## Service Connect rollout (app-to-app inside the VPC)

Order matters: a task only resolves the apps that had joined when it started.
prod.tfvars already records the database as it is live (db.t4g.xlarge, 500/700 GiB),
so the platform apply does not touch it.

export AWS_PROFILE=urbani-prod

# 1. Platform. The first run (2026-10-15) created the namespace and the mesh SG and
#    stopped on the egress rule's description; now expect "1 to add" (that rule)
make workload-plan ENV=prod
make workload-apply ENV=prod

# URBANI_RECARGAS_BASE_URL is already http://recharges in the tfvars of the nine
# apps that use it (auth coupons info main payments rpm static stp support), so
# their applies below switch it. recharges MUST be applied before any of them,
# or that app cannot resolve http://recharges until step 5.

# 2. Pilot: target first, then the caller
make app-apply APP=recharges
aws ecs wait services-stable --cluster urbaniprod-prod-recharges-cluster --services urbaniprod-prod-recharges-svc

make app-apply APP=payments
aws ecs wait services-stable --cluster urbaniprod-prod-payments-cluster --services urbaniprod-prod-payments-svc

# 3. Test from inside payments: expect a status code, not ENOTFOUND
TASK=$(aws ecs list-tasks --cluster urbaniprod-prod-payments-cluster --service-name urbaniprod-prod-payments-svc --query 'taskArns[0]' --output text)
aws ecs execute-command --cluster urbaniprod-prod-payments-cluster --task "$TASK" --container payments --interactive \
  --command "node -e \"require('http').get('http://recharges/', r => console.log(r.statusCode)).on('error', e => console.log(e.message))\""
aws logs tail /aws/ecs/urbaniprod-prod-recharges/service-connect --since 15m   # the proxy's own log

# 4. Everyone else (each apply asks for yes)
for a in auth cash-payments coupons eventos financial gps info main media-manager notifications oxxo rpm seven six static-cdd static stp support wallet; do
  make app-apply APP=$a || break
done

# 5. One more start for all 21, so each resolves all the others
make apps-redeploy

# 6. Only now move the other URL settings (NEW_WALLET_SERVICE_URL, CASH_BASE_URL)
#    to http://<slug>, one app at a time (stacks/30-app/README.md, "Calling another app")

## Remove AWS Config and Security Hub (cost, 2026-10-16)

Config cost 94 USD in the first 15 days of October (26,914 configuration items,
mostly ECS deployments). prod.tfvars of 15-account-security now has
enable_config = false and enable_security_hub = false (Hub needs Config).

aws sso login --profile urbani-prod
export AWS_PROFILE=urbani-prod
make security-init ENV=prod

# Keep the configuration history (9.6 MB, free): take its bucket out of Terraform
# so the destroy leaves it instead of failing on a non-empty, versioned bucket.
# Its lifecycle rule empties it within 365 days; delete the empty bucket then.
for r in aws_s3_bucket_policy.this aws_s3_bucket_lifecycle_configuration.this \
         aws_s3_bucket_server_side_encryption_configuration.this aws_s3_bucket_ownership_controls.this \
         aws_s3_bucket_public_access_block.this aws_s3_bucket_versioning.this aws_s3_bucket.this; do
  terraform -chdir=stacks/15-account-security state rm "module.config[0].$r"
done

# Expect destroys only: recorder + status, delivery channel, Config rules,
# the Config service-linked role, Security Hub + standards, two EventBridge rules
make security-plan ENV=prod
make security-apply ENV=prod

# Verify: no recorder, no hub
aws configservice describe-configuration-recorders --region us-east-2   # []
aws securityhub describe-hub --region us-east-2                         # error: not subscribed
