data "aws_ecr_image" "agentcore" {
  repository_name = aws_ecr_repository.agentcore.name
  image_tag       = var.agentcore_image_tag
}

resource "awscc_bedrockagentcore_runtime" "edgar_assistant" {
  agent_runtime_name     = replace("${var.project_name}-agent", "-", "_")
  description            = "EDGAR SEC filing research agent"
  role_arn               = aws_iam_role.bedrock_agent.arn
  protocol_configuration = "HTTP"

  agent_runtime_artifact = {
    container_configuration = {
      container_uri = "${aws_ecr_repository.agentcore.repository_url}:${data.aws_ecr_image.agentcore.image_tag}"
    }
  }

  network_configuration = {
    network_mode = "PUBLIC"
  }

  lifecycle_configuration = {
    idle_runtime_session_timeout = 1800
  }

  environment_variables = {
    FOUNDATION_MODEL_ID   = var.foundation_model_id
    KNOWLEDGE_BASE_ID     = aws_bedrockagent_knowledge_base.sec_filings.id
    GUARDRAIL_ID          = aws_bedrock_guardrail.sec_guardrail.guardrail_id
    GUARDRAIL_VERSION     = aws_bedrock_guardrail_version.sec_guardrail_v1.version
    SEC_TOOL_FUNCTION_ARN = aws_lambda_function.sec_tool.arn
  }

  depends_on = [aws_iam_role_policy.bedrock_agent_access]
}
