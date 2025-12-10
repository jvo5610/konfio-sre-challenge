output "alb_arn_suffix" {
  value = local.alb_arn_suffix
}

output "target_group_arn_suffix" {
  value = local.target_group_arn_suffix
}

output "alarm_5xx_rate_arn" {
  value = try(aws_cloudwatch_metric_alarm.error_rate_5xx[0].arn, null)
}

output "alarm_latency_p95_arn" {
  value = try(aws_cloudwatch_metric_alarm.latency_p95[0].arn, null)
}

output "composite_alarm_arn" {
  value = try(aws_cloudwatch_composite_alarm.this[0].arn, null)
}

output "dashboard_name" {
  value = try(aws_cloudwatch_dashboard.this[0].dashboard_name, null)
}
