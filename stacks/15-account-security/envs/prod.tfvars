# Account security baseline for UrbaniProd (562974826616).
#
#   AWS_PROFILE=urbani-prod make security-apply ENV=prod
#
# Applied once, before the workload. Account-scoped: a second Prod environment
# in this account shares all of it and does not get a second copy.

account_id = "562974826616"
region     = "us-east-2"
name       = "urbaniprod-security"

account_alias = "urbani-prod"

# --- Alerting --------------------------------------------------------------
#
# FILL THIS IN BEFORE THE FIRST APPLY. The security audience, not the on-call
# rotation for the load balancer — root logins and GuardDuty findings should
# reach whoever owns the response to an intrusion.

alert_emails = ["equipo-infraestructura@urbani.com.mx", "giovanni.alfaro@urbani.com.mx"]

# --- CloudTrail ------------------------------------------------------------
#
# COMPLIANCE, not GOVERNANCE: with known adversaries, the property that matters
# is that an attacker who gains administrator access cannot erase the record
# of how they got in. Under COMPLIANCE nobody can — not an administrator, not
# the root user, not a Terraform destroy — until each log file is a year old.
# The bucket therefore cannot be removed for a year after the last write; for
# a few megabytes of audit logs that is the right trade.

trail_object_lock_mode = "COMPLIANCE"
trail_object_lock_days = 365

# Object-level access to the state bucket is recorded too. Reading Terraform
# state is reconnaissance — it is a map of every endpoint and role in the
# environment — and it is the one bucket whose reads are worth paying to log.
trail_s3_data_event_bucket_arns = [
  "arn:aws:s3:::urbaniprod-tfstate-562974826616-us-east-2",
]

# Off: Terraform changes security groups and routes here several times a day,
# and an alarm that fires on every apply is muted within a week. The identity,
# key and tooling alarms stay on regardless.
enable_network_change_alarms = false

# --- Detection -------------------------------------------------------------

enable_guardduty                    = true
enable_guardduty_runtime_monitoring = true
guardduty_min_alert_severity        = 4

# Off since 2026-10-16, on cost. The recorder captured every resource type
# continuously, and every ECS deployment churns task ENIs, task definitions
# and security group rules: 26,914 configuration items in the first half of
# October, 94 USD in fifteen days against a 200-250 USD monthly target for the
# whole account. Security Hub goes with it, since its controls are Config
# rules. CloudTrail (who did what), GuardDuty (attacks) and Access Analyzer
# stay on. To bring Config back cheaply, record a short list of resource types
# with daily frequency rather than everything continuously.
enable_config          = false
enable_security_hub    = false
enable_access_analyzer = true

# --- Key -------------------------------------------------------------------
#
# Administration stays with the account root until the role that runs
# Terraform is known. Then name it and a break-glass role, as for the workload
# key in stacks/20-workload/envs/prod.tfvars.
#
# kms_administrator_arns = []

tags = {
  owner       = "platform-team"
  cost_center = "engineering"
  account     = "urbani-prod"
}

# --- Who may touch the protected bucket --------------------------------------
#
# The trail bucket's own policy denies deleting the bucket or its policy to
# everyone, and changing the default retention to everyone except these
# permission sets — the ones that run Terraform. AdministratorAccess is the
# set the account was bootstrapped with; UrbaniProd-Admin arrives with
# stacks/45-identity.
administrator_permission_sets = ["UrbaniProd-Admin", "AdministratorAccess"]
