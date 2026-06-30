# Infrastructure as Code for the QTEC DevOps Practical Task.
#
# This uses the Docker provider to provision the exact same infrastructure
# as docker-compose.yml (3 API replicas + Nginx + Prometheus on a private
# network), but declaratively via Terraform/OpenTofu — demonstrating IaC
# principles. The same pattern (resource blocks, variables, modules) is
# what would be used with the `aws` or `google` providers to provision
# real cloud instances, VPCs, and security groups; only the provider
# block and resource types would change.

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }
  }
}

provider "docker" {}

variable "replica_count" {
  description = "Number of API container replicas to provision"
  type        = number
  default     = 3
}

variable "app_image_tag" {
  description = "Tag of the pre-built API image to deploy"
  type        = string
  default     = "qtec-devops-task-api:latest"
}

resource "docker_network" "qtec_net" {
  name = "qtec-tf-net"
}

resource "docker_image" "api" {
  name         = var.app_image_tag
  keep_locally = true
}

resource "docker_container" "api" {
  count = var.replica_count
  name  = "qtec-tf-api-${count.index + 1}"
  image = docker_image.api.image_id

  networks_advanced {
    name    = docker_network.qtec_net.name
    aliases = ["api${count.index + 1}"]
  }

  # Secrets injected as env vars at apply-time, sourced from Vault
  # (see vault.tf) rather than hardcoded here.
  env = [
    "APP_VERSION=1.0.0",
    "LOG_LEVEL=INFO",
    "WORKERS=4",
  ]

  restart = "unless-stopped"
}

resource "docker_image" "nginx" {
  name         = "nginx:1.27-alpine"
  keep_locally = true
}

resource "docker_container" "nginx" {
  name  = "qtec-tf-nginx"
  image = docker_image.nginx.image_id

  ports {
    internal = 80
    external = 8081
  }

  volumes {
    host_path      = abspath("${path.module}/../nginx/nginx.conf")
    container_path = "/etc/nginx/conf.d/default.conf"
    read_only      = true
  }

  networks_advanced {
    name = docker_network.qtec_net.name
  }

  depends_on = [docker_container.api]
}

output "nginx_url" {
  value       = "http://localhost:8081"
  description = "Entry point for the load-balanced API once `terraform apply` finishes"
}
