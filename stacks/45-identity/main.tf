# ---------------------------------------------------------------------------
# Human access to UrbaniQA, through IAM Identity Center
#
# Two permission sets, two groups, one account. A person signs in once at the
# access portal — with the organization's MFA policy applied — picks a role,
# and receives a session that expires. There is no IAM user to phish, no
# access key to leak, and nothing to rotate; the workload SCP forbids creating
# any of those in the account, and this is what replaces them.
#
#   UrbaniQA-Admin       AdministratorAccess. Runs Terraform. Four-hour
#                        sessions. The console lands in the workload region.
#   UrbaniQA-Developer   ViewOnlyAccess, plus the two policies the workload
#                        stack created in the account: logs, ECS Exec,
#                        redeploys, bastion sessions. Eight-hour sessions.
#
# Order matters once: stacks/20-workload must have been applied, because the
# developer set attaches its policies by name and provisioning fails if they
# are not there yet. Apply this stack right after the platform, then retire
# whatever credential the platform was applied with.
# ---------------------------------------------------------------------------

locals {
  common_tags = merge(var.tags, {
    managed_by = "terraform"
    stack      = "45-identity"
  })

  administration_account_id = coalesce(var.delegated_administrator_account_id, data.aws_organizations_organization.this.master_account_id)

  instance_arn      = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  identity_store_id = tolist(data.aws_ssoadmin_instances.this.identity_store_ids)[0]

  groups = {
    admins = {
      display_name = var.admin_group_name
      description  = "Administers the UrbaniQA account: runs Terraform, holds the ${var.admin_permission_set_name} permission set."
    }
    developers = {
      display_name = var.developer_group_name
      description  = "Works in the UrbaniQA environment: read everything, logs, ECS Exec, bastion. Holds the ${var.developer_permission_set_name} permission set."
    }
  }

  # try(): whichever of the two resources exists for the current create_groups.
  group_ids = {
    for k in keys(local.groups) : k => try(aws_identitystore_group.this[k].group_id, data.aws_identitystore_group.existing[k].group_id)
  }

  # Where the console opens after sign-in: the workload region, not Identity
  # Center's. Saves everyone the "why is the account empty" moment.
  console_home = "https://${var.workload_region}.console.aws.amazon.com/console/home?region=${var.workload_region}"
  ecs_console  = "https://${var.workload_region}.console.aws.amazon.com/ecs/v2/clusters?region=${var.workload_region}"

  # The path Identity Center gives the roles it provisions carries its home
  # region — except when that region is us-east-2. Documented for the outputs;
  # the workload's key policy matches it with a wildcard and does not care.
  role_path = var.identity_center_region == "us-east-2" ? "aws-reserved/sso.amazonaws.com/" : "aws-reserved/sso.amazonaws.com/${var.identity_center_region}/"

  access_portal_url = coalesce(var.access_portal_url, "https://${local.identity_store_id}.awsapps.com/start")
}

# The one Identity Center this organization has. Enabling it is a console
# action the provider cannot perform; with none enabled, this read fails and
# says so.
data "aws_ssoadmin_instances" "this" {}

# ---------------------------------------------------------------------------
# Groups: looked up, or created
# ---------------------------------------------------------------------------

data "aws_identitystore_group" "existing" {
  for_each = var.create_groups ? {} : local.groups

  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "DisplayName"
      attribute_value = each.value.display_name
    }
  }
}

resource "aws_identitystore_group" "this" {
  for_each = var.create_groups ? local.groups : {}

  identity_store_id = local.identity_store_id
  display_name      = each.value.display_name
  description       = each.value.description
}

# ---------------------------------------------------------------------------
# Permission sets
# ---------------------------------------------------------------------------

resource "aws_ssoadmin_permission_set" "admin" {
  name             = var.admin_permission_set_name
  description      = "Administers UrbaniQA (${var.account_id}): runs Terraform, is the key policies' administrator fallback. Short sessions on purpose."
  instance_arn     = local.instance_arn
  session_duration = var.admin_session_duration
  relay_state      = local.console_home

  tags = local.common_tags
}

resource "aws_ssoadmin_managed_policy_attachment" "admin" {
  for_each = toset(var.admin_managed_policy_arns)

  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn
  managed_policy_arn = each.value
}

resource "aws_ssoadmin_permission_set" "developer" {
  name             = var.developer_permission_set_name
  description      = "Works in UrbaniQA (${var.account_id}): read-only, plus logs, ECS Exec, redeploys and bastion sessions through the account's developer policies."
  instance_arn     = local.instance_arn
  session_duration = var.developer_session_duration
  relay_state      = local.ecs_console

  tags = local.common_tags
}

resource "aws_ssoadmin_managed_policy_attachment" "developer" {
  for_each = toset(var.developer_managed_policy_arns)

  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.developer.arn
  managed_policy_arn = each.value
}

# By name and path, resolved inside the target account when the set is
# provisioned there. This is why the workload stack gives both policies fixed
# names, and why it has to be applied before this stack.
resource "aws_ssoadmin_customer_managed_policy_attachment" "developer" {
  for_each = toset(var.developer_customer_managed_policy_names)

  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.developer.arn

  customer_managed_policy_reference {
    name = each.value
    path = "/"
  }
}

# ---------------------------------------------------------------------------
# Assignments: group × permission set × account
#
# The assignment is what provisions the role into the account. Policies are
# attached first so the role arrives complete rather than being reprovisioned.
# ---------------------------------------------------------------------------

resource "aws_ssoadmin_account_assignment" "admin" {
  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn

  principal_id   = local.group_ids.admins
  principal_type = "GROUP"

  target_id   = var.account_id
  target_type = "AWS_ACCOUNT"

  depends_on = [aws_ssoadmin_managed_policy_attachment.admin]
}

resource "aws_ssoadmin_account_assignment" "developer" {
  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.developer.arn

  principal_id   = local.group_ids.developers
  principal_type = "GROUP"

  target_id   = var.account_id
  target_type = "AWS_ACCOUNT"

  depends_on = [
    aws_ssoadmin_managed_policy_attachment.developer,
    aws_ssoadmin_customer_managed_policy_attachment.developer,
  ]
}
