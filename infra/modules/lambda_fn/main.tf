variable "env" {
  type = string
}

variable "name" {
  type = string
}

variable "src_dir" {
  type = string
}

variable "handler" {
  type = string
}

variable "runtime" {
  type = string
}

variable "memory" {
  type    = number
  default = 128
}

variable "timeout" {
  type    = number
  default = 10
}

locals {
  full_name = "${var.env}_${var.name}"
  py_files  = sort(fileset(var.src_dir, "*.py"))
  # Hash of the source files themselves, not the zip: zip bytes can change with file timestamps on every checkout.
  code_hash = base64sha256(join("", [for f in local.py_files : filesha256("${var.src_dir}/${f}")]))
}

data "archive_file" "zip" {
  type        = "zip"
  output_path = "${path.root}/.build/${local.full_name}.zip"

  dynamic "source" {
    for_each = local.py_files
    content {
      content  = file("${var.src_dir}/${source.value}")
      filename = source.value
    }
  }
}

resource "aws_iam_role" "fn" {
  name = "${local.full_name}_lambda"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "basic" {
  role       = aws_iam_role.fn.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Managed here so destroy removes it (otherwise Lambda creates it on first run and it outlives Terraform).
resource "aws_cloudwatch_log_group" "fn" {
  name              = "/aws/lambda/${local.full_name}"
  retention_in_days = 1
}

resource "aws_lambda_function" "this" {
  function_name    = local.full_name
  role             = aws_iam_role.fn.arn
  handler          = var.handler
  runtime          = var.runtime
  memory_size      = var.memory
  timeout          = var.timeout
  filename         = data.archive_file.zip.output_path
  source_code_hash = local.code_hash
  publish          = true

  depends_on = [aws_cloudwatch_log_group.fn, aws_iam_role_policy_attachment.basic]
}

resource "aws_lambda_alias" "live" {
  name             = "live"
  function_name    = aws_lambda_function.this.function_name
  function_version = aws_lambda_function.this.version
}

output "function_name" {
  value = aws_lambda_function.this.function_name
}

output "live_version" {
  value = aws_lambda_alias.live.function_version
}
