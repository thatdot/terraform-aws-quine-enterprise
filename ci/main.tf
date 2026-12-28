terraform {
  required_version = ">= 1.7.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }

  backend "s3" {}
}

provider "aws" {
  region = "us-west-2"
}

variable "container_image" {
  type = string
}

variable "license_key_secret_arn" {
  type = string
}

# JVM options for the CI environment, supplied from a repository secret
variable "java_opts" {
  type      = string
  sensitive = true
}

module "quine_enterprise" {
  source = "../"

  project_name        = "thatdot-terraform-ci-qe"
  container_image     = var.container_image
  cluster_target_size = 3

  license_key_secret_arn = var.license_key_secret_arn
  java_opts              = var.java_opts

  # The CI runners have no fixed address range
  alb_ingress_cidr_blocks = ["0.0.0.0/0"]

  # CI has no domain or hosted zone to issue a certificate for
  enable_https = false
}

output "alb_url" {
  value = module.quine_enterprise.alb_url
}

output "ecs_cluster_name" {
  value = module.quine_enterprise.ecs_cluster_name
}

output "ecs_service_name" {
  value = module.quine_enterprise.ecs_service_name
}

output "ecs_task_definition_arn" {
  value = module.quine_enterprise.ecs_task_definition_arn
}

output "cluster_target_size" {
  value = module.quine_enterprise.cluster_target_size
}
