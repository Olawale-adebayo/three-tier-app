variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Short project name used as a prefix for every resource"
  type        = string
  default     = "tta"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "dev"
}

# ---------- Network ----------
variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of availability zones (2 minimum for ALB and RDS)"
  type        = number
  default     = 2
}

variable "single_nat_gateway" {
  description = "true = one NAT gateway (cheaper, dev). false = one per AZ (HA, prod)"
  type        = bool
  default     = true
}

# ---------- Containers ----------
variable "frontend_image_tag" {
  type    = string
  default = "latest"
}

variable "backend_image_tag" {
  type    = string
  default = "latest"
}

variable "frontend_desired_count" {
  type    = number
  default = 2
}

variable "backend_desired_count" {
  type    = number
  default = 2
}

variable "backend_max_count" {
  description = "Upper bound for backend auto scaling"
  type        = number
  default     = 6
}

# ---------- Database ----------
variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_allocated_storage" {
  type    = number
  default = 20
}

variable "db_multi_az" {
  type    = bool
  default = false
}

variable "db_deletion_protection" {
  description = "Set true in prod so the database cannot be destroyed by accident"
  type        = bool
  default     = false
}

# ---------- Edge ----------
variable "certificate_arn" {
  description = "Optional ACM certificate ARN. When set, the ALB serves HTTPS and redirects HTTP."
  type        = string
  default     = ""
}

# ---------- Monitoring ----------
variable "alarm_email" {
  description = "Email address that receives CloudWatch alarm notifications (confirm the SNS email)"
  type        = string
  default     = ""
}

variable "log_retention_days" {
  type    = number
  default = 14
}

# ---------- CI/CD ----------
variable "github_repository" {
  description = "owner/repo allowed to deploy via GitHub Actions OIDC. Leave empty to skip."
  type        = string
  default     = ""
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC provider (only once per AWS account)"
  type        = bool
  default     = false
}
