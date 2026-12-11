# SEC Tool Lambda (Docker Container Image from ECR)

resource "aws_lambda_function" "sec_tool" {
  function_name = "${var.project_name}-sec-tool"
  role          = aws_iam_role.sec_tool_lambda.arn
  package_type  = "Image"
  image_uri     = "${aws_ecr_repository.sec_tool.repository_url}:${var.sec_tool_image_tag}"
  architectures = [var.lambda_architecture]
  timeout       = 90   # Allows time to fetch SEC HTML, convert to PDF, and upload to S3
  memory_size   = 2048 # Chromium needs headroom while printing long filings

  ephemeral_storage {
    size = 2048 # Browser profile and rendered filing live under /tmp
  }

  environment {
    variables = {
      TARGET_BUCKET = aws_s3_bucket.raw_filings.id
    }
  }

  depends_on = [aws_cloudwatch_log_group.sec_tool]
}

# Ingestion Trigger Lambda (Lightweight Zip Deployment)

data "archive_file" "ingest_zip" {
  type        = "zip"
  source_file = "${path.module}/../src/edgar/lambdas/ingest_trigger/ingest_trigger.py"
  output_path = "${path.module}/.build/ingest_trigger.zip"
}

resource "aws_lambda_function" "ingest_trigger" {
  function_name    = "${var.project_name}-ingest-trigger"
  role             = aws_iam_role.ingest_lambda.arn
  filename         = data.archive_file.ingest_zip.output_path
  source_code_hash = data.archive_file.ingest_zip.output_base64sha256
  handler          = "ingest_trigger.lambda_handler"
  runtime          = "python3.12"
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      KNOWLEDGE_BASE_ID   = aws_bedrockagent_knowledge_base.sec_filings.id
      DATA_SOURCE_ID      = aws_bedrockagent_data_source.s3_filings.data_source_id
      RESEARCH_JOBS_TABLE = aws_dynamodb_table.research_jobs.name
    }
  }

  depends_on = [aws_cloudwatch_log_group.ingest_trigger]
}

# S3 Event Notification -> Ingestion Trigger Lambda
resource "aws_lambda_permission" "allow_s3_ingest" {
  statement_id  = "AllowS3InvokeIngest"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingest_trigger.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.raw_filings.arn
}

resource "aws_s3_bucket_notification" "raw_filings_trigger" {
  bucket = aws_s3_bucket.raw_filings.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.ingest_trigger.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "filings/"
    filter_suffix       = ".pdf"
  }

  depends_on = [aws_lambda_permission.allow_s3_ingest]
}

# Orchestrator Lambda (Docker Image + Response Streaming Function URL)

resource "aws_lambda_function" "orchestrator" {
  function_name = "${var.project_name}-orchestrator"
  role          = aws_iam_role.orchestrator_lambda.arn
  package_type  = "Image"
  image_uri     = "${aws_ecr_repository.orchestrator.repository_url}:${var.orchestrator_image_tag}"
  architectures = [var.lambda_architecture]
  timeout       = 170
  memory_size   = 512

  environment {
    variables = {
      AGENTCORE_RUNTIME_ARN      = awscc_bedrockagentcore_runtime.edgar_assistant.agent_runtime_arn
      AGENTCORE_SESSION_REVISION = "${var.agentcore_image_tag}-${aws_bedrock_guardrail_version.sec_guardrail_v1.version}"
      DATA_SOURCE_ID             = aws_bedrockagent_data_source.s3_filings.data_source_id
      KNOWLEDGE_BASE_ID          = aws_bedrockagent_knowledge_base.sec_filings.id
      RESEARCH_JOBS_TABLE        = aws_dynamodb_table.research_jobs.name
    }
  }

  depends_on = [aws_cloudwatch_log_group.orchestrator, aws_iam_role_policy.orchestrator_lambda_policy]
}

resource "aws_lambda_function_url" "orchestrator_stream" {
  function_name      = aws_lambda_function.orchestrator.function_name
  authorization_type = "AWS_IAM" # Locked down so only CloudFront OAC can invoke it
  invoke_mode        = "RESPONSE_STREAM"
}
