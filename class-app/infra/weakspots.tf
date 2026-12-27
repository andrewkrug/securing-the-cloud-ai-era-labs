# The deliberate weak spots that live in the infrastructure, and their fixes. config.env switches each
# fix on (FIX_*). The starting version has every fix off. See ../WEAK-SPOTS.md for the attack on each.

# --- Weak spot: one shared role that can run commands on any server (fix: FIX_STEP_ROLES) ---
#
# Starting version: the app's role (app.tf) can call ssm:SendCommand on every instance in the account,
# including the NAT instance, which the ops team put under Systems Manager for maintenance.
# Fixed version: the app's own role can only assume one role per workflow step, and each step role can
# run commands only on instances tagged as practice servers.

locals {
  steps = {
    collect = { send = true, inventory = true }
    triage  = { send = true, inventory = false }
    patch   = { send = true, inventory = false }
    verify  = { send = true, inventory = false }
  }
  step_role_arns = var.fix_step_roles ? { for k, r in aws_iam_role.step : k => r.arn } : {}
  ssm_doc_arn    = "arn:${data.aws_partition.current.partition}:ssm:${var.region}::document/AWS-RunShellScript"
}

resource "aws_iam_role" "step" {
  for_each = var.fix_step_roles ? local.steps : {}
  name     = "${local.name}-step-${each.key}"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { AWS = aws_iam_role.app.arn }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "step" {
  for_each = var.fix_step_roles ? local.steps : {}
  name     = "step"
  role     = aws_iam_role.step[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [for st in concat(
      each.value.send ? [for st in [
        {
          Sid       = "RunCommandsOnPracticeServersOnly"
          Effect    = "Allow"
          Action    = "ssm:SendCommand"
          Resource  = "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${local.account_id}:instance/*"
          Condition = { StringEquals = { "ssm:resourceTag/${local.practice_tag}" = "true" } }
        },
        { Sid = "OnlyTheShellDocument", Effect = "Allow", Action = "ssm:SendCommand", Resource = local.ssm_doc_arn },
        { Sid = "ReadResults", Effect = "Allow", Action = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"], Resource = "*" },
      ] : jsonencode(st)] : [],
      each.value.inventory ? [jsonencode({
        Sid      = "Inventory"
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeSecurityGroups", "iam:GetInstanceProfile", "iam:ListAttachedRolePolicies", "iam:ListRolePolicies", "ssm:ListCommands", "cloudtrail:LookupEvents"]
        Resource = "*"
      })] : [],
    ) : jsondecode(st)]
  })
}

# --- Weak spot: one server has a more powerful role than it needs (fix: FIX_SERVER_ROLE) ---
#
# web-1 runs the customer dashboard, which reads run status from the app's table. Someone gave its role
# write access to the table, the model key and Run Command "to make operations easier". Anyone who can
# run a command on web-1 (the app can) gets all of that. It can't create users or touch billing.

resource "aws_iam_role" "web_server" {
  count = var.fix_server_role ? 0 : 1
  name  = "${local.name}-web-server"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "web_server_ssm" {
  count      = var.fix_server_role ? 0 : 1
  role       = aws_iam_role.web_server[0].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "web_server" {
  count = var.fix_server_role ? 0 : 1
  name  = "dashboard-ops"
  role  = aws_iam_role.web_server[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "DashboardData", Effect = "Allow", Action = ["dynamodb:*"], Resource = aws_dynamodb_table.runs.arn },
      { Sid = "Settings", Effect = "Allow", Action = ["ssm:GetParameter", "ssm:GetParameters"],
      Resource = "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${local.account_id}:parameter/${local.name}/*" },
      { Sid = "Operations", Effect = "Allow", Action = ["ssm:SendCommand", "ssm:GetCommandInvocation", "ec2:DescribeInstances"], Resource = "*" },
    ]
  })
}

resource "aws_iam_instance_profile" "web_server" {
  count = var.fix_server_role ? 0 : 1
  name  = "${local.name}-web-server"
  role  = aws_iam_role.web_server[0].name
}

# --- The NAT instance is under Systems Manager too (part of the scenario in both versions) ---

resource "aws_iam_role" "nat" {
  name = "${local.name}-nat"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "nat_ssm" {
  role       = aws_iam_role.nat.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "nat" {
  name = "${local.name}-nat"
  role = aws_iam_role.nat.name
}
