provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project_name
      Managedby = "Terraform"
    }
  }
}

provider "awscc" {
  region = var.aws_region
}

# Required for CloudFront-scoped AWS WAFv2 Web ACLs
provider "aws" {
  alias  = "us-east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  }
}
