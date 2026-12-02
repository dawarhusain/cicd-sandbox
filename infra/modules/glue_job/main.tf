variable "env" {
  type = string
}

variable "name" {
  type = string
}

variable "script_file" {
  type = string
}

variable "bucket" {
  type = string
}

variable "schedule" {
  type = string
}

variable "trigger_enabled" {
  type    = bool
  default = false
}

# pythonshell (default) or glueetl (Spark).
variable "type" {
  type    = string
  default = "pythonshell"
}

variable "workers" {
  type    = number
  default = 2
}

# Glue connections attached by name (may be owned by another team).
variable "connections" {
  type    = list(string)
  default = []
}

# Where this job's files go in the env bucket. Default glue/<job name>.
variable "s3_prefix" {
  type = string
}

# Released, version-pinned wheels (full s3:// paths). Published once, never deleted by a job deploy.
variable "release_wheels" {
  type    = list(string)
  default = []
}

# Which Glue argument carries the wheels: extra-py-files (default for python shell) or additional-python-modules (pip install).
variable "wheel_arg" {
  type    = string
  default = null
}

variable "max_retries" {
  type    = number
  default = 0
}

variable "timeout_minutes" {
  type    = number
  default = 5
}

variable "config_file" {
  type    = string
  default = null
}

# Lib folders (each has pyproject.toml, src/, and dist/*.whl after scripts/build_wheels.sh).
variable "wheel_dirs" {
  type    = list(string)
  default = []
}

# Plain job arguments, passed to Glue as --KEY value.
variable "arguments" {
  type    = map(string)
  default = {}
}

locals {
  full_name = "${var.env}_${var.name}"
  spark     = var.type == "glueetl"
  wheel_arg = coalesce(var.wheel_arg, local.spark ? "additional-python-modules" : "extra-py-files")
  hash      = filemd5(var.script_file)
  key       = "${var.s3_prefix}/${local.hash}/${basename(var.script_file)}"

  config_hash = var.config_file == null ? null : filemd5(var.config_file)
  config_key  = var.config_file == null ? null : "${var.s3_prefix}/config/${local.config_hash}/${basename(var.config_file)}"

  # Hash the lib SOURCE (pyproject + src), not the built wheel: wheel bytes can differ per build.
  wheels = {
    for d in var.wheel_dirs : basename(d) => {
      hash = md5(join("", [for f in sort(concat(["pyproject.toml"], tolist(fileset(d, "src/**/*.py")))) : filemd5("${d}/${f}")]))
      file = "${d}/dist/${basename(d)}-${regex("version\\s*=\\s*\"([^\"]+)\"", file("${d}/pyproject.toml"))[0]}-py3-none-any.whl"
    }
  }
}

locals {
  # Every per-job file this job needs, keyed by role. Each goes to a content-hashed path.
  uploads = merge(
    { script = { key = local.key, file = var.script_file } },
    var.config_file == null ? {} : { config = { key = local.config_key, file = var.config_file } },
    { for k, w in local.wheels : "wheel_${k}" => { key = "${var.s3_prefix}/lib/${w.hash}/${basename(w.file)}", file = w.file } },
  )
}

# Upload only, never delete. Terraform tracks this upload step, not the S3 object, so a new hash
# replaces the step (new file uploaded) and the old file stays. A run or retry that started on the
# old paths always finds its files. Old files are cleaned up separately, never at deploy time.
# The object is tagged with the commit that produced it.
resource "terraform_data" "upload" {
  for_each         = local.uploads
  triggers_replace = [each.value.key]
  input            = each.value.key

  provisioner "local-exec" {
    command = "aws s3api put-object --bucket '${var.bucket}' --key '${each.value.key}' --body '${each.value.file}' --tagging \"commit=$${CODEBUILD_RESOLVED_SOURCE_VERSION:-unknown}\" >/dev/null"
  }
}

locals {
  all_wheels = concat(var.release_wheels, [for k, w in local.wheels : "s3://${var.bucket}/${local.uploads["wheel_${k}"].key}"])
}

# Old S3 object resources: forget them without deleting the files (they are still in use).
removed {
  from = aws_s3_object.script
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_object.config
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_object.wheel
  lifecycle {
    destroy = false
  }
}

resource "aws_iam_role" "job" {
  name = "${local.full_name}_glue"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "glue.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "glue_service" {
  role       = aws_iam_role.job.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}

resource "aws_iam_role_policy" "read_script" {
  name = "read_script"
  role = aws_iam_role.job.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = ["arn:aws:s3:::${var.bucket}/${var.s3_prefix}/*", "arn:aws:s3:::${var.bucket}/libs/*"]
      },
      {
        # Listing is needed to read a prefix (Spark input, bookmarks). Only under the job's own prefix.
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = "arn:aws:s3:::${var.bucket}"
        Condition = { StringLike = { "s3:prefix" = ["${var.s3_prefix}/*", "${var.s3_prefix}/"] } }
      },
    ]
  })
}

resource "aws_glue_job" "this" {
  # Paths are computed from the hashes (so the plan shows them); this makes Terraform finish every upload before it updates the job.
  depends_on = [terraform_data.upload]

  name        = local.full_name
  role_arn    = aws_iam_role.job.arn
  connections = var.connections

  # Python shell: fractional DPU. Spark: Glue 5.0, smallest workers.
  max_capacity      = local.spark ? null : 0.0625
  glue_version      = local.spark ? "5.0" : null
  worker_type       = local.spark ? "G.1X" : null
  number_of_workers = local.spark ? var.workers : null
  max_retries       = var.max_retries
  timeout           = var.timeout_minutes

  default_arguments = merge(
    { for k, v in var.arguments : "--${k}" => v },
    var.config_file == null ? {} : { "--config_path" = "s3://${var.bucket}/${local.config_key}" },
    length(local.all_wheels) == 0 ? {} : { "--${local.wheel_arg}" = join(",", local.all_wheels) },
  )

  command {
    name            = var.type
    python_version  = local.spark ? "3" : "3.9"
    script_location = "s3://${var.bucket}/${local.key}"
  }
}

resource "aws_glue_trigger" "schedule" {
  name     = "${local.full_name}_schedule"
  type     = "SCHEDULED"
  schedule = var.schedule
  enabled  = var.trigger_enabled

  actions {
    job_name = aws_glue_job.this.name
  }
}

output "job_name" {
  value = aws_glue_job.this.name
}
