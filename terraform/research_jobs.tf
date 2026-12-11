resource "aws_dynamodb_table" "research_jobs" {
  name         = "${var.project_name}-research-jobs"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "jobId"

  attribute {
    name = "jobId"
    type = "S"
  }

  attribute {
    name = "filingKey"
    type = "S"
  }

  global_secondary_index {
    name            = "filingKey-index"
    hash_key        = "filingKey"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "expiresAt"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}
