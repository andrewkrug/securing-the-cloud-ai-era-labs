# Server logs (SERVER_LOGS=true, Lab 2.3). Off in the starting version: the app's own log lines are in
# CloudWatch Logs, but what happens on the practice servers stays on the servers and is gone when a
# server is replaced. With the switch on, the CloudWatch agent on each server sends:
#   /<app>/servers/journal    the systemd journal (JSON: body.MESSAGE, body._SYSTEMD_UNIT, ...): sudo, new users,
#                             services starting and stopping
#   /<app>/servers/ssm-agent  the Systems Manager agent's own log (plain text): every Run Command and Session
#                             Manager session, with the command ID and the commands it ran
#   /<app>/servers/nginx      web-1's nginx access log, one JSON object per request, so Logs Insights finds the fields
# The agent is installed and configured by the servers' user data (servers.tf), so turning it on replaces them.

locals {
  server_log_groups = var.server_logs ? {
    journal   = "/${local.name}/servers/journal"
    ssm-agent = "/${local.name}/servers/ssm-agent"
    nginx     = "/${local.name}/servers/nginx"
  } : {}
}

resource "aws_cloudwatch_log_group" "servers" {
  for_each          = local.server_log_groups
  name              = each.value
  retention_in_days = 7
}

# Write to those two log groups only. Both server roles get it: web-1's role is a different one until
# FIX_SERVER_ROLE.
resource "aws_iam_role_policy" "server_logs" {
  for_each = var.server_logs ? merge(
    { server = aws_iam_role.server.id },
    var.fix_server_role ? {} : { web_server = aws_iam_role.web_server[0].id }
  ) : {}
  name = "server-logs"
  role = each.value
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "ShipServerLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
      Resource = flatten([for g in aws_cloudwatch_log_group.servers : [g.arn, "${g.arn}:log-stream:*"]])
    }]
  })
}

# The CloudWatch agent's settings for each server (written by the user data in servers.tf). Only logs,
# no metrics. Log streams are named after the server and its instance ID, e.g. web-1/i-0123456789abcdef0.
locals {
  cwagent_journal = {
    log_group_name  = "/${local.name}/servers/journal"
    log_stream_name = "{SERVER}/{instance_id}"
  }
  cwagent_ssm = {
    file_path       = "/var/log/amazon/ssm/amazon-ssm-agent.log"
    log_group_name  = "/${local.name}/servers/ssm-agent"
    log_stream_name = "{SERVER}/{instance_id}"
    # A command's settings span several lines; a new event starts with a timestamp.
    multi_line_start_pattern = "^\\d{4}-\\d{2}-\\d{2} \\d{2}:"
  }
  cwagent_nginx = {
    file_path       = "/var/log/nginx/access.json"
    log_group_name  = "/${local.name}/servers/nginx"
    log_stream_name = "{SERVER}/{instance_id}"
  }
  cwagent_config = {
    for k, s in local.servers : k => replace(s.role == "web" ? jsonencode({
      agent = { run_as_user = "root" }
      logs  = { logs_collected = { journald = { collect_list = [local.cwagent_journal] }, files = { collect_list = [local.cwagent_ssm, local.cwagent_nginx] } } }
      }) : jsonencode({
      agent = { run_as_user = "root" }
      logs  = { logs_collected = { journald = { collect_list = [local.cwagent_journal] }, files = { collect_list = [local.cwagent_ssm] } } }
    }), "{SERVER}", k)
  }
}
