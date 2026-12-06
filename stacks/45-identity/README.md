# 45-identity

Human access to UrbaniQA through IAM Identity Center. Runs from the
**management account** (or the account Identity Center administration was
delegated to), against the Identity Center the organization already has.

Two permission sets assigned to the QA account:

| Set | Policies | Session | Who |
|---|---|---|---|
| `UrbaniQA-Admin` | AdministratorAccess | 4 h | Whoever runs Terraform |
| `UrbaniQA-Developer` | ViewOnlyAccess + `urbaniqa-qa-developer` + `urbaniqa-qa-bastion-operator` | 8 h | The team: logs, ECS Exec, redeploys, bastion |

The two customer managed policies are created by `stacks/20-workload` and
referenced here by name, which is why the platform is applied first.

## Identity Center is in us-east-2. The workload is in us-east-2. That is fine.

Identity Center has one home region per organization and answers only there,
so this stack's provider points at us-east-2. What it produces is an IAM role
in the QA account, and IAM is global: the role works in us-east-2 like any
other. The only place both regions appear together is `~/.aws/config`:

```ini
[sso-session urbani-qa-env]
sso_region = us-east-2        # where Identity Center lives

[profile urbani-qa]
sso_session = urbani
region = us-east-2            # where the workload lives
```

The `cli_config` output prints the whole file. The permission sets also carry
a relay state, so the console opens in us-east-2 after sign-in rather than in
Identity Center's region. Nothing about the workload has to move.

One detail the workload already handles: the roles Identity Center provisions
carry the home region in their path
(`role/aws-reserved/sso.amazonaws.com/us-east-2/AWSReservedSSO_UrbaniQA-Developer_<suffix>`),
and the suffix is random. The workload key policy matches them with a
wildcard on both, so `kms_operator_permission_sets` takes the name alone.

## Before the first apply

1. Identity Center exists (it does) and the identity source is decided. With
   Google Workspace, Entra ID or Okta, create the two groups there and let
   SCIM sync them; with Identity Center's own directory, set
   `create_groups = true` or create them in the console.
2. `stacks/20-workload` has been applied, so the two policies exist in the
   account.
3. A state bucket in the management account, named in `backend.hcl` (see
   `versions.tf`), and `cp terraform.tfvars.example terraform.tfvars`.

```bash
AWS_PROFILE=urbani-management make identity-plan
AWS_PROFILE=urbani-management make identity-apply
make identity-output          # cli_config, next_steps
```

## After applying

- **MFA** is an Identity Center setting, not a Terraform resource: Settings →
  Authentication → *Always-on*. Or enforce it in the external provider.
- **Retire the bootstrap credential.** Once `aws sso login --profile urbani-qa`
  followed by `make whoami` shows an `AWSReservedSSO_` role in 701179923456,
  delete whatever IAM user or key the first applies used. The workload SCP
  denies creating another, and after this stack nobody needs one.
- **ECS Exec from a laptop** needs the key policy's agreement as well as the
  developer policy's: `kms_operator_permission_sets` in the workload tfvars
  lists both sets by default. If exec fails on KMS, that is the line to check.

## Failure modes worth knowing

- *"Policy not found"* while provisioning the developer set: the workload
  stack has not been applied to the account yet, or the policy names in
  `developer_customer_managed_policy_names` do not match its `<prefix>`.
- *"Group not found"* at plan: `create_groups` is false and the group is not
  in the identity store under that display name. Create it, or turn the flag on.
- *Credentials resolve to … but Identity Center is administered from …*: run
  from the management account, or set `delegated_administrator_account_id`.

## Not tested from this repository

Written and validated (`terraform validate`), not planned or applied: it
needs management-account credentials this repository does not hold. Read the
first plan.
