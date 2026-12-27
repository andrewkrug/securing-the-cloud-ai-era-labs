# Signals: one small Fargate task with an OpenTelemetry collector and Grafana, Tempo (traces), Loki (logs)
# and Prometheus (metrics) behind it, all in the open source grafana/otel-lgtm image.
#
# The app and the gateway send OTLP to signals.<app>.local. You look at it through the tunnel:
#   ./tunnel.sh grafana    then http://localhost:3000
#
# Data lives in the task: a restart starts empty. That is fine for a class, not for production.
# CloudWatch Logs still keeps the app's log lines for 7 days, and CloudTrail keeps the AWS calls.

resource "aws_service_discovery_private_dns_namespace" "main" {
  name = "${local.name}.local"
  vpc  = aws_vpc.main.id
}

resource "aws_service_discovery_service" "signals" {
  name = "signals"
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

resource "aws_security_group" "signals" {
  name        = "${local.name}-signals"
  description = "Signals: OTLP from the app and the gateway only; Grafana through the tunnel"
  vpc_id      = aws_vpc.main.id
  ingress {
    description     = "OTLP gRPC and HTTP"
    from_port       = 4317
    to_port         = 4318
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id, aws_security_group.gateway.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_iam_role" "signals" {
  name = "${local.name}-signals"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "signals" {
  name = "ecs-exec"
  role = aws_iam_role.signals.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "EcsExecForTheTunnel"
      Effect   = "Allow"
      Action   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
      Resource = "*"
    }]
  })
}

resource "aws_cloudwatch_log_group" "signals" {
  name              = "/${local.name}/signals"
  retention_in_days = 3
}

resource "aws_ecs_task_definition" "signals" {
  count                    = var.image == "" ? 0 : 1
  family                   = "${local.name}-signals"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 2048
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.signals.arn
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }
  container_definitions = jsonencode([
    {
      name         = "lgtm"
      image        = var.signals_image
      essential    = true
      portMappings = [for p in [3000, 4317, 4318] : { containerPort = p, protocol = "tcp" }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.signals.name
          awslogs-region        = var.region
          awslogs-stream-prefix = "lgtm"
        }
      }
    },
    {
      # Adds the Patchwright dashboard once Grafana is up, then exits.
      name        = "grafana-setup"
      image       = var.image
      essential   = false
      command     = ["python", "-m", "classapp.grafana_setup"]
      environment = [{ name = "APP_NAME", value = var.app_name }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.signals.name
          awslogs-region        = var.region
          awslogs-stream-prefix = "setup"
        }
      }
    },
  ])
}

resource "aws_ecs_service" "signals" {
  count                  = var.image == "" ? 0 : 1
  name                   = "${local.name}-signals"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.signals[0].arn
  desired_count          = 1
  launch_type            = "FARGATE"
  enable_execute_command = true
  # Not waiting for steady state: the image is about 1 GB, and the app works without it.
  wait_for_steady_state              = false
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  network_configuration {
    subnets          = [aws_subnet.private.id]
    security_groups  = [aws_security_group.signals.id]
    assign_public_ip = false
  }
  service_registries {
    registry_arn = aws_service_discovery_service.signals.arn
  }
  depends_on = [aws_route_table_association.private, aws_instance.nat, aws_iam_role_policy.signals]
}
