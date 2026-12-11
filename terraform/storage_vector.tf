data "aws_caller_identity" "current" {}

resource "random_id" "suffix" {
  byte_length = 4
}

# S3 Bucket for Raw SEC Filings (Document Source for Bedrock KB)
resource "aws_s3_bucket" "raw_filings" {
  bucket        = "${var.project_name}-raw-filings-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "raw_filings" {
  bucket = aws_s3_bucket.raw_filings.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "raw_filings" {
  bucket = aws_s3_bucket.raw_filings.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "raw_filings" {
  bucket                  = aws_s3_bucket_versioning.raw_filings.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# OpenSearch Serverless Security Policies & Vector Collection

locals {
  aoss_collection_name = "${var.project_name}-vectors"
}

resource "aws_opensearchserverless_security_policy" "encryption" {
  name        = "${var.project_name}-enc"
  type        = "encryption"
  description = "Encryption policy for SEC filings vector collection"

  policy = jsonencode({
    Rules = [{
      ResourceType = "collection"
      Resource     = ["collection/${local.aoss_collection_name}"]
    }]
    AWSOwnedKey = true
  })
}

resource "aws_opensearchserverless_security_policy" "network" {
  name        = "${var.project_name}-net"
  type        = "network"
  description = "Network policy allowing Bedrock KB and Terraform index setup"

  policy = jsonencode([{
    Rules = [
      {
        ResourceType = "collection"
        Resource     = ["collection/${local.aoss_collection_name}"]
      },
      {
        ResourceType = "dashboard"
        Resource     = ["collection/${local.aoss_collection_name}"]
      }
    ]
    AllowFromPublic = true
  }])
}

resource "aws_opensearchserverless_access_policy" "data" {
  name        = "${var.project_name}-data"
  type        = "data"
  description = "Data access policy for OpenSearch Serverless collection and index"

  policy = jsonencode([{
    Rules = [
      {
        ResourceType = "collection"
        Resource     = ["collection/${local.aoss_collection_name}"]
        Permission = [
          "aoss:CreateCollectionItems",
          "aoss:DeleteCollectionItems",
          "aoss:UpdateCollectionItems",
          "aoss:DescribeCollectionItems"
        ]
      },
      {
        ResourceType = "index"
        Resource     = ["index/${local.aoss_collection_name}/*"]
        Permission = [
          "aoss:CreateIndex",
          "aoss:DeleteIndex",
          "aoss:UpdateIndex",
          "aoss:DescribeIndex",
          "aoss:ReadDocument",
          "aoss:WriteDocument"
        ]
      }
    ]
    Principal = [
      data.aws_caller_identity.current.arn,
      aws_iam_role.bedrock_kb.arn
    ]
  }])
}

resource "aws_opensearchserverless_collection" "vectors" {
  name             = local.aoss_collection_name
  type             = "VECTORSEARCH"
  standby_replicas = "DISABLED" # Cuts idle OCU cost by 50% for dev/portfolio builds

  depends_on = [
    aws_opensearchserverless_security_policy.encryption,
    aws_opensearchserverless_security_policy.network
  ]
}

# OpenSearch Vector Index (1024 dims for Titan Embed Text v2)
provider "opensearch" {
  url                   = aws_opensearchserverless_collection.vectors.collection_endpoint
  aws_region            = var.aws_region
  aws_signature_service = "aoss"
  sign_aws_requests     = true
  opensearch_version    = "2.0.0"
  healthcheck           = false
}

resource "opensearch_index" "sec_filings" {
  name                           = "bedrock-knowledge-base-default-index"
  number_of_shards               = "2"
  number_of_replicas             = "0"
  index_knn                      = true
  index_knn_algo_param_ef_search = "512"
  force_destroy                  = true

  mappings = jsonencode({
    properties = {
      "bedrock-knowledge-base-default-vector" = {
        type      = "knn_vector"
        dimension = 1024
        method = {
          name       = "hnsw"
          engine     = "faiss"
          space_type = "l2"
          parameters = {}
        }
      }
      "AMAZON_BEDROCK_TEXT_CHUNK" = {
        type = "text"
      }
      "AMAZON_BEDROCK_METADATA" = {
        type  = "text"
        index = false
      }
    }
  })

  lifecycle {
    # Bedrock adds metadata fields as it ingests documents into this index.
    ignore_changes = [mappings]
  }

  depends_on = [
    aws_opensearchserverless_collection.vectors,
    aws_opensearchserverless_access_policy.data
  ]
}
