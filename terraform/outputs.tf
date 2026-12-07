output "cloudfront_endpoint" {
  description = "Public HTTPS endpoint for the EDGAR Research Assistant (protected by WAF)"
  value       = "https://${aws_cloudfront_distribution.edge.domain_name}"
}

output "raw_filings_bucket" {
  description = "S3 bucket storing raw SEC 10-K PDFs"
  value       = aws_s3_bucket.raw_filings.id
}

output "agentcore_runtime_arn" {
  description = "ARN of the EDGAR AgentCore Runtime"
  value       = awscc_bedrockagentcore_runtime.edgar_assistant.agent_runtime_arn
}

output "knowledge_base_id" {
  description = "Bedrock Knowledge Base ID"
  value       = aws_bedrockagent_knowledge_base.sec_filings.id
}
