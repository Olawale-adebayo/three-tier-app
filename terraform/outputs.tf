output "app_url" {
  description = "Open this in a browser"
  value       = var.certificate_arn == "" ? "http://${module.alb.dns_name}" : "https://${module.alb.dns_name}"
}

output "ecr_frontend_url" {
  value = module.ecr.repository_urls["frontend"]
}

output "ecr_backend_url" {
  value = module.ecr.repository_urls["backend"]
}

output "ecs_cluster_name" {
  value = module.ecs.cluster_name
}

output "frontend_service_name" {
  value = module.ecs.frontend_service_name
}

output "backend_service_name" {
  value = module.ecs.backend_service_name
}

output "backend_log_group" {
  value = module.ecs.backend_log_group_name
}

output "frontend_log_group" {
  value = module.ecs.frontend_log_group_name
}

output "rds_endpoint" {
  value = module.database.address
}

output "db_secret_arn" {
  description = "Secrets Manager secret holding the RDS master credentials"
  value       = module.database.master_secret_arn
}

output "cloudwatch_dashboard_url" {
  value = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards/dashboard/${module.monitoring.dashboard_name}"
}

output "github_deploy_role_arn" {
  description = "Put this in the GitHub secret AWS_DEPLOY_ROLE_ARN"
  value       = module.iam.github_deploy_role_arn
}
output "waf_log_group" { value = module.waf.log_group_name }
