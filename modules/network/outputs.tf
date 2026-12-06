output "vpc_id" {
  description = "VPC id."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "VPC CIDR block."
  value       = aws_vpc.this.cidr_block
}

output "availability_zones" {
  description = "AZs the subnets are spread across."
  value       = local.azs
}

output "public_subnet_ids" {
  description = "Internet-facing subnets. Only the load balancer and the NAT gateways live here."
  value       = aws_subnet.public[*].id
}

output "app_subnet_ids" {
  description = "Private subnets for the ECS tasks and the bastion. Egress via NAT only."
  value       = aws_subnet.app[*].id
}

output "data_subnet_ids" {
  description = "Private subnets for RDS. No route to the internet in either direction."
  value       = aws_subnet.data[*].id
}

output "nat_public_ips" {
  description = "Elastic IPs the private tiers egress from. Useful for third-party allow-lists."
  value       = aws_eip.nat[*].public_ip
}

output "flow_log_group_name" {
  description = "CloudWatch log group receiving VPC flow logs."
  value       = try(aws_cloudwatch_log_group.flow[0].name, null)
}

output "nat_gateway_ids" {
  description = "NAT gateway ids, so data-processing charges can be alarmed per gateway."
  value       = aws_nat_gateway.this[*].id
}

output "interface_endpoint_ids" {
  description = "Interface VPC endpoints by short service name, empty when they are disabled."
  value       = { for k, ep in aws_vpc_endpoint.interface : k => ep.id }
}

output "interface_endpoint_security_group_id" {
  description = "Security group fronting the interface endpoints, or null when they are disabled."
  value       = try(one(aws_security_group.endpoints).id, null)
}
