# 30-app — one application per state file

The platform (`stacks/20-workload`) is built once. This stack is applied once
per application, so creating, redeploying or destroying one app never puts
another app — or the platform — in the plan.

```bash
cp envs/example.tfvars.example envs/checkout.tfvars
cp backends/example.hcl.example backends/checkout.hcl
$EDITOR envs/checkout.tfvars backends/checkout.hcl

make app-plan  APP=checkout
make app-apply APP=checkout
```

## What one app gets

Its own ECS cluster, service, task definition, task role, execution role, two
log groups and autoscaling — from the same [`ecs-service`](../../modules/ecs-service)
module the platform's own service uses. Plus a target group, a host-based rule
on the shared load balancer, opt-in reachability to Postgres, Valkey and MSK,
and five alarms on the shared alert topic.

It shares the VPC, the load balancer, the data tier, the NAT gateways, the KMS
key and the bastion. That is the point: the expensive things are built once.

## Listener rule priorities

Every app needs a priority unique across the shared listener. Terraform cannot
allocate these for you — each app has its own state and cannot see the others —
so they are recorded here. **Add a row before you apply.**

| Priority | App | Host |
|---|---|---|
| 100 | auth | `auth-qa.urbani.io` |
| 110 | main | `main-qa.urbani.io` |
| 120 | support | `support-qa.urbani.io` |
| 130 | info | `info-qa.urbani.io` |
| 140 | recharges | `recharges-qa.urbani.io` (reserved; no image yet) |
| 150 | static | `static-qa.urbani.io` |
| 160 | static-cdd | `static-cdd-qa.urbani.io` |
| 180 | payments | `payments-qa.urbani.io` |
| 190 | gps | `gps-qa.urbani.io` |
| 200 | media-manager | `media-manager-qa.urbani.io` |
| 210 | eventos | `eventos-qa.urbani.io` |
| 230 | wallet | `wallet-qa.urbani.io` |
| 300 | coupons | `coupons-qa.urbani.io` |

Leave gaps of 10. A collision is not silent: the second apply fails with
`PriorityInUse`, which is annoying but not damaging.

## Before DNS exists

The listener rule matches the `Host` header, not the address you connected to,
so an app is testable the moment it is applied:

```bash
curl -sSI -H 'Host: checkout.qa.urbani.mx' http://$(terraform -chdir=../20-workload output -raw application_url | sed 's|http://||')/
```

`make app-output APP=checkout` prints this command with the values filled in.

## Adding a new container port

The load balancer may only forward to the ports in the platform's
`alb_target_ports`. If an app needs a port that is not listed, add it in
`stacks/20-workload/envs/qa.tfvars` and apply the platform first — the app
plan fails with a message naming the allowed ports rather than building a
service the load balancer cannot reach.

That list lives in the shared stack rather than here because a security group
rule is identified by protocol, port and source: two apps both adding "egress
to the VPC on 8080" would be the same rule twice, and the second apply would
fail on a duplicate.

## Calling another app

Inside the VPC an app calls another as `http://<slug>`, for example
`http://recharges`. It does not use `https://recharges-qa.urbani.io`, which
leaves through the NAT gateway, crosses Cloudflare and comes back in through
the load balancer. Cloudflare can refuse that round trip: on 2026-10-08 it
answered payments with a 403 that never reached AWS.

The name is ECS Service Connect: each task gets an ECS-managed proxy that
resolves every app in the platform's namespace and connects to a healthy task
of it, on the platform's `service_connect_port` (18080). The tasks of every
app carry a shared "mesh" security group, and every app admits that group on
that port. The load balancer still targets `container_port` directly, so
public traffic never passes through the proxy.

| | Public path | Service Connect |
|---|---|---|
| URL | `https://recharges-qa.urbani.io` | `http://recharges` |
| Hops | NAT, Cloudflare, ALB | proxy in caller's task, then proxy in target's task |
| Can be refused by Cloudflare | yes | no |
| Timeout | ALB idle 60 s | `service_connect_timeout_seconds` of the target, 60 s |
| Cost | NAT data processing, both ways | none |

`make app-output APP=<app>` prints the name under `app.internal_url`. The
proxy's own log is `/aws/ecs/<prefix>-<app>/service-connect`; request counts,
4xx/5xx and response time per app are in CloudWatch under `AWS/ECS` with the
`DiscoveryName` dimension.

### Rolling it out

A task resolves only the apps that had joined *when it started*. The order
therefore matters, and pointing a URL at `http://<slug>` comes last.

1. `make workload-apply ENV=qa`: creates the namespace and the mesh group.
   Nothing about any running app changes.
2. Pilot with one target and one caller:
   `make app-apply APP=recharges`, then `make app-apply APP=payments`.
   Each apply replaces that app's tasks once.
3. Check from inside the caller. `make app-output APP=payments` prints the
   `exec` command; in the shell:
   `node -e "require('http').get('http://recharges/', r => console.log(r.statusCode))"`
4. `make app-apply APP=<app>` for every other app.
5. `make apps-redeploy`: every app starts once more and now resolves all
   the others.
6. Point the callers at the new names (below), one app at a time.

### Pointing a caller at the new name

The URLs live in shared secrets, `URBANI_RECARGAS_BASE_URL` in
`qa/UrbaniApp/Integrations` for nine apps among them. A URL is not a secret,
so move it per app. Delete the key from that app's `container_secrets` and set
it in `container_environment`:

```hcl
container_environment = {
  URBANI_RECARGAS_BASE_URL = "http://recharges"
}
```

Keep whatever path the secret's value has after the hostname. If it is
`https://recharges-qa.urbani.io/api`, the new value is `http://recharges/api`.
The stack refuses a name set in both maps, so a half-done move fails the plan
instead of the deployment.

Before moving a URL, check two things on the target app:

- **It must not redirect plain HTTP.** Calls arrive without
  `X-Forwarded-Proto: https`. An app that redirects such requests to HTTPS
  sends its callers to `https://recharges`, which does not exist.
- **It must not depend on the public `Host` header.** The header is now
  `recharges`.

| Key | Callers | Target |
|---|---|---|
| `URBANI_RECARGAS_BASE_URL` | auth, coupons, info, main, payments, rpm, static, stp, support | recharges; moved to `http://recharges` in all nine on 2026-10-15 |
| `NEW_WALLET_SERVICE_URL` | coupons, info, main, payments, rpm, static, support, wallet | wallet |
| `CASH_BASE_URL` | info, main, payments, rpm, static, stp, support | cash-payments |

These three are inferred from the key names. Check each target against the
value in the secret before moving it.

`enable_service_connect = false` in an app's tfvars keeps it out of the mesh:
that app cannot be called by name and cannot resolve the others.

## Deploying from GitHub Actions

Set `github_repository` to the repository's name and apply. The stack creates
`<prefix>-<app>-deploy`, a role with no key: a workflow in that repository
trades a token GitHub signed for one hour of it, through the identity provider
the platform registered. Then:

```bash
make app-output APP=checkout
```

prints, under `github`, a complete workflow to commit. The role may push this
app's image to its ECR repositories and roll its service; it cannot register a
task definition, touch another app, or read a secret. The trust policy matches
the token's subject against `repo:<org>/<repo>:environment:qa`, so:

- **Create a GitHub environment named `qa`** in the repository (Settings →
  Environments) and give it required reviewers. A job outside that environment
  is refused by AWS, not by GitHub.
- **A deploy is a push plus a redeploy.** The workflow pushes to the tag the
  task definition names and calls `update-service --force-new-deployment`;
  Terraform stays the owner of the task definition. Set a per-environment tag
  such as `:qa` in `container_image` for this to work.
- **If the platform pins the organization id** (`github_organization_id`), the
  output also carries `subject_command`: one `gh api` call that tells GitHub to
  put the id in the token's subject. Run it once per repository before the
  first deploy, or STS refuses the token. To set it for every repository at
  once, the same call at `orgs/<org>/actions/oidc/customization/sub` sets the
  default; repositories inherit it unless they override.
- **If STS refuses the token**, the `subjects` output is what the role
  expects; compare it with what the workflow actually presents by decoding
  the token (GitHub's OIDC docs show a two-line `actions/github-script` step
  that prints its claims). The two must match exactly, environment included.

## Where data access is declared

The platform's own rules are in
[`20-workload/data-access.tf`](../20-workload/data-access.tf). Each app adds
its own, from its own state, named after the app. To see all of them together:

```bash
make data-access
```
