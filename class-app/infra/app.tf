# The app: one container on ECS Fargate in the private subnet, DynamoDB for state, logs in CloudWatch.
# Reach the web page and API through an SSM port-forwarding session (../tunnel.sh). No load balancer,
# no public address, no inbound rules.

resource "aws_ecr_repository" "app" {
  name                 = local.name
  force_delete         = true # so destroy.sh can remove it with images inside
  image_tag_mutability = "MUTABLE"
}

resource "aws_dynamodb_table" "runs" {
  name         = local.name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"
  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${local.name}/app"
  retention_in_days = 7
}

resource "aws_ecs_cluster" "main" {
  name = local.name
}

# The model key lives in SSM Parameter Store. deploy.sh writes it with the AWS CLI, so it never
# appears in OpenTofu's state. Only its name is known here.
locals {
  model_key_param = "/${local.name}/model-api-key"
}

# --- Roles ---

resource "aws_iam_role" "task_execution" {
  name = "${local.name}-task-execution"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "task_execution" {
  role       = aws_iam_role.task_execution.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# WEAK SPOT (on purpose, until FIX_STEP_ROLES): every workflow step shares this one role, and it can
# run commands on any server in the account, not only the practice servers. The fixed version gives
# each step its own role (weakspots.tf) and this role can only assume those.
resource "aws_iam_role" "app" {
  name = "${local.name}-app"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "app" {
  name = "app"
  role = aws_iam_role.app.id
  policy = jsonencode({
    Version = "2012-10-17"
    # Statements as JSON strings, so the two versions can have different shapes.
    Statement = [for st in concat(
      var.fix_step_roles ? [for st in [
        {
          # FIXED: the app only assumes one role per workflow step (weakspots.tf).
          Sid      = "StepRoles"
          Effect   = "Allow"
          Action   = "sts:AssumeRole"
          Resource = [for r in aws_iam_role.step : r.arn]
        },
        ] : jsonencode(st)] : [for st in [
        {
          Sid      = "RunCommandsAnywhere"
          Effect   = "Allow"
          Action   = ["ssm:SendCommand", "ssm:GetCommandInvocation", "ssm:ListCommandInvocations", "ssm:ListCommands", "ssm:DescribeInstanceInformation"]
          Resource = "*"
        },
        {
          Sid      = "Inventory"
          Effect   = "Allow"
          Action   = ["ec2:DescribeInstances", "ec2:DescribeSecurityGroups", "iam:GetInstanceProfile", "iam:ListAttachedRolePolicies", "iam:ListRolePolicies", "cloudtrail:LookupEvents"]
          Resource = "*"
        },
      ] : jsonencode(st)],
      [for st in [
        {
          Sid      = "State"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query", "dynamodb:Scan"]
          Resource = aws_dynamodb_table.runs.arn
        },
        {
          Sid    = "ModelKey"
          Effect = "Allow"
          Action = ["ssm:GetParameter"]
          Resource = [for p in [local.model_key_param, local.gateway_app_key] :
          "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${local.account_id}:parameter${p}"]
        },
        {
          # Class AI: the app signs a request with this role to get a one-hour key from the model router.
          Sid      = "ClassAiKey"
          Effect   = "Allow"
          Action   = ["execute-api:Invoke"]
          Resource = "arn:${data.aws_partition.current.partition}:execute-api:*:*:*/*/POST/aws/token"
        },
        {
          # ECS Exec, which also carries the port-forwarding tunnel to the web page.
          Sid      = "EcsExec"
          Effect   = "Allow"
          Action   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
          Resource = "*"
        },
      ] : jsonencode(st)],
    ) : jsondecode(st)]
  })
}

# --- The service ---

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "The app: no inbound rules; the tunnel arrives through Systems Manager"
  vpc_id      = aws_vpc.main.id
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_ecs_task_definition" "app" {
  count                    = var.image == "" ? 0 : 1
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.app.arn
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }
  container_definitions = jsonencode([{
    name         = "app"
    image        = var.image
    essential    = true
    portMappings = [{ containerPort = 8080, protocol = "tcp" }]
    environment = [for k, v in {
      APP_NAME       = var.app_name
      COMPANY_NAME   = var.company_name
      AWS_REGION     = var.region
      TABLE_NAME     = aws_dynamodb_table.runs.name
      PRACTICE_TAG   = local.practice_tag
      TARGET_RELEASE = var.target_release
      # With the gateway, the app has only its own gateway key; the gateway holds the real one.
      MODEL_KEY_SOURCE            = local.gateway_on ? "key" : var.model_key_source
      MODEL_BASE_URL              = local.app_model_base_url
      MODEL_NAME                  = var.model_name
      MODEL_KEY_PARAM             = local.app_model_key_param
      OTEL_EXPORTER_OTLP_ENDPOINT = "http://signals.${local.name}.local:4318"
      OTEL_SERVICE_NAME           = var.app_name
      MAX_MODEL_CALLS_PER_DAY     = tostring(var.max_model_calls_per_day)
      # The weak spots and their fixes (see WEAK-SPOTS.md).
      STEP_ROLE_ARNS           = jsonencode(local.step_role_arns)
      ENFORCE_APPROVAL_IN_CODE = tostring(var.fix_approval_in_code)
      GUARD_UNTRUSTED_INPUT    = tostring(var.fix_untrusted_input)
      AUTO_UNDO                = tostring(var.fix_auto_undo)
      MONITOR                  = tostring(var.fix_monitor)
      ATTACK_ADVISORIES        = var.attack_advisories
      ATTACK_REPLAY            = tostring(var.attack_replay)
      FAULT                    = var.fault
    } : { name = k, value = v }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.app.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "app"
      }
    }
    healthCheck = {
      command     = ["CMD-SHELL", "python -c \"import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3)\""]
      interval    = 15
      timeout     = 5
      retries     = 3
      startPeriod = 20
    }
  }])
}

resource "aws_ecs_service" "app" {
  count                  = var.image == "" ? 0 : 1
  name                   = local.name
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.app[0].arn
  desired_count          = 1
  launch_type            = "FARGATE"
  enable_execute_command = true
  wait_for_steady_state  = true
  # One task at a time: workflow runs live in the task, so two would race.
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  network_configuration {
    subnets          = [aws_subnet.private.id]
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }
  depends_on = [aws_route_table_association.private, aws_instance.nat, aws_iam_role_policy.app, aws_ecs_service.gateway]
}
