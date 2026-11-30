# Applied once by hand with the local admin profile. Local state (gitignored).
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "github_owner" {
  type = string
}

variable "github_repo" {
  type    = string
  default = "cicd-sandbox"
}

# GitHub now puts immutable ids in the OIDC sub claim: repo:<owner>@<owner_id>/<repo>@<repo_id>:pull_request
variable "github_owner_id" {
  type    = string
  default = "45353943"
}

variable "github_repo_id" {
  type    = string
  default = "1478348574"
}

variable "budget_email" {
  type = string
}

provider "aws" {
  region = "ap-south-1"

  default_tags {
    tags = {
      project = "cicd-sandbox"
    }
  }
}

data "aws_caller_identity" "me" {}

locals {
  account   = data.aws_caller_identity.me.account_id
  region    = "ap-south-1"
  repo_full = "${var.github_owner}/${var.github_repo}"
  env_roles = [
    "arn:aws:iam::${local.account}:role/dev_*",
    "arn:aws:iam::${local.account}:role/prod_*",
  ]
}

# ---------- budget ----------
resource "aws_budgets_budget" "monthly" {
  name         = "cicd-sandbox-5usd"
  budget_type  = "COST"
  limit_amount = "5"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}

# ---------- buckets ----------
resource "aws_s3_bucket" "state" {
  bucket        = "cicd-sandbox-tfstate-${local.account}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket" "artifacts" {
  bucket        = "cicd-sandbox-artifacts-${local.account}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "all" {
  for_each                = { state = aws_s3_bucket.state.id, artifacts = aws_s3_bucket.artifacts.id }
  bucket                  = each.value
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- GitHub OIDC + read-only plan role (PR checks) ----------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "gh_plan" {
  name = "cicd-sandbox-gh-plan"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = [
            "repo:${local.repo_full}:pull_request",
            "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repo_id}:pull_request",
          ]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "gh_plan_ro" {
  role       = aws_iam_role.gh_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# ---------- CodeBuild: the only write role ----------
resource "aws_cloudwatch_log_group" "codebuild" {
  name              = "/aws/codebuild/cicd-sandbox-apply"
  retention_in_days = 3
}

resource "aws_iam_role" "codebuild" {
  name = "cicd-sandbox-codebuild-apply"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "codebuild.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "codebuild" {
  name = "apply"
  role = aws_iam_role.codebuild.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "OwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.codebuild.arn}:*"
      },
      {
        Sid      = "ProjectBuckets"
        Effect   = "Allow"
        Action   = "s3:*"
        Resource = ["arn:aws:s3:::cicd-sandbox-*", "arn:aws:s3:::cicd-sandbox-*/*"]
      },
      {
        Sid      = "ReadAll"
        Effect   = "Allow"
        Action   = ["s3:ListAllMyBuckets", "iam:GetPolicy", "iam:GetPolicyVersion"]
        Resource = "*"
      },
      {
        Sid      = "GlueLambdaLogs"
        Effect   = "Allow"
        Action   = ["glue:*", "lambda:*", "logs:*"]
        Resource = "*"
      },
      {
        Sid    = "EnvRolesOnly"
        Effect = "Allow"
        Action = [
          "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole",
          "iam:TagRole", "iam:UntagRole", "iam:ListRoleTags", "iam:UpdateAssumeRolePolicy",
          "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:ListAttachedRolePolicies",
          "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:GetRolePolicy", "iam:ListRolePolicies",
          "iam:ListInstanceProfilesForRole", "iam:PassRole",
        ]
        Resource = local.env_roles
      },
    ]
  })
}

resource "aws_codebuild_project" "apply" {
  name          = "cicd-sandbox-apply"
  service_role  = aws_iam_role.codebuild.arn
  build_timeout = 20

  artifacts {
    type = "CODEPIPELINE"
  }

  source {
    type      = "CODEPIPELINE"
    buildspec = "buildspec_apply.yml"
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = "aws/codebuild/amazonlinux-x86_64-standard:5.0"
    type         = "LINUX_CONTAINER"
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.codebuild.name
    }
  }
}

# ---------- GitHub connection (needs one click in the console to authorize) ----------
resource "aws_codestarconnections_connection" "github" {
  name          = "cicd-sandbox-github"
  provider_type = "GitHub"
}

# ---------- pipeline ----------
resource "aws_iam_role" "pipeline" {
  name = "cicd-sandbox-pipeline"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "codepipeline.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "pipeline" {
  name = "pipeline"
  role = aws_iam_role.pipeline.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:GetBucketVersioning", "s3:ListBucket"]
        Resource = [aws_s3_bucket.artifacts.arn, "${aws_s3_bucket.artifacts.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
        Resource = aws_codebuild_project.apply.arn
      },
      {
        Effect   = "Allow"
        Action   = ["codestar-connections:UseConnection", "codeconnections:UseConnection"]
        Resource = aws_codestarconnections_connection.github.arn
      },
    ]
  })
}

resource "aws_codepipeline" "main" {
  name          = "cicd-sandbox"
  pipeline_type = "V2"
  role_arn      = aws_iam_role.pipeline.arn

  artifact_store {
    location = aws_s3_bucket.artifacts.bucket
    type     = "S3"
  }

  stage {
    name = "Source"
    action {
      name             = "GitHub"
      category         = "Source"
      owner            = "AWS"
      provider         = "CodeStarSourceConnection"
      version          = "1"
      output_artifacts = ["src"]
      configuration = {
        ConnectionArn    = aws_codestarconnections_connection.github.arn
        FullRepositoryId = local.repo_full
        BranchName       = "main"
      }
    }
  }

  stage {
    name = "Dev"
    action {
      name            = "ApplyDev"
      category        = "Build"
      owner           = "AWS"
      provider        = "CodeBuild"
      version         = "1"
      input_artifacts = ["src"]
      configuration = {
        ProjectName          = aws_codebuild_project.apply.name
        EnvironmentVariables = jsonencode([{ name = "TF_ENV", value = "dev", type = "PLAINTEXT" }])
      }
    }
  }

  stage {
    name = "Approve"
    action {
      name     = "ApproveProd"
      category = "Approval"
      owner    = "AWS"
      provider = "Manual"
      version  = "1"
    }
  }

  stage {
    name = "Prod"
    action {
      name            = "ApplyProd"
      category        = "Build"
      owner           = "AWS"
      provider        = "CodeBuild"
      version         = "1"
      input_artifacts = ["src"]
      configuration = {
        ProjectName          = aws_codebuild_project.apply.name
        EnvironmentVariables = jsonencode([{ name = "TF_ENV", value = "prod", type = "PLAINTEXT" }])
      }
    }
  }
}

output "gh_plan_role_arn" {
  value = aws_iam_role.gh_plan.arn
}

output "connection_arn" {
  value = aws_codestarconnections_connection.github.arn
}
