locals {
  cfg = yamldecode(file(var.config_path))

  name_prefix = "${local.cfg.service.name}-${local.cfg.service.environment}"

  tags = merge(
    {
      Service     = local.cfg.service.name
      Environment = local.cfg.service.environment
      ManagedBy   = "terraform"
    },
    try(local.cfg.service.tags, {})
  )

  # Defaults
  period_seconds = try(local.cfg.alarms.period_seconds, 60)

  actions_alarm = try(local.cfg.actions.alarm_actions, [])
  actions_ok    = try(local.cfg.actions.ok_actions, [])

  err = merge(
    {
      enabled             = true
      threshold_percent   = 1
      evaluation_periods  = 5
      datapoints_to_alarm = 3
      treat_missing_data  = "notBreaching"
    },
    try(local.cfg.alarms.error_rate_5xx, {})
  )

  lat = merge(
    {
      enabled             = true
      threshold_ms        = 1500
      evaluation_periods  = 5
      datapoints_to_alarm = 3
      treat_missing_data  = "notBreaching"
      require_target_group = true
    },
    try(local.cfg.alarms.latency_p95, {})
  )

  dash = merge(
    { create = true, name = null },
    try(local.cfg.dashboard, {})
  )

  comp = merge(
    { create = true, name = null },
    try(local.cfg.composite_alarm, {})
  )

  # Direct YAML values (optional)
  alb_suffix_yaml = try(local.cfg.alb.arn_suffix, null)
  tg_suffix_yaml  = try(local.cfg.alb.target_group_arn_suffix, null)

  # Remote state config (optional)
  rs_enabled = try(local.cfg.remote_state.enabled, false)
  rs_bucket  = try(local.cfg.remote_state.s3.bucket, null)
  rs_key     = try(local.cfg.remote_state.s3.key, null)
  rs_region  = try(local.cfg.remote_state.s3.region, null)
  rs_role    = try(local.cfg.remote_state.s3.role_arn, null)

  rs_out_lb = try(local.cfg.remote_state.outputs.lb_arn_suffix, "lb_arn_suffix")
  rs_out_tg = try(local.cfg.remote_state.outputs.tg_arn_suffix, "tg_arn_suffix")
}

data "terraform_remote_state" "alb" {
  count   = local.rs_enabled ? 1 : 0
  backend = "s3"

  config = merge(
    {
      bucket = local.rs_bucket
      key    = local.rs_key
      region = local.rs_region
    },
    local.rs_role != null ? { role_arn = local.rs_role } : {}
  )
}

locals {
  alb_arn_suffix = coalesce(
    local.alb_suffix_yaml,
    try(data.terraform_remote_state.alb[0].outputs[local.rs_out_lb], null),
    null
  )

  target_group_arn_suffix = coalesce(
    local.tg_suffix_yaml,
    try(data.terraform_remote_state.alb[0].outputs[local.rs_out_tg], null),
    null
  )

  # CW namespaces/metrics (ALB only)
  ns = "AWS/ApplicationELB"

  # Dimensions
  dim_lb = {
    LoadBalancer = local.alb_arn_suffix
  }

  dim_tg = local.target_group_arn_suffix != null ? {
    LoadBalancer = local.alb_arn_suffix
    TargetGroup  = local.target_group_arn_suffix
  } : null
}

# Alarm: 5xx RATE
resource "aws_cloudwatch_metric_alarm" "error_rate_5xx" {
  count = local.err.enabled ? 1 : 0

  alarm_name        = "${local.name_prefix}-5xx-rate-high"
  alarm_description = "ALB 5xx rate (%) por encima de umbral"

  comparison_operator = "GreaterThanThreshold"
  threshold           = local.err.threshold_percent

  evaluation_periods  = local.err.evaluation_periods
  datapoints_to_alarm = local.err.datapoints_to_alarm
  treat_missing_data  = local.err.treat_missing_data

  alarm_actions = local.actions_alarm
  ok_actions    = local.actions_ok

  metric_query {
    id = "m_req"
    metric {
      namespace   = local.ns
      metric_name = "RequestCount"
      period      = local.period_seconds
      stat        = "Sum"
      dimensions  = local.dim_lb
    }
    return_data = false
  }

  metric_query {
    id = "m_5xx_elb"
    metric {
      namespace   = local.ns
      metric_name = "HTTPCode_ELB_5XX_Count"
      period      = local.period_seconds
      stat        = "Sum"
      dimensions  = local.dim_lb
    }
    return_data = false
  }

  dynamic "metric_query" {
    for_each = local.dim_tg != null ? [1] : []
    content {
      id = "m_5xx_tg"
      metric {
        namespace   = local.ns
        metric_name = "HTTPCode_Target_5XX_Count"
        period      = local.period_seconds
        stat        = "Sum"
        dimensions  = local.dim_tg
      }
      return_data = false
    }
  }

  metric_query {
    id = "e_rate"
    expression = local.dim_tg != null
      ? "IF(m_req>0, 100*(FILL(m_5xx_elb,0)+FILL(m_5xx_tg,0))/m_req, 0)"
      : "IF(m_req>0, 100*(FILL(m_5xx_elb,0))/m_req, 0)"
    label       = "5xx rate (%)"
    return_data = true
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = local.alb_arn_suffix != null && local.alb_arn_suffix != ""
      error_message = "Falta alb.arn_suffix en YAML o remote_state.outputs.lb_arn_suffix."
    }
  }
}

# Alarm: Latency p95
resource "aws_cloudwatch_metric_alarm" "latency_p95" {
  count = local.lat.enabled ? 1 : 0

  alarm_name        = "${local.name_prefix}-latency-p95-high"
  alarm_description = "ALB TargetResponseTime p95 (ms) por encima de umbral"

  comparison_operator = "GreaterThanThreshold"
  threshold           = local.lat.threshold_ms

  evaluation_periods  = local.lat.evaluation_periods
  datapoints_to_alarm = local.lat.datapoints_to_alarm
  treat_missing_data  = local.lat.treat_missing_data

  alarm_actions = local.actions_alarm
  ok_actions    = local.actions_ok

  metric_query {
    id = "m_lat_p95_s"
    metric {
      namespace           = local.ns
      metric_name         = "TargetResponseTime"
      period              = local.period_seconds
      extended_statistic  = "p95"
      dimensions          = local.dim_tg != null ? local.dim_tg : local.dim_lb
    }
    return_data = false
  }

  metric_query {
    id          = "e_lat_ms"
    expression  = "m_lat_p95_s*1000"
    label       = "latency p95 (ms)"
    return_data = true
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = local.alb_arn_suffix != null && local.alb_arn_suffix != ""
      error_message = "Falta alb.arn_suffix en YAML o remote_state."
    }
    precondition {
      condition = (
        local.lat.require_target_group == false
        || (local.target_group_arn_suffix != null && local.target_group_arn_suffix != "")
      )
      error_message = "latency_p95 requiere target_group_arn_suffix (o setear require_target_group=false en YAML)."
    }
  }
}

resource "aws_cloudwatch_composite_alarm" "this" {
  count = local.comp.create ? 1 : 0

  alarm_name        = coalesce(local.comp.name, "${local.name_prefix}-degradation")
  alarm_description = "Degradación del ALB (agrupa 5xx rate + latency p95)"

  alarm_rule = trimspace(join(" OR ", compact([
    local.err.enabled ? "ALARM(${aws_cloudwatch_metric_alarm.error_rate_5xx[0].alarm_name})" : null,
    local.lat.enabled ? "ALARM(${aws_cloudwatch_metric_alarm.latency_p95[0].alarm_name})" : null
  ])))

  alarm_actions = local.actions_alarm
  ok_actions    = local.actions_ok

  tags = local.tags

  lifecycle {
    precondition {
      condition     = local.err.enabled || local.lat.enabled
      error_message = "Composite alarm requiere al menos una alarma habilitada."
    }
  }
}

# Dashboard
resource "aws_cloudwatch_dashboard" "this" {
  count = local.dash.create ? 1 : 0

  dashboard_name = coalesce(local.dash.name, "${local.name_prefix}-alb")

  dashboard_body = jsonencode({
    widgets = compact([
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "RequestCount (Sum)"
          region = null
          metrics = [
            [ local.ns, "RequestCount", "LoadBalancer", local.alb_arn_suffix, { "stat": "Sum", "period": local.period_seconds } ]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "5XX (ELB + Target)"
          metrics = compact([
            [ local.ns, "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.alb_arn_suffix, { "stat": "Sum", "period": local.period_seconds } ],
            local.dim_tg != null ? [ local.ns, "HTTPCode_Target_5XX_Count", "LoadBalancer", local.alb_arn_suffix, "TargetGroup", local.target_group_arn_suffix, { "stat": "Sum", "period": local.period_seconds } ] : null
          ])
        }
      },
      local.lat.enabled ? {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 24
        height = 6
        properties = {
          title = "Latency p95 (ms)"
          metrics = [
            [
              {
                expression = "m1*1000"
                label      = "p95 ms"
                id         = "e1"
              }
            ],
            [
              local.ns, "TargetResponseTime",
              "LoadBalancer", local.alb_arn_suffix,
              "TargetGroup", local.target_group_arn_suffix,
              { "id": "m1", "stat": "p95", "period": local.period_seconds }
            ]
          ]
        }
      } : null
    ])
  })

  lifecycle {
    precondition {
      condition     = local.alb_arn_suffix != null && local.alb_arn_suffix != ""
      error_message = "Dashboard requiere alb_arn_suffix."
    }
  }
}
