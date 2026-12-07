resource "aws_ecr_repository" "sec_tool" {
  name                 = "${var.project_name}-sec-tool"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_repository" "orchestrator" {
  name                 = "${var.project_name}-orchestrator"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_repository" "agentcore" {
  name = "${var.project_name}-agentcore"

  image_scanning_configuration {
    scan_on_push = true
  }

  force_delete = true
}

# Keep ECR storage clean by retaining only the latest 3 images
resource "aws_ecr_lifecycle_policy" "cleanup" {
  for_each   = { sec_tool = aws_ecr_repository.sec_tool.name, orchestrator = aws_ecr_repository.orchestrator.name, agentcore = aws_ecr_repository.agentcore.name }
  repository = each.value

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep last 3 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 3
      }
      action = { type = "expire" }
    }]
  })
}
