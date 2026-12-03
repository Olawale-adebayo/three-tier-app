locals {
  name = "${var.project}-${var.environment}"
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

# ---------- Tier boundaries: VPC with public / app / data subnets ----------
module "network" {
  source             = "./modules/network"
  name               = local.name
  vpc_cidr           = var.vpc_cidr
  azs                = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  single_nat_gateway = var.single_nat_gateway
  flow_log_role_arn  = module.iam.flow_logs_role_arn
  log_retention_days = var.log_retention_days
}

# ---------- Security groups: each tier only accepts traffic from the tier above ----------
module "security" {
  source = "./modules/security"
  name   = local.name
  vpc_id = module.network.vpc_id
}

# ---------- IAM: least-privilege roles for ECS, flow logs and CI ----------
module "iam" {
  source                      = "./modules/iam"
  name                        = local.name
  aws_region                  = var.aws_region
  account_id                  = data.aws_caller_identity.current.account_id
  db_secret_arn               = module.database.master_secret_arn
  ecr_repository_arns         = module.ecr.repository_arns
  github_repository           = var.github_repository
  create_github_oidc_provider = var.create_github_oidc_provider
}

# ---------- Container registry ----------
module "ecr" {
  source = "./modules/ecr"
  name   = local.name
}

# ---------- Data tier: RDS MySQL ----------
module "database" {
  source              = "./modules/database"
  name                = local.name
  subnet_ids          = module.network.db_subnet_ids
  security_group_id   = module.security.db_sg_id
  instance_class      = var.db_instance_class
  allocated_storage   = var.db_allocated_storage
  multi_az            = var.db_multi_az
  deletion_protection = var.db_deletion_protection
}

# ---------- Presentation edge: Application Load Balancer ----------
module "alb" {
  source            = "./modules/alb"
  name              = local.name
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  security_group_id = module.security.alb_sg_id
  certificate_arn   = var.certificate_arn
}

# ---------- Web + App tiers: ECS Fargate services ----------
module "ecs" {
  source                    = "./modules/ecs"
  name                      = local.name
  aws_region                = var.aws_region
  vpc_cidr                  = var.vpc_cidr
  app_subnet_ids            = module.network.app_subnet_ids
  frontend_sg_id            = module.security.frontend_sg_id
  backend_sg_id             = module.security.backend_sg_id
  execution_role_arn        = module.iam.ecs_execution_role_arn
  task_role_arn             = module.iam.ecs_task_role_arn
  frontend_image            = "${module.ecr.repository_urls["frontend"]}:${var.frontend_image_tag}"
  backend_image             = "${module.ecr.repository_urls["backend"]}:${var.backend_image_tag}"
  frontend_target_group_arn = module.alb.frontend_target_group_arn
  backend_target_group_arn  = module.alb.backend_target_group_arn
  frontend_desired_count    = var.frontend_desired_count
  backend_desired_count     = var.backend_desired_count
  backend_max_count         = var.backend_max_count
  db_host                   = module.database.address
  db_name                   = module.database.db_name
  db_secret_arn             = module.database.master_secret_arn
  log_retention_days        = var.log_retention_days

  depends_on = [module.alb]
}

# ---------- Observability: CloudWatch alarms, dashboard, SNS ----------
module "monitoring" {
  source                 = "./modules/monitoring"
  name                   = local.name
  aws_region             = var.aws_region
  alarm_email            = var.alarm_email
  alb_arn_suffix         = module.alb.alb_arn_suffix
  frontend_tg_arn_suffix = module.alb.frontend_tg_arn_suffix
  backend_tg_arn_suffix  = module.alb.backend_tg_arn_suffix
  cluster_name           = module.ecs.cluster_name
  frontend_service_name  = module.ecs.frontend_service_name
  backend_service_name   = module.ecs.backend_service_name
  backend_log_group_name = module.ecs.backend_log_group_name
  db_instance_id         = module.database.instance_id
}

# ---------- Edge protection: AWS WAF on the ALB ----------
module "waf" {
  source             = "./modules/waf"
  name               = local.name
  alb_arn            = module.alb.alb_arn
  log_retention_days = var.log_retention_days
}
