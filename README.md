# edgar

## Deploy the AgentCore migration

The CloudFront `POST /invoke` route still accepts a JSON `prompt`, optional
`sessionId`, and optional `endSession`. It streams plain text and returns the
session ID in `X-Session-Id`. AgentCore Runtime keeps recent turns within the
active session. Ending the session clears that context.

From the repository root, bootstrap ECR, publish the AgentCore and orchestrator
images, and plan the deployment. The SEC tool image also needs to exist at the
tag configured in Terraform.

```sh
terraform -chdir=terraform init
terraform -chdir=terraform apply -target=aws_ecr_repository.agentcore
python3 scripts/ecr/publish_sec_tool.py --tag sec-layout-nozygote-20261207
python3 scripts/ecr/publish_agentcore.py --tag agentcore-v1
python3 scripts/ecr/publish_orchestrator.py --tag agentcore-v1
terraform -chdir=terraform plan \
  -out=.terraform/agentcore.tfplan
```

After reviewing it, run `terraform -chdir=terraform apply .terraform/agentcore.tfplan`
to reuse the selected tags. The AgentCore and orchestrator defaults are
`agentcore-v1`, the tags published above. Set each image tag variable to a new
tag for each deployment so Terraform detects the update. The SEC tool defaults
to `sec-layout-nozygote-20261207`, which uses SEC submissions to select Form 10-K and
prints the source HTML with its layout and images to a PDF. AgentCore uses
an ARM64 image. The orchestrator image must match the configured Lambda
architecture.

For CloudFront OAC, include the SHA-256 hash of the exact POST body.

```sh
body='{"prompt":"Summarize the risks in Microsoft’s latest 10-K."}'
curl -N -i "$(terraform -chdir=terraform output -raw cloudfront_endpoint)/invoke" \
  -H 'Content-Type: application/json' \
  -H "x-amz-content-sha256: $(printf '%s' "$body" | shasum -a 256 | cut -d ' ' -f 1)" \
  --data-binary "$body"
```
