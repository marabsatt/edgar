variable "project_name" {
  description = "Prefix for all provisioned AWS resources"
  type        = string
  default     = "edgar-se-rag"
}

variable "aws_region" {
  description = "Primary AWS region for Bedrock, Lambda, and OpenSearch Serverless"
  type        = string
  default     = "us-east-1"
}
variable "foundation_model_id" {
  description = "Bedrock foundation model ARN/ID used by the Bedrock Agent"
  type        = string
  default     = "amazon.nova-pro-v1:0"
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