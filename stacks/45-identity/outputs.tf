output "permission_sets" {
  description = "The two sets, and the pattern each one's provisioned role matches in the QA account."
  value = {
    admin = {
      name             = aws_ssoadmin_permission_set.admin.name
      arn              = aws_ssoadmin_permission_set.admin.arn
      session_duration = aws_ssoadmin_permission_set.admin.session_duration
      role_arn_pattern = "arn:aws:iam::${var.account_id}:role/${local.role_path}AWSReservedSSO_${aws_ssoadmin_permission_set.admin.name}_*"
    }
    developer = {
      name             = aws_ssoadmin_permission_set.developer.name
      arn              = aws_ssoadmin_permission_set.developer.arn
      session_duration = aws_ssoadmin_permission_set.developer.session_duration
      role_arn_pattern = "arn:aws:iam::${var.account_id}:role/${local.role_path}AWSReservedSSO_${aws_ssoadmin_permission_set.developer.name}_*"
    }
  }
}

output "kms_operator_permission_sets" {
  description = "What stacks/20-workload/envs/qa.tfvars must list under kms_operator_permission_sets for ECS Exec and bastion sessions to work from a laptop."
  value       = [aws_ssoadmin_permission_set.admin.name, aws_ssoadmin_permission_set.developer.name]
}

output "groups" {
  description = "The groups assigned, with their ids. Membership is managed in the Identity Center console or in the external identity provider, never here."
  value = {
    for k, g in local.groups : k => {
      name = g.display_name
      id   = local.group_ids[k]
    }
  }
}

output "access_portal_url" {
  description = "Where people sign in. Derived from the identity store id unless access_portal_url names a custom alias."
  value       = local.access_portal_url
}

output "cli_config" {
  description = "Ready to paste into ~/.aws/config. The two regions differ on purpose: sso_region is Identity Center's, region is the workload's."
  value       = <<-EOT
    # ~/.aws/config — one session for the organization, one profile per role.
    # sso_region is where Identity Center lives; region is where the workload
    # lives. They are independent settings.

    [sso-session ${var.sso_session_name}]
    sso_start_url = ${local.access_portal_url}
    sso_region = ${var.identity_center_region}
    sso_registration_scopes = sso:account:access

    [profile urbani-qa]
    sso_session = ${var.sso_session_name}
    sso_account_id = ${var.account_id}
    sso_role_name = ${aws_ssoadmin_permission_set.admin.name}
    region = ${var.workload_region}

    [profile urbani-qa-dev]
    sso_session = ${var.sso_session_name}
    sso_account_id = ${var.account_id}
    sso_role_name = ${aws_ssoadmin_permission_set.developer.name}
    region = ${var.workload_region}

    # then:
    #   aws sso login --profile urbani-qa
    #   AWS_PROFILE=urbani-qa make whoami
  EOT
}

output "next_steps" {
  description = "What Terraform cannot do here, in order."
  value = [
    "Require MFA: Identity Center → Settings → Authentication → Multi-factor authentication → 'Always-on' (or enforce it in the external identity provider). There is no Terraform resource for this setting.",
    "Add people to ${var.admin_group_name} and ${var.developer_group_name} — in the Identity Center console, or in the identity provider if groups are synchronised from one.",
    "Each person: paste cli_config into ~/.aws/config, then `aws sso login --profile urbani-qa` and `make whoami` should print ${var.account_id} and an AWSReservedSSO_ role.",
    "Retire the bootstrap access the QA stacks were first applied with. If it was an Identity Center assignment of a predefined set such as AdministratorAccess, remove that assignment (or keep it deliberately, and keep the set listed in kms_operator_permission_sets). If it was an IAM user or access key, delete it: the workload SCP will refuse to create one again.",
    "If a developer's `aws ecs execute-command` fails on KMS, kms_operator_permission_sets in stacks/20-workload/envs/qa.tfvars must list both sets and the platform must be re-applied.",
  ]
}
