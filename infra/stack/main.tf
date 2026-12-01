# Everything one environment owns. envs/dev and envs/prod call this with their env name.
variable "env" {
  type = string
}

variable "repo_root" {
  type = string
}

data "aws_caller_identity" "me" {}

locals {
  # Each unit yaml has shared settings at the top and an optional envs.<env> block.
  # The env block wins; maps (arguments, env_vars) are merged key by key.
  raw_jobs = { for f in fileset(var.repo_root, "jobs/*/job.yaml") : dirname(f) => yamldecode(file("${var.repo_root}/${f}")) }
  raw_fns  = { for f in fileset(var.repo_root, "lambdas/*/fn.yaml") : dirname(f) => yamldecode(file("${var.repo_root}/${f}")) }

  jobs = {
    for d, y in local.raw_jobs : y.name => merge(
      y,
      try(y.envs[var.env], {}),
      { arguments = merge(try(y.arguments, {}), try(y.envs[var.env].arguments, {})) },
      { dir = "${var.repo_root}/${d}" }
    )
  }
  fns = {
    for d, y in local.raw_fns : y.name => merge(
      y,
      try(y.envs[var.env], {}),
      { env_vars = merge(try(y.env_vars, {}), try(y.envs[var.env].env_vars, {})) },
      { dir = "${var.repo_root}/${d}" }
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

# Released library wheels: every file in libs/<lib>/releases/ goes to libs/<lib>/<version>/<file>.
# One object per version, shared by all jobs. Removed only when its file is deleted from git (explicit PR).
locals {
  releases = {
    for f in fileset(var.repo_root, "libs/*/releases/*.whl") :
    "${split("/", f)[1]}==${split("-", basename(f))[1]}" => "${var.repo_root}/${f}"
  }
}

resource "aws_s3_object" "release" {
  for_each    = local.releases
  bucket      = aws_s3_bucket.scripts.id
  key         = "libs/${split("==", each.key)[0]}/${split("==", each.key)[1]}/${basename(each.value)}"
  source      = each.value
  source_hash = filemd5(each.value)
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
  s3_prefix       = try(each.value.s3_prefix, "glue/${each.key}")
  wheel_dirs      = [for w in try(each.value.wheels, []) : "${var.repo_root}/libs/${w}" if !strcontains(w, "==")]
  release_wheels  = [for w in try(each.value.wheels, []) : "s3://${aws_s3_bucket.scripts.id}/${aws_s3_object.release[w].key}" if strcontains(w, "==")]
  wheel_arg       = try(each.value.wheel_arg, null)
  max_retries     = try(each.value.max_retries, 0)
  timeout_minutes = try(each.value.timeout_minutes, 5)
  arguments       = try(each.value.arguments, {})
  type            = try(each.value.type, "pythonshell")
  workers         = try(each.value.workers, 2)
  connections     = try(each.value.connections, [])
}

# One Lambda layer per lib that any fn.yaml lists under layers:. Layout inside the zip: python/<pkg>/...
locals {
  layer_libs = toset(flatten([for f in local.fns : try(f.layers, [])]))
  layer_src  = { for l in local.layer_libs : l => "${var.repo_root}/libs/${l}/src" }
  # Hash of the lib source, not the zip, so rebuilding never shows a fake change.
  layer_hash = { for l, d in local.layer_src : l => base64sha256(join("", [for f in sort(tolist(fileset(d, "**/*.py"))) : filesha256("${d}/${f}")])) }
}

data "archive_file" "layer" {
  for_each    = local.layer_src
  type        = "zip"
  output_path = "${path.root}/.build/layer_${each.key}.zip"

  dynamic "source" {
    for_each = fileset(each.value, "**/*.py")
    content {
      content  = file("${each.value}/${source.value}")
      filename = "python/${source.value}"
    }
  }
}

resource "aws_lambda_layer_version" "lib" {
  for_each            = local.layer_src
  layer_name          = "${var.env}_${each.key}"
  filename            = data.archive_file.layer[each.key].output_path
  source_code_hash    = local.layer_hash[each.key]
  compatible_runtimes = ["python3.13"]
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

  env_vars         = try(each.value.env_vars, {})
  layer_arns       = [for l in try(each.value.layers, []) : aws_lambda_layer_version.lib[l].arn]
  schedule         = try(each.value.schedule, null)
  schedule_enabled = try(each.value.schedule_enabled, false)
}

output "glue_jobs" {
  value = { for k, m in module.glue_job : k => m.job_name }
}

output "lambdas" {
  value = { for k, m in module.lambda_fn : k => { name = m.function_name, live_version = m.live_version } }
}
