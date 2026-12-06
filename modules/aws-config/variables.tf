variable "name" {
  description = "Name prefix for the recorder, delivery channel, bucket and rules."
  type        = string
}

variable "account_id" {
  description = "Account being recorded. Used in the bucket policy."
  type        = string
}

variable "bucket_retention_days" {
  description = "How long configuration snapshots and history stay in the delivery bucket."
  type        = number
  default     = 365
}

variable "snapshot_delivery_frequency" {
  description = "How often a full configuration snapshot is written. Changes are delivered as they happen regardless."
  type        = string
  default     = "TwentyFour_Hours"
}

variable "alert_topic_arn" {
  description = "Topic notified when a rule flips to NON_COMPLIANT. Null means compliance is only visible in the console and Security Hub."
  type        = string
  default     = null
}

variable "enable_alerts" {
  description = <<-EOT
    Create the EventBridge rule and target that publish to alert_topic_arn.
    A separate switch rather than "alert_topic_arn != null" on purpose: the
    topic is normally created in the same apply, so its ARN is not known when
    the plan decides how many resources exist, and count cannot depend on it.
    Set false only when there is genuinely no topic to publish to.
  EOT
  type        = bool
  default     = true
}

variable "rules" {
  description = <<-EOT
    Managed rules to evaluate, keyed by a short name. Each entry names the AWS
    managed rule identifier and optionally its parameters as a JSON string.

    The default set is chosen for this repo's shape — ECS, RDS, ElastiCache,
    MSK, a bastion, one load balancer — and for the controls the rest of the
    baseline depends on. Every rule costs a little per evaluation; add what you
    will act on, not everything the catalogue offers.
  EOT
  type = map(object({
    identifier       = string
    input_parameters = optional(string)
  }))

  default = {
    # The baseline watching itself.
    cloudtrail-enabled              = { identifier = "CLOUD_TRAIL_ENABLED" }
    cloudtrail-multi-region         = { identifier = "MULTI_REGION_CLOUD_TRAIL_ENABLED" }
    cloudtrail-validation           = { identifier = "CLOUD_TRAIL_LOG_FILE_VALIDATION_ENABLED" }
    cloudtrail-encrypted            = { identifier = "CLOUD_TRAIL_ENCRYPTION_ENABLED" }
    guardduty-enabled               = { identifier = "GUARDDUTY_ENABLED_CENTRALIZED" }
    securityhub-enabled             = { identifier = "SECURITYHUB_ENABLED" }
    account-in-organization         = { identifier = "ACCOUNT_PART_OF_ORGANIZATIONS" }
    s3-account-public-access-blocks = { identifier = "S3_ACCOUNT_LEVEL_PUBLIC_ACCESS_BLOCKS_PERIODIC" }

    # Identity. Humans arrive through roles; anything else here is a finding.
    root-mfa                = { identifier = "ROOT_ACCOUNT_MFA_ENABLED" }
    root-no-access-keys     = { identifier = "IAM_ROOT_ACCESS_KEY_CHECK" }
    iam-user-mfa            = { identifier = "IAM_USER_MFA_ENABLED" }
    iam-console-mfa         = { identifier = "MFA_ENABLED_FOR_IAM_CONSOLE_ACCESS" }
    iam-password-policy     = { identifier = "IAM_PASSWORD_POLICY" }
    iam-no-admin-policies   = { identifier = "IAM_POLICY_NO_STATEMENTS_WITH_ADMIN_ACCESS" }
    iam-no-full-access      = { identifier = "IAM_POLICY_NO_STATEMENTS_WITH_FULL_ACCESS" }
    iam-unused-credentials  = { identifier = "IAM_USER_UNUSED_CREDENTIALS_CHECK", input_parameters = "{\"maxCredentialUsageAge\":\"45\"}" }
    iam-access-keys-rotated = { identifier = "ACCESS_KEYS_ROTATED", input_parameters = "{\"maxAccessKeyAge\":\"90\"}" }

    # Encryption and keys.
    kms-rotation               = { identifier = "CMK_BACKING_KEY_ROTATION_ENABLED" }
    kms-not-scheduled-deletion = { identifier = "KMS_CMK_NOT_SCHEDULED_FOR_DELETION" }
    ebs-encryption-by-default  = { identifier = "EC2_EBS_ENCRYPTION_BY_DEFAULT" }
    ebs-volumes-encrypted      = { identifier = "ENCRYPTED_VOLUMES" }
    ebs-snapshots-not-public   = { identifier = "EBS_SNAPSHOT_PUBLIC_RESTORABLE_CHECK" }
    log-groups-encrypted       = { identifier = "CLOUDWATCH_LOG_GROUP_ENCRYPTED" }
    sns-encrypted              = { identifier = "SNS_ENCRYPTED_KMS" }
    secrets-rotation           = { identifier = "SECRETSMANAGER_ROTATION_ENABLED_CHECK" }
    secrets-using-cmk          = { identifier = "SECRETSMANAGER_USING_CMK" }

    # Storage.
    s3-no-public-read  = { identifier = "S3_BUCKET_PUBLIC_READ_PROHIBITED" }
    s3-no-public-write = { identifier = "S3_BUCKET_PUBLIC_WRITE_PROHIBITED" }
    s3-ssl-only        = { identifier = "S3_BUCKET_SSL_REQUESTS_ONLY" }

    # Network and compute.
    vpc-flow-logs            = { identifier = "VPC_FLOW_LOGS_ENABLED" }
    vpc-default-sg-closed    = { identifier = "VPC_DEFAULT_SECURITY_GROUP_CLOSED" }
    no-open-ssh              = { identifier = "INCOMING_SSH_DISABLED" }
    no-open-admin-ports      = { identifier = "RESTRICTED_INCOMING_TRAFFIC", input_parameters = "{\"blockedPort1\":\"3389\",\"blockedPort2\":\"5432\",\"blockedPort3\":\"6379\",\"blockedPort4\":\"9092\",\"blockedPort5\":\"27017\"}" }
    ec2-imdsv2               = { identifier = "EC2_IMDSV2_CHECK" }
    alb-drop-invalid-headers = { identifier = "ALB_HTTP_DROP_INVALID_HEADER_ENABLED" }
    elb-logging              = { identifier = "ELB_LOGGING_ENABLED" }

    # The data tier.
    rds-encrypted         = { identifier = "RDS_STORAGE_ENCRYPTED" }
    rds-not-public        = { identifier = "RDS_INSTANCE_PUBLIC_ACCESS_CHECK" }
    rds-snapshots-private = { identifier = "RDS_SNAPSHOTS_PUBLIC_PROHIBITED" }
    rds-logging           = { identifier = "RDS_LOGGING_ENABLED" }
    msk-tls               = { identifier = "MSK_IN_CLUSTER_NODE_REQUIRE_TLS" }

    # Containers. Two of these will report the placeholder nginx as
    # non-compliant until an app sets a user and a read-only root filesystem;
    # that is the finding doing its job.
    ecs-no-privileged = { identifier = "ECS_CONTAINERS_NONPRIVILEGED" }
    ecs-readonly-root = { identifier = "ECS_CONTAINERS_READONLY_ACCESS" }
    ecs-nonroot-user  = { identifier = "ECS_TASK_DEFINITION_NONROOT_USER" }
    ecs-logging       = { identifier = "ECS_TASK_DEFINITION_LOG_CONFIGURATION" }
  }
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
