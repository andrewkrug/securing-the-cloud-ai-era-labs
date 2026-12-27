# Two small practice servers on an older Amazon Linux 2023 release, so real patches are waiting.
# No SSH key, no inbound rules: the app reaches them only through AWS Systems Manager Run Command.

data "aws_ami" "practice" {
  owners             = ["amazon"]
  include_deprecated = true # Amazon marks AL2023 images deprecated after 90 days. They still launch.
  filter {
    name   = "name"
    values = [var.server_ami_name]
  }
}

locals {
  servers = {
    web-1    = { role = "web", description = "Serves the customer dashboard (nginx)" }
    worker-1 = { role = "worker", description = "Runs the nightly scan jobs" }
  }
}

resource "aws_iam_role" "server" {
  name = "${local.name}-server"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "server_ssm" {
  role       = aws_iam_role.server.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "server" {
  name = "${local.name}-server"
  role = aws_iam_role.server.name
}

resource "aws_security_group" "server" {
  name        = "${local.name}-server"
  description = "Practice servers: no inbound, outbound for patches and Systems Manager"
  vpc_id      = aws_vpc.main.id
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "server" {
  for_each               = local.servers
  ami                    = data.aws_ami.practice.id
  instance_type          = var.server_instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.server.id]
  # WEAK SPOT (on purpose, until FIX_SERVER_ROLE): web-1 gets the over-powered role in weakspots.tf.
  iam_instance_profile = each.value.role == "web" && !var.fix_server_role ? aws_iam_instance_profile.web_server[0].name : aws_iam_instance_profile.server.name
  metadata_options {
    http_tokens = "required"
  }
  # The image locks dnf to its own release, so nothing here installs patches by accident.
  user_data                   = <<-EOF
    #!/bin/bash
    set -eux
    hostnamectl set-hostname ${each.key}
    %{if each.value.role == "web"~}
    dnf install -y nginx
    echo "<h1>${var.company_name} customer dashboard</h1>" > /usr/share/nginx/html/index.html
    systemctl enable --now nginx
    %{endif~}
  EOF
  user_data_replace_on_change = true
  tags = {
    Name                 = "${local.name}-${each.key}"
    (local.practice_tag) = "true"
    "${local.name}:role" = each.value.role
    "${local.name}:info" = each.value.description
  }
  depends_on = [aws_route_table_association.private, aws_instance.nat]
}

# AmazonSSMManagedInstanceCore allows ssm:GetParameter(s) on every parameter, so any managed server
# (and the NAT instance) could read the app's keys. Found by the weak spot 2 attack, after the web
# server's own role was already fixed. Part of FIX_SERVER_ROLE.
resource "aws_iam_role_policy" "no_app_secrets" {
  for_each = var.fix_server_role ? { server = aws_iam_role.server.id, nat = aws_iam_role.nat.id } : {}
  name     = "no-app-secrets"
  role     = each.value
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Deny"
      Action   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
      Resource = "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${local.account_id}:parameter/${local.name}/*"
    }]
  })
}
