terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  backend "s3" {
    bucket       = "cicd-sandbox-tfstate-868054944287"
    key          = "prod/terraform.tfstate"
    region       = "ap-south-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = "ap-south-1"

  default_tags {
    tags = {
      project = "cicd-sandbox"
      env     = "prod"
      team    = "data-team"
    }
  }
}

module "stack" {
  source    = "../../stack"
  env       = "prod"
  repo_root = "${path.root}/../../.."
}

output "glue_jobs" {
  value = module.stack.glue_jobs
}

output "lambdas" {
  value = module.stack.lambdas
}
