# The model gateway (agentgateway, open source) between the app and the model. MODEL_PATH in config.env:
#
#   direct   the app calls the model itself, with the real key (the Day 1 weak spot)
#   gateway  app -> agentgateway -> model. The app has only its own gateway key, limited to the allowed
#            models and a token budget. The gateway holds the real key.
#   waf      app -> private load balancer with AWS WAF -> agentgateway -> model (waf.tf)
#
# The app finds the gateway at gateway.<app>.local:4000 (or the load balancer, with waf). Switching is a
# setting, not a code change.

locals {
  gateway_on          = var.model_path != "direct"
  waf_on              = var.model_path == "waf"
  gateway_app_key     = "/${local.name}/gateway-app-key"
  gateway_url         = "http://gateway.${local.name}.local:4000/v1"
  app_model_base_url  = local.waf_on ? "http://${aws_lb.gateway[0].dns_name}/v1" : (local.gateway_on ? local.gateway_url : var.model_base_url)
  app_model_key_param = local.gateway_on ? local.gateway_app_key : local.model_key_param
}

resource "aws_security_group" "gateway" {
  name        = "${local.name}-gateway"
  description = "Model gateway: port 4000 from the app (and the load balancer) only"
  vpc_id      = aws_vpc.main.id
  ingress {
    description = "LLM API from the app (and, with waf, from the load balancer)"
    from_port   = 4000
    to_port     = 4000
    protocol    = "tcp"
    # One inline list: a separate aws_security_group_rule next to inline rules gets removed on the next apply.
    security_groups = concat([aws_security_group.app.id], local.waf_on ? [aws_security_group.alb[0].id] : [])
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_service_discovery_service" "gateway" {
  name = "gateway"
  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.main.id
    dns_records {
      type = "A"
      ttl  = 10
    }
    routing_policy = "MULTIVALUE"
  }
  force_destroy = true
}

# The gateway's own role: it reads the real model key (or gets a class AI key) and the hash source of
# the app's gateway key. Nothing else.
resource "aws_iam_role" "gateway" {
  name = "${local.name}-gateway"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "gateway" {
  name = "gateway"
  role = aws_iam_role.gateway.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Keys"
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [for p in [local.model_key_param, local.gateway_app_key] :
        "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${local.account_id}:parameter${p}"]
      },
      {
        Sid      = "ClassAiKey"
        Effect   = "Allow"
        Action   = ["execute-api:Invoke"]
        Resource = "arn:${data.aws_partition.current.partition}:execute-api:*:*:*/*/POST/aws/token"
      },
      {
        Sid      = "EcsExec"
        Effect   = "Allow"
        Action   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "gateway" {
  name              = "/${local.name}/gateway"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "gateway" {
  count                    = local.gateway_on && var.image != "" ? 1 : 0
  family                   = "${local.name}-gateway"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.gateway.arn
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }
  volume {
    name = "gw"
  }
  container_definitions = jsonencode([
    {
      # Writes agentgateway's config and the real model key file, and renews the key.
      name        = "helper"
      image       = var.image
      essential   = true
      command     = ["python", "-m", "classapp.gateway_helper"]
      user        = "0" # writes into the shared volume
      mountPoints = [{ sourceVolume = "gw", containerPath = "/gw" }]
      environment = [for k, v in {
        APP_NAME               = var.app_name
        AWS_REGION             = var.region
        UPSTREAM_BASE_URL      = var.model_base_url
        UPSTREAM_KEY_SOURCE    = var.model_key_source
        UPSTREAM_KEY_PARAM     = local.model_key_param
        GATEWAY_APP_KEY_PARAM  = local.gateway_app_key
        GATEWAY_ALLOWED_MODELS = var.gateway_allowed_models == "" ? var.model_name : var.gateway_allowed_models
        GATEWAY_TOKEN_BUDGET   = tostring(var.gateway_token_budget)
        GATEWAY_BUDGET_WINDOW  = "24h"
        GATEWAY_OTLP_HOST      = "signals.${local.name}.local:4317"
      } : { name = k, value = v }]
      healthCheck = {
        command     = ["CMD-SHELL", "test -s /gw/config.yaml && test -s /gw/upstream-key"]
        interval    = 5
        timeout     = 3
        retries     = 10
        startPeriod = 5
      }
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.gateway.name
          awslogs-region        = var.region
          awslogs-stream-prefix = "helper"
        }
      }
    },
    {
      name         = "agentgateway"
      image        = var.gateway_image
      essential    = true
      command      = ["-f", "/gw/config.yaml"]
      portMappings = [{ containerPort = 4000, protocol = "tcp" }]
      mountPoints  = [{ sourceVolume = "gw", containerPath = "/gw" }]
      dependsOn    = [{ containerName = "helper", condition = "HEALTHY" }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.gateway.name
          awslogs-region        = var.region
          awslogs-stream-prefix = "agentgateway"
        }
      }
    },
  ])
}

resource "aws_ecs_service" "gateway" {
  count                              = local.gateway_on && var.image != "" ? 1 : 0
  name                               = "${local.name}-gateway"
  cluster                            = aws_ecs_cluster.main.id
  task_definition                    = aws_ecs_task_definition.gateway[0].arn
  desired_count                      = 1
  launch_type                        = "FARGATE"
  enable_execute_command             = true
  wait_for_steady_state              = true
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  network_configuration {
    subnets          = [aws_subnet.private.id]
    security_groups  = [aws_security_group.gateway.id]
    assign_public_ip = false
  }
  service_registries {
    registry_arn = aws_service_discovery_service.gateway.arn
  }
  dynamic "load_balancer" {
    for_each = local.waf_on ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.gateway[0].arn
      container_name   = "agentgateway"
      container_port   = 4000
    }
  }
  depends_on = [aws_route_table_association.private, aws_instance.nat, aws_iam_role_policy.gateway, aws_lb_listener.gateway]
}
