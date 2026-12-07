# Bedrock Guardrail (Prompt Attack Protection & Financial Grounding)

resource "aws_bedrock_guardrail" "sec_guardrail" {
  name                      = "${var.project_name}-guardrail"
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
      threshold = 0.70
    }
    filters_config {
      type      = "RELEVANCE"
      threshold = 0.70
    }
  }
}

resource "aws_bedrock_guardrail_version" "sec_guardrail_v1" {
  guardrail_arn = aws_bedrock_guardrail.sec_guardrail.guardrail_arn
  description   = "Production guardrail release"
  skip_destroy  = true

  lifecycle {
    # Publish a new immutable version whenever the guardrail policy changes.
    replace_triggered_by = [aws_bedrock_guardrail.sec_guardrail]
  }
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
          max_tokens = 300 # Child chunk indexed for semantic search
        }
      }
    }
  }
}
