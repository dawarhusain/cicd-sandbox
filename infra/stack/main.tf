# Everything one environment owns. envs/dev and envs/prod call this with their env name.
variable "env" {
  type = string
}

variable "repo_root" {
  type = string
}

data "aws_caller_identity" "me" {}

locals {
  jobs = {
    for f in fileset(var.repo_root, "jobs/*/job.yaml") :
    yamldecode(file("${var.repo_root}/${f}")).name => merge(
      yamldecode(file("${var.repo_root}/${f}")),
      { dir = "${var.repo_root}/${dirname(f)}" }
    )
  }
  fns = {
    for f in fileset(var.repo_root, "lambdas/*/fn.yaml") :
    yamldecode(file("${var.repo_root}/${f}")).name => merge(
      yamldecode(file("${var.repo_root}/${f}")),
      { dir = "${var.repo_root}/${dirname(f)}" }
    )
  }
}

resource "aws_s3_bucket" "scripts" {
  bucket        = "cicd-sandbox-${var.env}-scripts-${data.aws_caller_identity.me.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "scripts" {
  bucket                  = aws_s3_bucket.scripts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

module "glue_job" {
  source   = "../modules/glue_job"
  for_each = local.jobs

  env             = var.env
  name            = each.key
  script_file     = "${each.value.dir}/${each.value.script}"
  bucket          = aws_s3_bucket.scripts.id
  schedule        = each.value.schedule
  trigger_enabled = try(each.value.trigger_enabled, false)
  config_file     = try("${each.value.dir}/${each.value.config}", null)
  wheel_dirs      = [for w in try(each.value.wheels, []) : "${var.repo_root}/libs/${w}"]
  arguments       = try(each.value.arguments, {})
  type            = try(each.value.type, "pythonshell")
  workers         = try(each.value.workers, 2)
  connections     = try(each.value.connections, [])
}

module "lambda_fn" {
  source   = "../modules/lambda_fn"
  for_each = local.fns

  env     = var.env
  name    = each.key
  src_dir = each.value.dir
  handler = each.value.handler
  runtime = each.value.runtime
  memory  = try(each.value.memory, 128)
  timeout = try(each.value.timeout, 10)
}

output "glue_jobs" {
  value = { for k, m in module.glue_job : k => m.job_name }
}

output "lambdas" {
  value = { for k, m in module.lambda_fn : k => { name = m.function_name, live_version = m.live_version } }
}
