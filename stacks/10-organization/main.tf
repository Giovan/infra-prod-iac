# ---------------------------------------------------------------------------
# OPTIONAL. Skip this stack if you already have accounts.
#
# It exists to build an organization from nothing: a management account that is
# not yet in an organization becomes one, and the member accounts are created
# from scratch. Nothing else in this repo depends on it. The workload stack
# builds into whatever account your credentials resolve to, so pointing it at
# an account you already have needs none of this.
#
# Two things it is deliberately not:
#
#   - A way to adopt existing accounts. aws_organizations_account creates; it
#     does not attach. Moving an account you already own into an OU is
#     `aws organizations move-account`, or an import, not an apply here.
#   - A place to manage SCPs for an organization somebody else runs. The SCPs
#     in scp.tf attach to this stack's own root and OUs.
# ---------------------------------------------------------------------------

data "aws_caller_identity" "management" {}

# feature_set ALL is what makes service control policies possible at all;
# CONSOLIDATED_BILLING organizations cannot enforce guardrails.
resource "aws_organizations_organization" "this" {
  feature_set                   = "ALL"
  aws_service_access_principals = var.aws_service_access_principals

  enabled_policy_types = var.enable_service_control_policies ? [
    "SERVICE_CONTROL_POLICY",
    "TAG_POLICY",
  ] : ["TAG_POLICY"]
}

resource "aws_organizations_organizational_unit" "this" {
  for_each = var.organizational_units

  name      = each.value.name
  parent_id = aws_organizations_organization.this.roots[0].id

  tags = { Name = each.value.name }
}

resource "aws_organizations_account" "this" {
  for_each = var.accounts

  name      = each.value.name
  email     = each.value.email
  parent_id = aws_organizations_organizational_unit.this[each.value.ou].id

  role_name                  = var.account_access_role_name
  iam_user_access_to_billing = "ALLOW"

  # Deleting an aws_organizations_account only removes it from Terraform state
  # unless this is true. Closing an account is irreversible for 90 days, so the
  # default here is to leave the account alive and let a human close it.
  close_on_deletion = false

  tags = {
    Name        = each.value.name
    environment = each.key
  }

  lifecycle {
    # role_name and the billing flag are only honoured at creation time; AWS
    # never reports them back, which would otherwise force a replacement.
    ignore_changes = [role_name, iam_user_access_to_billing]
  }
}
