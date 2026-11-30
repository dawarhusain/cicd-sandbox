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

locals {
  full_name = "${var.env}_${var.name}"
  hash      = filemd5(var.script_file)
  key       = "glue/${var.name}/${local.hash}/${basename(var.script_file)}"
}

# Content-hashed key: a script change gives a new key, so the plan shows both the new object and the job's script path change.
resource "aws_s3_object" "script" {
  bucket      = var.bucket
  key         = local.key
  source      = var.script_file
  source_hash = local.hash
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
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:GetObject"
      Resource = "arn:aws:s3:::${var.bucket}/glue/${var.name}/*"
    }]
  })
}

resource "aws_glue_job" "this" {
  name         = local.full_name
  role_arn     = aws_iam_role.job.arn
  max_capacity = 0.0625
  max_retries  = 0
  timeout      = 5

  command {
    name            = "pythonshell"
    python_version  = "3.9"
    script_location = "s3://${var.bucket}/${aws_s3_object.script.key}"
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
