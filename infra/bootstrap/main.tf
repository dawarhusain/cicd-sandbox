# Applied by hand with the local admin profile. State in S3 (own key; the apply roles can only write dev/* and prod/*).
terraform {
  required_version = ">= 1.10"

  backend "s3" {
    bucket       = "cicd-sandbox-tfstate-868054944287"
    key          = "bootstrap/terraform.tfstate"
    region       = "ap-south-1"
    use_lockfile = true
  }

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

# ---------- CodeBuild: per-env apply roles (the only writers) + read-only PlanProd ----------
locals {
  envs = toset(["dev", "prod"])
  arn  = "arn:aws:%s:${local.region}:${local.account}:%s"

  # Tag wall: existing resources must carry both tags; new ones must be created with them.
  tag_match = { for e in local.envs : e => {
    "aws:ResourceTag/team" = "data-team"
    "aws:ResourceTag/env"  = e
  } }
  tag_request = { for e in local.envs : e => {
    "aws:RequestTag/team" = "data-team"
    "aws:RequestTag/env"  = e
  } }
}

resource "aws_cloudwatch_log_group" "codebuild" {
  for_each          = toset(["apply-dev", "apply-prod", "plan-prod"])
  name              = "/aws/codebuild/cicd-sandbox-${each.key}"
  retention_in_days = 3
}

data "aws_iam_policy_document" "codebuild_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "apply" {
  for_each           = local.envs
  name               = "cicd-sandbox-apply-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.codebuild_trust.json
}

# Reads stay broad: Terraform refreshes everything before it writes, and many list calls cannot be scoped.
resource "aws_iam_role_policy_attachment" "apply_read" {
  for_each   = local.envs
  role       = aws_iam_role.apply[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "apply" {
  for_each = local.envs

  statement {
    sid       = "OwnBuildLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.codebuild["apply-${each.key}"].arn}:*"]
  }

  statement {
    sid       = "PipelineArtifactsRead"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.artifacts.arn}/*"]
  }

  statement {
    sid       = "OwnStateOnly"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${each.key}/*"]
  }

  statement {
    sid       = "OwnScriptsBucket"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::cicd-sandbox-${each.key}-scripts-${local.account}", "arn:aws:s3:::cicd-sandbox-${each.key}-scripts-${local.account}/*"]
  }

  statement {
    sid = "GlueChangeOnlyOurTagged"
    actions = [
      "glue:UpdateJob", "glue:DeleteJob", "glue:UpdateTrigger", "glue:DeleteTrigger",
      "glue:StartTrigger", "glue:StopTrigger", "glue:TagResource", "glue:UntagResource",
    ]
    resources = [format(local.arn, "glue", "job/*"), format(local.arn, "glue", "trigger/*")]
    dynamic "condition" {
      for_each = local.tag_match[each.key]
      content {
        test     = "StringEquals"
        variable = condition.key
        values   = [condition.value]
      }
    }
  }

  statement {
    sid = "GlueCreateOnlyWithOurTags"
    # No glue:TagResource here: with only RequestTag checked, it would let us stamp our tags onto another team's untagged job and then own it.
    actions   = ["glue:CreateJob", "glue:CreateTrigger"]
    resources = [format(local.arn, "glue", "job/*"), format(local.arn, "glue", "trigger/*")]
    dynamic "condition" {
      for_each = local.tag_request[each.key]
      content {
        test     = "StringEquals"
        variable = condition.key
        values   = [condition.value]
      }
    }
  }

  statement {
    sid = "LambdaChangeOnlyOurTagged"
    actions = [
      "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration", "lambda:PublishVersion",
      "lambda:DeleteFunction", "lambda:CreateAlias", "lambda:UpdateAlias", "lambda:DeleteAlias",
      "lambda:TagResource", "lambda:UntagResource", "lambda:AddPermission", "lambda:RemovePermission",
    ]
    resources = [format(local.arn, "lambda", "function:*")]
    dynamic "condition" {
      for_each = local.tag_match[each.key]
      content {
        test     = "StringEquals"
        variable = condition.key
        values   = [condition.value]
      }
    }
  }

  statement {
    sid = "LambdaCreateOnlyWithOurTags"
    # No lambda:TagResource here, same reason as Glue.
    actions   = ["lambda:CreateFunction"]
    resources = [format(local.arn, "lambda", "function:*")]
    dynamic "condition" {
      for_each = local.tag_request[each.key]
      content {
        test     = "StringEquals"
        variable = condition.key
        values   = [condition.value]
      }
    }
  }

  # New resources we create ourselves: scoped by name.
  statement {
    sid = "OwnServiceRolesByName"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy",
      "iam:TagRole", "iam:UntagRole", "iam:PutRolePolicy", "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy", "iam:ListInstanceProfilesForRole",
    ]
    resources = ["arn:aws:iam::${local.account}:role/${each.key}_*"]
  }

  statement {
    sid       = "AttachOnlyServicePolicies"
    actions   = ["iam:AttachRolePolicy"]
    resources = ["arn:aws:iam::${local.account}:role/${each.key}_*"]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values = [
        "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole",
        "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole",
      ]
    }
  }

  # Layers cannot be tagged: scope by name.
  statement {
    sid       = "OwnLambdaLayersByName"
    actions   = ["lambda:PublishLayerVersion", "lambda:DeleteLayerVersion", "lambda:GetLayerVersion"]
    resources = [format(local.arn, "lambda", "layer:${each.key}_*"), format(local.arn, "lambda", "layer:${each.key}_*:*")]
  }

  # EventBridge schedules for our Lambdas: scoped by name.
  statement {
    sid = "OwnScheduleRulesByName"
    actions = [
      "events:PutRule", "events:DeleteRule", "events:EnableRule", "events:DisableRule",
      "events:PutTargets", "events:RemoveTargets", "events:TagResource", "events:UntagResource",
    ]
    resources = [format(local.arn, "events", "rule/${each.key}_*")]
  }

  statement {
    sid       = "PassOwnRolesToGlueLambdaOnly"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${local.account}:role/${each.key}_*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["glue.amazonaws.com", "lambda.amazonaws.com"]
    }
  }

  statement {
    sid = "OwnLambdaLogGroupsByName"
    actions = [
      "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy",
      "logs:TagResource", "logs:UntagResource", "logs:TagLogGroup", "logs:UntagLogGroup",
    ]
    resources = [format(local.arn, "logs", "log-group:/aws/lambda/${each.key}_*")]
  }
}

resource "aws_iam_role_policy" "apply" {
  for_each = local.envs
  name     = "apply"
  role     = aws_iam_role.apply[each.key].id
  policy   = data.aws_iam_policy_document.apply[each.key].json
}

resource "aws_iam_role" "plan_prod" {
  name               = "cicd-sandbox-plan-prod"
  assume_role_policy = data.aws_iam_policy_document.codebuild_trust.json
}

resource "aws_iam_role_policy_attachment" "plan_prod_read" {
  role       = aws_iam_role.plan_prod.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_prod" {
  name = "plan"
  role = aws_iam_role.plan_prod.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.codebuild["plan-prod"].arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
        Resource = "${aws_s3_bucket.artifacts.arn}/*"
      },
    ]
  })
}

locals {
  codebuild_projects = {
    "apply-dev"  = { role = aws_iam_role.apply["dev"].arn, buildspec = "buildspec_apply.yml", env = "dev" }
    "apply-prod" = { role = aws_iam_role.apply["prod"].arn, buildspec = "buildspec_apply.yml", env = "prod" }
    "plan-prod"  = { role = aws_iam_role.plan_prod.arn, buildspec = "buildspec_plan.yml", env = "prod" }
  }
}

resource "aws_codebuild_project" "this" {
  for_each      = local.codebuild_projects
  name          = "cicd-sandbox-${each.key}"
  service_role  = each.value.role
  build_timeout = 20

  artifacts {
    type = "CODEPIPELINE"
  }

  source {
    type      = "CODEPIPELINE"
    buildspec = each.value.buildspec
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = "aws/codebuild/amazonlinux-x86_64-standard:5.0"
    type         = "LINUX_CONTAINER"

    environment_variable {
      name  = "TF_ENV"
      value = each.value.env
    }
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.codebuild[each.key].name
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
        Resource = [for p in aws_codebuild_project.this : p.arn]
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
        ProjectName = aws_codebuild_project.this["apply-dev"].name
      }
    }
  }

  stage {
    name = "PlanProd"
    action {
      name             = "PlanProd"
      category         = "Build"
      owner            = "AWS"
      provider         = "CodeBuild"
      version          = "1"
      namespace        = "PlanProd"
      input_artifacts  = ["src"]
      output_artifacts = ["plan"]
      configuration = {
        ProjectName = aws_codebuild_project.this["plan-prod"].name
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
      configuration = {
        CustomData         = "Prod plan: #{PlanProd.PLAN_SUMMARY} | Full plan: PlanProd build log (link below)."
        ExternalEntityLink = "https://${local.region}.console.aws.amazon.com/codesuite/codebuild/projects/cicd-sandbox-plan-prod/history?region=${local.region}"
      }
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
      input_artifacts = ["src", "plan"]
      configuration = {
        ProjectName   = aws_codebuild_project.this["apply-prod"].name
        PrimarySource = "src"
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
