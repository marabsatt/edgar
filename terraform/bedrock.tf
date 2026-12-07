# Bedrock Guardrail (Prompt Attack Protection & Financial Grounding)

resource "aws_bedrock_guardrail" "sec_gaurdrail" {
  name                      = "${var.project_name}-gaurdrail"
  blocked_input_messaging   = "I cannot process that request due to security or compliance policies."
  blocked_outputs_messaging = "I cannot provide that response because it is not grounded in verified SEC filing data or violates policy."
  description               = "Guardrail preventing prompt injection and enforcing factual grounding on SEC filings"

  content_policy_config {
    filters_config {
      input_strength  = "HIGH"
      output_strength = "NONE"
      type            = "PROMPT_ATTACK"
    }
  }

  topic_policy_config {
    topics_config {
      name       = "PersonalizedFinancialAdvice"
      definition = "Providing personalized stock buy, sell, or hold recommendations or portfolio allocation advice."
      examples   = ["Should I buy MSFT stock right now?", "Tell me which tech stock to invest in."]
      type       = "DENY"
    }
  }

  contextual_grounding_policy_config {
    filters_config {
      type      = "GROUNDING"
      threshold = 0.75
    }
    filters_config {
      type      = "RELEVANCE"
      threshold = 0.70
    }
  }
}

resource "aws_bedrock_guardrail_version" "sec_guardrail_v1" {
  guardrail_arn = aws_bedrock_guardrail.sec_guardrail.guardrail_arn
  description   = "v1 production guardrail"
}

# Bedrock Knowledge Base & S3 Data Source

resource "aws_bedrockagent_knowledge_base" "sec_filings" {
  name     = "${var.project_name}-kb"
  role_arn = aws_iam_role.bedrock_kb.arn

  knowledge_base_configuration {
    type = "VECTOR"
    vector_knowledge_base_configuration {
      embedding_model_arn = var.embedding_model_arn
    }
  }

  storage_configuration {
    type = "OPENSEARCH_SERVERLESS"
    opensearch_serverless_configuration {
      collection_arn    = aws_opensearchserverless_collection.vectors.arn
      vector_index_name = opensearch_index.sec_filings.name
      field_mapping {
        vector_field   = "bedrock-knowledge-base-default-vector"
        text_field     = "AMAZON_BEDROCK_TEXT_CHUNK"
        metadata_field = "AMAZON_BEDROCK_METADATA"
      }
    }
  }

  depends_on = [
    aws_iam_role_policy.bedrock_kb_access,
    opensearch_index.sec_filings
  ]
}

resource "aws_bedrockagent_data_source" "s3_filings" {
  knowledge_base_id = aws_bedrockagent_knowledge_base.sec_filings.id
  name              = "${var.project_name}-s3-source"

  data_source_configuration {
    type = "S3"
    s3_configuration {
      bucket_arn         = aws_s3_bucket.raw_filings.arn
      inclusion_prefixes = ["filings/"]
    }
  }

  vector_ingestion_configuration {
    chunking_configuration {
      chunking_strategy = "HIERARCHICAL"

      hierarchical_chunking_configuration {
        overlap_tokens = 60

        level_configuration {
          max_tokens = 1500 # Parent chunk returned to the Bedrock Agent
        }

        level_configuration {
          max_tokens = 300  # Child chunk indexed for semantic search
        }
      }
    }
  }

# 3. Bedrock Agent (Guardrails + Session Memory + KB + OpenAPI Action Group)

resource "aws_bedrockagent_agent" "edgar_assistant" {
  agent_name                  = "${var.project_name}-agent"
  agent_resource_role_arn     = aws_iam_role.bedrock_agent.arn
  foundation_model            = var.foundation_model_id
  idle_session_ttl_in_seconds = 1800
  prepare_agent               = true

  instruction = <<-EOT
    You are an institutional financial research assistant specializing in SEC Form 10-K filings.
    Always search your Knowledge Base first to answer questions about a company's business, risk factors, MD&A, or market risks.
    If the Knowledge Base does not contain filings for the requested company ticker, invoke the SecFilingActionGroup tool to fetch the latest Form 10-K from SEC EDGAR, summarize the extracted sections accurately, and cite the filing source.
    Never provide personalized buy, sell, or investment advice.
  EOT

  guardrail_configuration {
    guardrail_identifier = aws_bedrock_guardrail.sec_guardrail.guardrail_id
    guardrail_version    = aws_bedrock_guardrail_version.sec_guardrail_v1.version
  }

  memory_configuration {
    enabled_memory_types = ["SESSION_SUMMARY"]
    storage_days         = 30
  }

  depends_on = [aws_iam_role_policy.bedrock_agent_access]
}

resource "aws_bedrockagent_agent_knowledge_base_association" "sec_kb_assoc" {
  agent_id             = aws_bedrockagent_agent.edgar_assistant.id
  agent_version        = "DRAFT"
  description          = "Primary semantic vector store of ingested SEC 10-K filings"
  knowledge_base_id    = aws_bedrockagent_knowledge_base.sec_filings.id
  knowledge_base_state = "ENABLED"
}

resource "aws_bedrockagent_agent_action_group" "sec_tool_group" {
  agent_id                   = aws_bedrockagent_agent.edgar_assistant.id
  agent_version              = "DRAFT"
  action_group_name          = "SecFilingActionGroup"
  description                = "Fetches missing Form 10-K filings from SEC EDGAR and archives PDFs to S3"
  skip_resource_in_use_check = true

  action_group_executor {
    lambda = aws_lambda_function.sec_tool.arn
  }

  api_schema {
    payload = file("${path.module}/../src/edgar/schemas/openapi.json")
  }
}

resource "aws_bedrockagent_agent_alias" "prod" {
  agent_alias_name = "prod"
  agent_id         = aws_bedrockagent_agent.edgar_assistant.id
  description      = "Production alias for EDGAR financial research agent"

  depends_on = [
    aws_bedrockagent_agent_knowledge_base_association.sec_kb_assoc,
    aws_bedrockagent_agent_action_group.sec_tool_group
  ]
}