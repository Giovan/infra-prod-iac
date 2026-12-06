# stacks/50-dns — Cloudflare DNS as code

Manages the Cloudflare records that point app hostnames at the shared ALB, and
(optionally) ACM DNS-validation records. Separate state from the workload/app
stacks so DNS changes never appear in an unrelated plan.

## Why this exists

App hostnames were being created by hand in the Cloudflare dashboard, which
produced repeated failures: doubled names (`info-qa.urbani.io.urbani.io` from
entering the FQDN in the relative Name field), grey-cloud records the
Cloudflare-locked ALB refuses, and records that silently never saved. As code,
the record is unambiguous and reviewable.

## One-time setup

1. Create a **scoped** Cloudflare API token (dashboard → My Profile → API Tokens):
   - Permissions: `Zone > DNS > Edit`, `Zone > Zone > Read`
   - Zone Resources: Include > Specific zone > `urbani.io`
   Do **not** use the Global API Key.

2. Export it (the provider reads it directly; it never enters tfvars or state):

   ```bash
   export CLOUDFLARE_API_TOKEN=****
   ```

3. Backend config:

   ```bash
   cp backends/qa.hcl.example backends/qa.hcl
   terraform -chdir=stacks/50-dns init -reconfigure -backend-config=backends/qa.hcl
   ```

## Apply

```bash
export CLOUDFLARE_API_TOKEN=****
terraform -chdir=stacks/50-dns plan  -var-file=envs/qa.tfvars
terraform -chdir=stacks/50-dns apply -var-file=envs/qa.tfvars
```

## Adopting records that already exist (auth, main, support)

`auth-qa`, `main-qa`, `support-qa` already exist in Cloudflare. Import them so
the first apply does not try to recreate (and collide):

```bash
# record id: dashboard → DNS → the record → ...or via API:
#   curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
#     "https://api.cloudflare.com/client/v4/zones/<zone_id>/dns_records?name=auth-qa.urbani.io" \
#     | jq -r '.result[0].id'
terraform -chdir=stacks/50-dns import -var-file=envs/qa.tfvars \
  'cloudflare_record.app["auth"]'    <zone_id>/<record_id>
terraform -chdir=stacks/50-dns import -var-file=envs/qa.tfvars \
  'cloudflare_record.app["main"]'    <zone_id>/<record_id>
terraform -chdir=stacks/50-dns import -var-file=envs/qa.tfvars \
  'cloudflare_record.app["support"]' <zone_id>/<record_id>
```

`info-qa` does NOT exist yet (the dashboard attempt never became live), so it
needs no import — apply will create it.

## Adding an app

Add one line to `app_hostnames` in `envs/qa.tfvars` and apply. That is the whole
change; no dashboard step, no doubled-name risk.

## Verify

```bash
terraform -chdir=stacks/50-dns output app_records
dig +short @anderson.ns.cloudflare.com info-qa.urbani.io   # expect Cloudflare IPs (172.66.x / 104.20.x)
```
