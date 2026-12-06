output "api_tests" {
  description = "The runner and what starts it."
  value = {
    project             = aws_codebuild_project.tests.name
    log_group           = aws_cloudwatch_log_group.codebuild.name
    report_group        = "${local.name}-api-tests"
    bundle              = "s3://${aws_s3_bucket.bundle.bucket}/${var.bundle_prefix}/"
    identities_secret   = aws_secretsmanager_secret.identities.name
    runs_on_deployments = var.run_on_deployment_events
    schedule            = var.schedule_expression
    alarm               = try(aws_cloudwatch_metric_alarm.failed[0].alarm_name, null)
  }
}

output "cloudflare_allowlist" {
  description = "Addresses the runner egresses from. A WAF rule that skips the managed challenge for them, or for the CI header in the identities secret, is what lets a run through."
  value       = try(data.terraform_remote_state.platform.outputs.nat_public_ips, [])
}

output "commands" {
  description = "Ready to paste."
  value = {
    run_everything = "aws codebuild start-build --region ${local.platform.region} --project-name ${aws_codebuild_project.tests.name}"
    run_one_app    = "aws codebuild start-build --region ${local.platform.region} --project-name ${aws_codebuild_project.tests.name} --environment-variables-override name=API_TEST_APPS,value=coupons,type=PLAINTEXT"
    last_runs      = "aws codebuild list-builds-for-project --region ${local.platform.region} --project-name ${aws_codebuild_project.tests.name} --max-items 5"
    # Every key is optional. Missing identities skip their folders; a missing
    # header means the run relies on the address allowlist instead.
    put_identities = "aws secretsmanager put-secret-value --region ${local.platform.region} --secret-id ${aws_secretsmanager_secret.identities.name} --secret-string '{\"QA_PHONE\":\"\",\"QA_PIN\":\"\",\"QA_FIREBASE_ID\":\"\",\"QA_EVENTS_EMAIL\":\"\",\"QA_EVENTS_PASSWORD\":\"\",\"CI_HEADER_NAME\":\"\",\"CI_HEADER_VALUE\":\"\"}'"
  }
}
