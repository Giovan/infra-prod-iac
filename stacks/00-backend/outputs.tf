output "bucket" {
  description = "State bucket name. Feed this into every backend config."
  value       = aws_s3_bucket.state.id
}

output "region" {
  description = "Region the state bucket lives in."
  value       = var.region
}

output "backend_config" {
  description = "Ready-to-paste partial backend configuration."
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.id}"
    region       = "${var.region}"
    encrypt      = true
    use_lockfile = true
    key          = "<stack>/<env>/terraform.tfstate"
  EOT
}
