output "region" {
  value = var.region
}

output "cluster" {
  value = aws_ecs_cluster.main.name
}

output "service" {
  value = local.name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "model_key_param" {
  value = local.model_key_param
}

output "servers" {
  value = { for k, s in aws_instance.server : k => s.id }
}

output "image" {
  value = var.image
}

output "cpu_architecture" {
  value = var.cpu_architecture
}

output "model_path" {
  value = var.model_path
}
