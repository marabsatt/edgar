variable "project_name" {
  description = "Prefix for all provisioned AWS resources"
  type        = string
  default     = "edgar-sec-rag"
}

variable "aws_region" {
  description = "Primary AWS region for Bedrock, Lambda, and OpenSearch Serverless"
  type        = string
  default     = "us-east-1"
}
variable "foundation_model_id" {
  description = "Bedrock model or inference profile ID used by the AgentCore runtime"
  type        = string
  default     = "us.amazon.nova-pro-v1:0"
}
variable "embedding_model_arn" {
  description = "Bedrock embedding model ARN for the Knowledge Base"
  type        = string
  default     = "arn:aws:bedrock:us-east-1::foundation-model/amazon.titan-embed-text-v2:0"
}
variable "lambda_architecture" {
  description = "CPU architecture matching Docker build (x86_64 or arm64)"
  type        = string
  default     = "x86_64"
}

variable "sec_tool_image_tag" {
  description = "Published ECR image tag for the SEC Tool Lambda"
  type        = string
  default     = "sec-layout-nozygote-20261207"
}

variable "orchestrator_image_tag" {
  description = "Published ECR image tag for the Orchestrator Lambda"
  type        = string
  default     = "orchestrator-session-rotation-20261207"
}

variable "agentcore_image_tag" {
  description = "Published ARM64 ECR image tag for the AgentCore Runtime"
  type        = string
  default     = "agentcore-focused-retrieval-20261207"
}
