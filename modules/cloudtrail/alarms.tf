# ---------------------------------------------------------------------------
# Alarms derived from the trail
#
# The CIS AWS Foundations Benchmark monitoring section, plus two this stack
# cares about specifically. Each is a metric filter on the CloudWatch copy of
# the trail and an alarm that fires on the first match in five minutes.
#
# Two groups. The first is always on: it watches identity, keys, the trail
# itself and the other security tooling — the things an intruder touches
# early. The second watches network configuration and is off by default,
# because in an account where Terraform runs several times a day it would fire
# on every apply, and an alarm that fires on every apply is muted within a
# week.
# ---------------------------------------------------------------------------

locals {
  identity_and_tooling_filters = {
    root-usage = {
      description = "The root user did something. It should never be used; this is either a break-glass event somebody already knows about, or the worst kind of news."
      threshold   = 1
      pattern     = "{ $.userIdentity.type = \"Root\" && $.userIdentity.invokedBy NOT EXISTS && $.eventType != \"AwsServiceEvent\" }"
    }

    console-signin-without-mfa = {
      description = "An IAM user signed in to the console without MFA. Humans should arrive through SSO; an IAM user with console access and no MFA is a standing credential waiting to leak."
      threshold   = 1
      pattern     = "{ ($.eventName = \"ConsoleLogin\") && ($.additionalEventData.MFAUsed != \"Yes\") && ($.userIdentity.type = \"IAMUser\") && ($.responseElements.ConsoleLogin = \"Success\") }"
    }

    console-auth-failures = {
      description = "Repeated failed console sign-ins. Three in five minutes is somebody guessing."
      threshold   = 3
      pattern     = "{ ($.eventName = ConsoleLogin) && ($.errorMessage = \"Failed authentication\") }"
    }

    unauthorized-api-calls = {
      description = "A burst of AccessDenied or UnauthorizedOperation responses: a principal probing what it is allowed to do, or an automation broken in a way worth knowing about."
      threshold   = var.unauthorized_calls_threshold
      pattern     = "{ ($.errorCode = \"*UnauthorizedOperation\") || ($.errorCode = \"AccessDenied*\") }"
    }

    iam-policy-changes = {
      description = "An IAM policy was created, changed, attached or detached. Terraform does this on purpose; anyone else doing it is the event to read."
      threshold   = 1
      pattern     = "{ ($.eventSource = iam.amazonaws.com) && (($.eventName = DeleteGroupPolicy) || ($.eventName = DeleteRolePolicy) || ($.eventName = DeleteUserPolicy) || ($.eventName = PutGroupPolicy) || ($.eventName = PutRolePolicy) || ($.eventName = PutUserPolicy) || ($.eventName = CreatePolicy) || ($.eventName = DeletePolicy) || ($.eventName = CreatePolicyVersion) || ($.eventName = DeletePolicyVersion) || ($.eventName = AttachRolePolicy) || ($.eventName = DetachRolePolicy) || ($.eventName = AttachUserPolicy) || ($.eventName = DetachUserPolicy) || ($.eventName = AttachGroupPolicy) || ($.eventName = DetachGroupPolicy)) }"
    }

    iam-user-credential-changes = {
      description = "An IAM user or access key was created, or a login profile added. This account's humans use roles; a new long-lived credential is either a mistake or persistence."
      threshold   = 1
      pattern     = "{ ($.eventSource = iam.amazonaws.com) && (($.eventName = CreateUser) || ($.eventName = CreateAccessKey) || ($.eventName = CreateLoginProfile) || ($.eventName = UpdateLoginProfile) || ($.eventName = DeactivateMFADevice) || ($.eventName = DeleteVirtualMFADevice)) }"
    }

    cloudtrail-changes = {
      description = "The trail itself was created, changed, stopped or deleted. Stopping the trail is the first thing an intruder with admin does; this is the alarm that fires while they do it."
      threshold   = 1
      pattern     = "{ ($.eventSource = cloudtrail.amazonaws.com) && (($.eventName = CreateTrail) || ($.eventName = UpdateTrail) || ($.eventName = DeleteTrail) || ($.eventName = StartLogging) || ($.eventName = StopLogging) || ($.eventName = PutEventSelectors)) }"
    }

    security-tooling-changes = {
      description = "GuardDuty, Security Hub or AWS Config was disabled or reconfigured. The same event as stopping the trail, for the other eyes."
      threshold   = 1
      pattern     = "{ (($.eventSource = guardduty.amazonaws.com) && (($.eventName = DeleteDetector) || ($.eventName = UpdateDetector) || ($.eventName = DisassociateFromAdministratorAccount) || ($.eventName = DeletePublishingDestination))) || (($.eventSource = securityhub.amazonaws.com) && (($.eventName = DisableSecurityHub) || ($.eventName = BatchDisableStandards))) || (($.eventSource = config.amazonaws.com) && (($.eventName = StopConfigurationRecorder) || ($.eventName = DeleteDeliveryChannel) || ($.eventName = DeleteConfigurationRecorder) || ($.eventName = PutConfigurationRecorder))) || (($.eventSource = access-analyzer.amazonaws.com) && ($.eventName = DeleteAnalyzer)) }"
    }

    kms-key-disable-or-delete = {
      description = "A customer-managed key was disabled or scheduled for deletion. Every secret, log and volume encrypted with it becomes unreadable when that completes."
      threshold   = 1
      pattern     = "{ ($.eventSource = kms.amazonaws.com) && (($.eventName = DisableKey) || ($.eventName = ScheduleKeyDeletion) || ($.eventName = PutKeyPolicy)) }"
    }

    s3-bucket-policy-changes = {
      description = "A bucket policy, ACL, lifecycle or replication rule changed. Making a bucket public or replicating it elsewhere is a one-call exfiltration."
      threshold   = 1
      pattern     = "{ ($.eventSource = s3.amazonaws.com) && (($.eventName = PutBucketAcl) || ($.eventName = PutBucketPolicy) || ($.eventName = PutBucketCors) || ($.eventName = PutBucketLifecycle) || ($.eventName = PutBucketReplication) || ($.eventName = DeleteBucketPolicy) || ($.eventName = DeleteBucketCors) || ($.eventName = DeleteBucketLifecycle) || ($.eventName = DeleteBucketReplication) || ($.eventName = PutBucketPublicAccessBlock) || ($.eventName = DeleteBucketPublicAccessBlock)) }"
    }

    organizations-changes = {
      description = "Something changed at the organization level as seen from this account: a policy attached or detached, an account moved, an invitation handled."
      threshold   = 1
      pattern     = "{ ($.eventSource = organizations.amazonaws.com) && (($.eventName = AcceptHandshake) || ($.eventName = AttachPolicy) || ($.eventName = CreateAccount) || ($.eventName = CreateOrganizationalUnit) || ($.eventName = CreatePolicy) || ($.eventName = DeclineHandshake) || ($.eventName = DeleteOrganization) || ($.eventName = DeleteOrganizationalUnit) || ($.eventName = DeletePolicy) || ($.eventName = DetachPolicy) || ($.eventName = DisablePolicyType) || ($.eventName = EnablePolicyType) || ($.eventName = InviteAccountToOrganization) || ($.eventName = LeaveOrganization) || ($.eventName = MoveAccount) || ($.eventName = RemoveAccountFromOrganization) || ($.eventName = UpdatePolicy) || ($.eventName = UpdateOrganizationalUnit)) }"
    }
  }

  network_filters = {
    security-group-changes = {
      description = "A security group rule was added, removed or a group created or deleted."
      threshold   = 1
      pattern     = "{ ($.eventName = AuthorizeSecurityGroupIngress) || ($.eventName = AuthorizeSecurityGroupEgress) || ($.eventName = RevokeSecurityGroupIngress) || ($.eventName = RevokeSecurityGroupEgress) || ($.eventName = CreateSecurityGroup) || ($.eventName = DeleteSecurityGroup) }"
    }

    network-acl-changes = {
      description = "A network ACL or one of its entries changed."
      threshold   = 1
      pattern     = "{ ($.eventName = CreateNetworkAcl) || ($.eventName = CreateNetworkAclEntry) || ($.eventName = DeleteNetworkAcl) || ($.eventName = DeleteNetworkAclEntry) || ($.eventName = ReplaceNetworkAclEntry) || ($.eventName = ReplaceNetworkAclAssociation) }"
    }

    gateway-changes = {
      description = "An internet or customer gateway was created, attached, detached or deleted. New egress paths are how an isolated tier stops being isolated."
      threshold   = 1
      pattern     = "{ ($.eventName = CreateCustomerGateway) || ($.eventName = DeleteCustomerGateway) || ($.eventName = AttachInternetGateway) || ($.eventName = CreateInternetGateway) || ($.eventName = DeleteInternetGateway) || ($.eventName = DetachInternetGateway) }"
    }

    route-table-changes = {
      description = "A route or route table changed. The data tier's safety rests on its route tables having no default route."
      threshold   = 1
      pattern     = "{ ($.eventName = CreateRoute) || ($.eventName = CreateRouteTable) || ($.eventName = ReplaceRoute) || ($.eventName = ReplaceRouteTableAssociation) || ($.eventName = DeleteRouteTable) || ($.eventName = DeleteRoute) || ($.eventName = DisassociateRouteTable) }"
    }

    vpc-changes = {
      description = "A VPC was created or deleted, or a peering connection or VPC-level setting changed."
      threshold   = 1
      pattern     = "{ ($.eventName = CreateVpc) || ($.eventName = DeleteVpc) || ($.eventName = ModifyVpcAttribute) || ($.eventName = AcceptVpcPeeringConnection) || ($.eventName = CreateVpcPeeringConnection) || ($.eventName = DeleteVpcPeeringConnection) || ($.eventName = RejectVpcPeeringConnection) || ($.eventName = AttachClassicLinkVpc) || ($.eventName = DetachClassicLinkVpc) || ($.eventName = DisableVpcClassicLink) || ($.eventName = EnableVpcClassicLink) }"
    }
  }

  filters = merge(
    local.identity_and_tooling_filters,
    var.enable_network_change_alarms ? local.network_filters : {},
  )

  alarm_actions = var.alert_topic_arn == null ? [] : [var.alert_topic_arn]
}

resource "aws_cloudwatch_log_metric_filter" "this" {
  for_each = local.filters

  name           = "${var.name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.this.name
  pattern        = each.value.pattern

  metric_transformation {
    name          = "${var.name}-${each.key}"
    namespace     = "CloudTrailMetrics"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.filters

  alarm_name        = "${var.name}-${each.key}"
  alarm_description = each.value.description

  namespace   = aws_cloudwatch_log_metric_filter.this[each.key].metric_transformation[0].namespace
  metric_name = aws_cloudwatch_log_metric_filter.this[each.key].metric_transformation[0].name
  statistic   = "Sum"
  period      = 300

  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  evaluation_periods  = 1

  # Silence means nothing happened, which for every one of these is the good
  # case.
  treat_missing_data = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}
