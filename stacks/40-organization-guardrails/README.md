# 40-organization-guardrails

Runs from the **management account**, against an organization that already
exists. Nothing here creates an organization or an account; it attaches
controls to what is there.

Read [docs/SECURITY.md](../../docs/SECURITY.md) first — it explains why these
controls have to live outside the account they protect, and which attach at
the root versus at an OU.

## Before the first apply, once, by hand

1. **Two accounts in a Security OU.** Create `Log Archive` and `Audit` in the
   Organizations console. Nothing else is ever deployed into them.
2. **Trusted access.** Organization trails and the Config aggregator need it,
   and the Terraform provider has no resource that grants it:

   ```bash
   aws organizations enable-aws-service-access --service-principal cloudtrail.amazonaws.com
   aws organizations enable-aws-service-access --service-principal config.amazonaws.com
   ```

   GuardDuty and Security Hub enable their own when the delegated
   administrator is registered.
3. **A state bucket in the management account.** Create `backend.hcl` here
   pointing at it; see `versions.tf`.
4. `cp terraform.tfvars.example terraform.tfvars` and fill in the account and
   OU ids.

Then:

```bash
AWS_PROFILE=urbani-management make org-guardrails-plan
AWS_PROFILE=urbani-management make org-guardrails-apply
```

## What it does

| Where | What | Why there |
|---|---|---|
| Management | Organization trail, every account, every region | A member account cannot stop it |
| Log Archive | The trail's bucket and key, Object Lock COMPLIANCE | Nobody logs in there; nobody can erase it |
| Audit | Delegated admin for GuardDuty, Security Hub, Config | One view of every account, enabled for accounts that do not exist yet |
| Root | `baseline-guardrails` SCP | Every member, security accounts included |
| Workload OUs | `protect-security-telemetry`, `region-restriction`, `workload-guardrails` SCPs | Not the Security OU — the audit account has to reconfigure the tooling it administers |

## After applying

The account baseline in `stacks/15-account-security` keeps working unchanged.
Its GuardDuty detector is adopted as a member; its Security Hub becomes a
member; its Config recorder feeds the aggregator. Nothing needs re-applying.

What does change: from inside UrbaniQA, `terraform destroy` of the security
baseline is now denied by SCP. That is the intended shape — removing the
audit trail is a management-account decision, made in a plan somebody reads.

## Adding a workload account later

Baseline first, OU second. The `workload-guardrails` SCP denies
`s3:PutAccountPublicAccessBlock` — the action that weakens the account-level
public access block is also the one that sets it — so an account placed in the
Workloads OU before `make security-apply` has run there will fail that apply.
Create the account, run the baseline with its credentials, then move it.

## Not tested from this repository

This stack was written and validated (`terraform validate`) but not planned
or applied: it needs management-account credentials this repository does not
hold. Read the first plan carefully.
