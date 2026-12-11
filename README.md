# EDGAR — Autonomous SEC Filings Financial Research Assistant

A serverless, event-driven **Agentic Retrieval-Augmented Generation (RAG)** pipeline built on **Amazon Bedrock** and provisioned 100% as Infrastructure as Code via **Terraform**.

The system answers institutional financial research questions grounded in SEC Form 10-K filings through a polished CloudFront-hosted frontend. When a requested company's filing is missing from the vector database, the Bedrock Agent invokes a containerized Python tool to fetch the filing from SEC EDGAR, archives the full PDF to S3, and creates a durable indexing job. The browser follows that job while Bedrock ingests the filing, then automatically resumes the original question and streams the grounded answer.

![System architecture](docs/architecture/system_architecture.png)

![EDGAR Research Desk frontend](docs/architecture/assets/Screenshot.png)

---

## Key Architectural Decisions & Trade-Offs

| Architectural Layer | Chosen Design | Alternatives Considered | Why This Design Won |
| :--- | :--- | :--- | :--- |
| **Edge & Response Streaming** | **CloudFront + AWS WAF + Lambda Function URL (`RESPONSE_STREAM`)** | API Gateway REST / WebSockets | Standard REST API Gateway enforces a hard **29-second timeout**, causing `504` errors during multi-step agentic tool calls. Lambda Function URLs support native response streaming, while fronting with CloudFront + Origin Access Control (OAC) restores edge **AWS WAF** rate limiting and blocks direct origin bypass. |
| **Frontend Hosting** | **Private S3 bucket + CloudFront OAC** | Separate hosting provider / public S3 website | Terraform uploads the static Research Desk UI and serves it from the same CloudFront domain as `/invoke`, so a fresh deployment produces one shareable application URL. |
| **RAG Chunking Strategy** | **Hierarchical Chunking** (`1,500` parent / `300` child tokens) | Fixed-Size (`512` tokens) / Semantic | SEC 10-Ks are deeply structured legal documents. Fixed-size splits sever risk-factor headings from explanations, while semantic chunking adds high ingestion latency and embedding cost. Hierarchical chunking matches precise 300-token child vectors while returning full 1,500-token parent context to the LLM. |
| **Foundation Model (FinOps)** | **Amazon Nova Pro v1** (`us.amazon.nova-pro-v1:0`) | Anthropic Claude 3.5 Sonnet | Delivers strong multi-step tool orchestration and long-context synthesis at **~70–75% lower token cost**, critical when reasoning over multi-page 10-K disclosures. |
| **Dynamic Tool Packaging** | **Docker Container Images (ECR)** for `sec_tool` & `orchestrator` | Standard Lambda `.zip` layers | HTML-to-PDF rendering and SEC parsing libraries exceed Lambda's 250 MB unzipped package limit and rely on native OS binaries. Containerizing on `public.ecr.aws/lambda/python:3.12` ensures parity between local RIE testing and production. |
| **Knowledge Base Sync** | **Durable DynamoDB research job + S3 Event Notification -> Ingestion Lambda** | Synchronous `StartIngestionJob` inside tool / blind client retries | Decouples user-facing agent latency from background vector indexing. The frontend tracks the Bedrock ingestion job through `/jobs/{jobId}` and resumes the original prompt only after indexing completes. |
| **AI Safety & Governance** | **Amazon Bedrock Guardrails + Session Memory** | Prompt-only instructions | Enforces hardware-level prompt attack filtering (`HIGH`), denies personalized investment advice, and applies contextual grounding (`0.75` threshold) to prevent financial hallucinations. |

---

## Repository Structure

```text
.
├── .github/workflows/
│   └── terraform-ci.yml         # Automated Python linting, Terraform fmt/validate & tfsec
├── docs/architecture/
│   ├── system_architecture.png  # AWS architecture diagram
│   └── assets/Screenshot.png    # Research Desk UI screenshot
├── frontend/                    # Static CloudFront-hosted Research Desk UI
│   ├── index.html               # Research workspace and streaming answer view
│   ├── app.js                   # SHA-256 requests, session memory and async jobs
│   └── styles.css               # Responsive dark research-desk styling
├── src/edgar/lambdas/sec_tool/  # Containerized SEC filing Lambda
│   ├── lambda_function.py       # Lambda adapter + S3 PDF uploader
│   ├── sec_tool.py              # SEC EDGAR fetcher, section parser & PDF generator
│   └── Dockerfile
├── src/edgar/lambdas/orchestrator/ # FastAPI streaming Lambda (Lambda Web Adapter)
│   ├── orchestrator.py          # Streams AgentCore events and exposes /jobs/{jobId}
│   └── Dockerfile
├── src/edgar/lambdas/ingest_trigger/ # Zip Lambda triggered by S3 ObjectCreated events
│   └── ingest_trigger.py        # Starts ingestion and records job status
└── terraform/                   # Modular Infrastructure as Code
    ├── versions.tf              # Provider constraints (AWS, OpenSearch, Archive, Random)
    ├── providers.tf             # Primary region + us-east-1 alias for CloudFront WAF
    ├── variables.tf             # Configurable model ARNs, regions, and architecture
    ├── ecr.tf                   # ECR repositories & image lifecycle policies
    ├── storage_vector.tf        # S3 raw filings bucket, OpenSearch Serverless & 1024-dim index
    ├── observability.tf         # CloudWatch log groups & Bedrock Model Invocation Logging
    ├── iam.tf                   # Least-privilege execution roles per service boundary
    ├── bedrock.tf               # Guardrails, Knowledge Base, Agent, Memory & Action Group
    ├── compute.tf               # Lambda functions, Function URL streaming & S3 notifications
    ├── frontend.tf              # Private frontend bucket, assets & S3 OAC
    ├── research_jobs.tf         # DynamoDB async indexing job state
    ├── edge_security.tf         # CloudFront routes, SigV4 OAC & AWS WAFv2 Web ACL
    └── outputs.tf               # Public CloudFront URL, AgentCore ARN, KB ID & buckets
```

---

## Deployment Guide

### Prerequisites
* Terraform `>= 1.6.0`
* AWS CLI configured with permissions for Bedrock, OpenSearch Serverless, Lambda, ECR, S3, CloudFront, WAFv2, and IAM
* Docker Desktop / CLI
* Amazon Bedrock model access enabled for **Amazon Nova Pro v1** and **Titan Text Embeddings v2**

### Stage 1: Bootstrap ECR & Push Container Images
Because Lambda and AgentCore container resources require existing image URIs at creation time, provision all three ECR repositories first:

```bash
export TF_VAR_project_name=edgar-sec-rag
export TF_VAR_aws_region=us-east-1

terraform -chdir=terraform init
terraform -chdir=terraform apply \
  -target=aws_ecr_repository.sec_tool \
  -target=aws_ecr_repository.orchestrator \
  -target=aws_ecr_repository.agentcore
```

Build and push the images with the included publishers:

```bash
python3 scripts/ecr/publish_sec_tool.py
python3 scripts/ecr/publish_orchestrator.py
python3 scripts/ecr/publish_agentcore.py
```

The scripts use the `TF_VAR_project_name` and `TF_VAR_aws_region` values, keeping ECR names and Terraform aligned.

### Stage 2: Provision Full Infrastructure
```bash
terraform -chdir=terraform init -upgrade
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

Terraform uploads the `frontend/` files to a private S3 bucket, creates CloudFront routing, provisions the DynamoDB research-job table, and deploys the backend services. Retrieve the application URL with:

```bash
terraform -chdir=terraform output -raw cloudfront_endpoint
```

No `terraform destroy` is required between image publishes. Publish a new image tag and pass it as a variable when changing container code so Lambda and AgentCore receive a new image digest.

---

## Testing & Verification

### 1. Verify Origin Security (Direct Function URL Blocked)
Attempting to invoke the Lambda Function URL directly without CloudFront SigV4 signing returns `403 Forbidden`:
```bash
curl -i -X POST "<LAMBDA_FUNCTION_URL>" -H "Content-Type: application/json" -d '{"prompt":"test"}'
# -> HTTP/1.1 403 Forbidden
```

### 2. Use the Research Desk frontend
Open the `cloudfront_endpoint` output in a browser. The UI keeps a session ID, streams answer events, and follows new-filing indexing jobs until the original question can be answered from the knowledge base.

For a direct API test, CloudFront Origin Access Control (OAC) requires the SHA-256 request-body hash on `POST` requests:
```bash
CF_URL=$(terraform -chdir=terraform output -raw cloudfront_endpoint)
PAYLOAD='{"prompt":"Summarize NVIDIA (NVDA) latest 10-K risk factors.","sessionId":"demo-001"}'
HASH=$(printf '%s' "$PAYLOAD" | openssl dgst -sha256 -hex | awk '{print $2}')

curl -N --no-buffer -X POST "$CF_URL/invoke" \
  -H "Content-Type: application/json" \
  -H "x-amz-content-sha256: $HASH" \
  --data-binary "$PAYLOAD"
```

When a filing is new, the stream includes a `jobId`; the frontend checks `$CF_URL/jobs/{jobId}` until Bedrock ingestion reports `COMPLETE`, then resumes the research request automatically.

---

## Cost Management & Teardown
OpenSearch Serverless provisions a minimum of 2 OCUs (indexing + search) while active. Always destroy the stack after testing:

```bash
terraform -chdir=terraform destroy
```
