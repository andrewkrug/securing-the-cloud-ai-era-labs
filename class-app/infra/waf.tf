# MODEL_PATH=waf: a private (internal) Application Load Balancer in front of the gateway, with AWS WAF
# and its AI Security rules (with Amazon Bedrock Guardrails for the prompt attack checks). The app's model calls pass through WAF before they reach agentgateway.
#
# WAF is one layer, not the answer. It inspects only the first 8 KB of a request body behind a load
# balancer (that limit can't be raised for load balancers), and it misses attacks that read like normal
# advice. The approval check in code and the narrow patch command have to stop the rest.

data "aws_availability_zones" "second" {
  state = "available"
}

# A load balancer needs subnets in two Availability Zones. Nothing else runs in this one.
resource "aws_subnet" "private_b" {
  count             = local.waf_on ? 1 : 0
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.42.2.0/24"
  availability_zone = data.aws_availability_zones.second.names[1]
  tags              = { Name = "${local.name}-private-b" }
}

resource "aws_route_table_association" "private_b" {
  count          = local.waf_on ? 1 : 0
  subnet_id      = aws_subnet.private_b[0].id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "alb" {
  count       = local.waf_on ? 1 : 0
  name        = "${local.name}-alb"
  description = "Private load balancer in front of the gateway: HTTP from the app only"
  vpc_id      = aws_vpc.main.id
  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }
  egress {
    from_port   = 4000
    to_port     = 4000
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.main.cidr_block]
  }
}

resource "aws_lb" "gateway" {
  count              = local.waf_on ? 1 : 0
  name               = "${local.name}-gw"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb[0].id]
  subnets            = [aws_subnet.private.id, aws_subnet.private_b[0].id]
  idle_timeout       = 120 # model answers can take a while
}

resource "aws_lb_target_group" "gateway" {
  count       = local.waf_on ? 1 : 0
  name        = "${local.name}-gw"
  port        = 4000
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id
  health_check {
    path                = "/"
    matcher             = "200-499" # agentgateway answers 404 on /, which still means it is up
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
  deregistration_delay = 5
}

resource "aws_lb_listener" "gateway" {
  count             = local.waf_on ? 1 : 0
  load_balancer_arn = aws_lb.gateway[0].arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.gateway[0].arn
  }
}

# WAF calls Amazon Bedrock Guardrails for the prompt attack checks, with this role. (The rule group's own
# checks run either way; without Guardrails it only recognises the AI traffic, it doesn't judge it.)
resource "aws_iam_role" "waf_guardrails" {
  count = local.waf_on ? 1 : 0
  name  = "${local.name}-waf-guardrails"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Principal = { Service = "wafv2.amazonaws.com" }, Action = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id, "aws:RequestedRegion" = var.region }
        ArnLike      = { "aws:SourceArn" = "arn:aws:wafv2:${var.region}:${data.aws_caller_identity.current.account_id}:regional/webacl/${local.name}-model-path/*" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "waf_guardrails" {
  count = local.waf_on ? 1 : 0
  name  = "guardrails"
  role  = aws_iam_role.waf_guardrails[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    # WAF calls InvokeGuardrailChecks, not ApplyGuardrail: with only ApplyGuardrail every check fails
    # (label guardrails:call_failed, access_denied) and every request is let through.
    Statement = [{ Effect = "Allow", Action = ["bedrock:InvokeGuardrailChecks"], Resource = "*" }]
  })
}

# The web ACL itself is made by ../bin/waf.sh with the AWS CLI, right after this apply: this version of
# the AWS provider can't set the AI Security rule group's required Guardrails setting yet (it drops the
# field even from rule_json). destroy.sh removes it before the load balancer goes.

output "waf_target" {
  value = local.waf_on ? { alb_arn = aws_lb.gateway[0].arn, guardrails_role_arn = aws_iam_role.waf_guardrails[0].arn, name = "${local.name}-model-path" } : null
}
