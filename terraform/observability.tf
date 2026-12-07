# S3 Bucket for Bedrock Model Invocation Audit Logs
resource "aws_s3_bucket" "bedrock_logs" {
  bucket        = "${var.project_name}-bedrock-logs-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "bedrock_logs" {
  bucket                  = aws_s3_bucket.bedrock_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "bedrock_logs" {
  bucket = aws_s3_bucket.bedrock_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowBedrockLogging"
      Effect    = "Allow"
      Principal = { Service = "bedrock.amazonaws.com" }
      Action    = "s3:PutObject"
      Resource  = "${aws_s3_bucket.bedrock_logs.arn}/bedrock-traces/AWSLogs/${data.aws_caller_identity.current.account_id}/BedrockModelInvocationLogs/*"
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
        }
      }
    }]
  })
}

# CloudWatch Log Groups & Bedrock Model Invocation Logging

resource "aws_cloudwatch_log_group" "bedrock_invocations" {
  name              = "/aws/bedrock/${var.project_name}/model-invocations"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "sec_tool" {
  name              = "/aws/lambda/${var.project_name}-sec-tool"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "orchestrator" {
  name              = "/aws/lambda/${var.project_name}-orchestrator"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "ingest_trigger" {
  name              = "/aws/lambda/${var.project_name}-ingest-trigger"
  retention_in_days = 14
}

resource "aws_bedrock_model_invocation_logging_configuration" "main" {
  logging_config {
    embedding_data_delivery_enabled = false
    image_data_delivery_enabled     = false
    text_data_delivery_enabled      = true

    s3_config {
      bucket_name = aws_s3_bucket.bedrock_logs.id
      key_prefix  = "bedrock-traces/"
    }

    cloudwatch_config {
      log_group_name = aws_cloudwatch_log_group.bedrock_invocations.name
      role_arn       = aws_iam_role.bedrock_logging.arn
    }
  }

  depends_on = [
    aws_s3_bucket_policy.bedrock_logs,
    aws_iam_role_policy.bedrock_logging_cw,
  ]
}
