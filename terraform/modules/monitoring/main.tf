# CloudWatch observability for all three tiers:
#   - SNS topic (+ optional email) that receives every alarm
#   - Alarms: ALB 5xx, unhealthy targets, slow responses, ECS CPU/memory,
#             RDS CPU / storage / connections, backend error log lines
#   - Log metric filter that turns {"level":"error"} log lines into a metric
#   - A single dashboard covering web, app and data tiers

variable "name" { type = string }
variable "aws_region" { type = string }
variable "alarm_email" { type = string }
variable "alb_arn_suffix" { type = string }
variable "frontend_tg_arn_suffix" { type = string }
variable "backend_tg_arn_suffix" { type = string }
variable "cluster_name" { type = string }
variable "frontend_service_name" { type = string }
variable "backend_service_name" { type = string }
variable "backend_log_group_name" { type = string }
variable "db_instance_id" { type = string }

resource "aws_sns_topic" "alarms" {
  name = "${var.name}-alarms"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alarm_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

locals {
  actions = [aws_sns_topic.alarms.arn]
}

# ---------- Web edge (ALB) ----------
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${var.name}-alb-5xx"
  alarm_description   = "Backend targets returned more than 10 HTTP 5xx in 5 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  dimensions          = { LoadBalancer = var.alb_arn_suffix }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  for_each = {
    frontend = var.frontend_tg_arn_suffix
    backend  = var.backend_tg_arn_suffix
  }
  alarm_name          = "${var.name}-${each.key}-unhealthy-targets"
  alarm_description   = "At least one ${each.key} task is failing ALB health checks"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = each.value }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "latency" {
  alarm_name          = "${var.name}-api-latency-p95"
  alarm_description   = "p95 API response time above 1 second"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.backend_tg_arn_suffix }
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
}

# ---------- App tier (ECS) ----------
resource "aws_cloudwatch_metric_alarm" "ecs_cpu" {
  for_each = {
    frontend = var.frontend_service_name
    backend  = var.backend_service_name
  }
  alarm_name          = "${var.name}-${each.key}-cpu-high"
  namespace           = "AWS/ECS"
  metric_name         = "CPUUtilization"
  dimensions          = { ClusterName = var.cluster_name, ServiceName = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.actions
}

resource "aws_cloudwatch_metric_alarm" "ecs_memory" {
  for_each = {
    frontend = var.frontend_service_name
    backend  = var.backend_service_name
  }
  alarm_name          = "${var.name}-${each.key}-memory-high"
  namespace           = "AWS/ECS"
  metric_name         = "MemoryUtilization"
  dimensions          = { ClusterName = var.cluster_name, ServiceName = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 85
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.actions
}

# Application errors from structured logs
resource "aws_cloudwatch_log_metric_filter" "backend_errors" {
  name           = "${var.name}-backend-errors"
  log_group_name = var.backend_log_group_name
  pattern        = "{ $.level = \"error\" }"

  metric_transformation {
    name          = "BackendErrorCount"
    namespace     = "${var.name}/app"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "backend_errors" {
  alarm_name          = "${var.name}-backend-error-logs"
  alarm_description   = "Backend logged more than 5 errors in 5 minutes"
  namespace           = "${var.name}/app"
  metric_name         = "BackendErrorCount"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  depends_on          = [aws_cloudwatch_log_metric_filter.backend_errors]
}

# ---------- Data tier (RDS) ----------
resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name          = "${var.name}-rds-cpu-high"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = var.db_instance_id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.actions
}

resource "aws_cloudwatch_metric_alarm" "rds_storage" {
  alarm_name          = "${var.name}-rds-free-storage-low"
  alarm_description   = "Less than 2 GiB of free storage on RDS"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = var.db_instance_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 2147483648
  comparison_operator = "LessThanThreshold"
  alarm_actions       = local.actions
}

resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  alarm_name          = "${var.name}-rds-connections-high"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = { DBInstanceIdentifier = var.db_instance_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 50
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = local.actions
}

# ---------- Dashboard ----------
resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "${var.name}-overview"
  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 1
        properties = { markdown = "## ${var.name} · Web tier (ALB) → App tier (ECS) → Data tier (RDS)" }
      },
      {
        type = "metric", x = 0, y = 1, width = 8, height = 6
        properties = {
          title = "ALB requests & errors", region = var.aws_region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_4XX_Count", ".", "."],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 1, width = 8, height = 6
        properties = {
          title = "API latency (p50 / p95)", region = var.aws_region, period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.backend_tg_arn_suffix, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 1, width = 8, height = 6
        properties = {
          title = "Healthy targets", region = var.aws_region, stat = "Minimum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.frontend_tg_arn_suffix, { label = "frontend" }],
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.backend_tg_arn_suffix, { label = "backend" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 7, width = 8, height = 6
        properties = {
          title = "ECS CPU %", region = var.aws_region, stat = "Average", period = 60
          metrics = [
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.cluster_name, "ServiceName", var.frontend_service_name, { label = "frontend" }],
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.cluster_name, "ServiceName", var.backend_service_name, { label = "backend" }],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 7, width = 8, height = 6
        properties = {
          title = "ECS memory %", region = var.aws_region, stat = "Average", period = 60
          metrics = [
            ["AWS/ECS", "MemoryUtilization", "ClusterName", var.cluster_name, "ServiceName", var.frontend_service_name, { label = "frontend" }],
            ["AWS/ECS", "MemoryUtilization", "ClusterName", var.cluster_name, "ServiceName", var.backend_service_name, { label = "backend" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 7, width = 8, height = 6
        properties = {
          title   = "Backend error log lines", region = var.aws_region, stat = "Sum", period = 60
          metrics = [["${var.name}/app", "BackendErrorCount"]]
        }
      },
      {
        type = "metric", x = 0, y = 13, width = 8, height = 6
        properties = {
          title   = "RDS CPU %", region = var.aws_region, stat = "Average", period = 60
          metrics = [["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.db_instance_id]]
        }
      },
      {
        type = "metric", x = 8, y = 13, width = 8, height = 6
        properties = {
          title   = "RDS connections", region = var.aws_region, stat = "Maximum", period = 60
          metrics = [["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", var.db_instance_id]]
        }
      },
      {
        type = "log", x = 16, y = 13, width = 8, height = 6
        properties = {
          title = "Recent backend errors", region = var.aws_region, view = "table"
          query = "SOURCE '${var.backend_log_group_name}' | fields @timestamp, message, error, path | filter level = 'error' | sort @timestamp desc | limit 20"
        }
      },
    ]
  })
}

output "dashboard_name" { value = aws_cloudwatch_dashboard.this.dashboard_name }
output "sns_topic_arn" { value = aws_sns_topic.alarms.arn }
