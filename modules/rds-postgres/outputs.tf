output "security_group_id" {
  description = "Shared database security group. The workload stack attaches ingress rules to it."
  value       = aws_security_group.this.id
}

output "port" {
  description = "Postgres port."
  value       = var.port
}

output "subnet_group_name" {
  description = "DB subnet group name."
  value       = aws_db_subnet_group.this.name
}

output "instances" {
  description = "Connection details per database key. Passwords stay in Secrets Manager."
  value = {
    for k, db in aws_db_instance.this : k => {
      identifier = db.identifier
      arn        = db.arn
      address    = db.address
      endpoint   = db.endpoint
      port       = db.port
      db_name    = db.db_name
      username   = db.username
      secret_arn = db.master_user_secret[0].secret_arn
    }
  }
}

output "secret_arns" {
  description = "Secrets Manager ARNs holding each master credential."
  value       = [for db in aws_db_instance.this : db.master_user_secret[0].secret_arn]
}
