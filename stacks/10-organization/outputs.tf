output "organization_id" {
  description = "Organization id."
  value       = aws_organizations_organization.this.id
}

output "organization_arn" {
  description = "Organization ARN."
  value       = aws_organizations_organization.this.arn
}

output "root_id" {
  description = "Organization root id, the parent of every OU."
  value       = aws_organizations_organization.this.roots[0].id
}

output "management_account_id" {
  description = "Account this stack was applied from. Keep it free of workloads."
  value       = data.aws_caller_identity.management.account_id
}

output "organizational_unit_ids" {
  description = "OU ids keyed by slug."
  value       = { for k, ou in aws_organizations_organizational_unit.this : k => ou.id }
}

output "accounts" {
  description = "Member accounts keyed by slug."
  value = {
    for k, acct in aws_organizations_account.this : k => {
      id              = acct.id
      arn             = acct.arn
      name            = acct.name
      email           = acct.email
      ou              = var.accounts[k].ou
      access_role_arn = "arn:aws:iam::${acct.id}:role/${var.account_access_role_name}"
    }
  }
}

output "account_ids" {
  description = "Slug to account id. Paste these into the workload stack's env tfvars."
  value       = { for k, acct in aws_organizations_account.this : k => acct.id }
}

output "workload_tfvars" {
  description = "Copy-paste snippet wiring each account into stacks/20-workload."
  value = join("\n", [
    for k, acct in aws_organizations_account.this :
    "# envs/${k}.tfvars\naccount_id = \"${acct.id}\"\nenvironment = \"${k}\""
  ])
}
