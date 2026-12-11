import hashlib
import json
import logging
import os
import re
import time
import uuid
from collections.abc import Iterator
from functools import lru_cache
from typing import Annotated

import boto3
from botocore.exceptions import BotoCoreError, ClientError
from botocore.config import Config
from fastapi import FastAPI, Header, HTTPException, Path, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator


LOGGER = logging.getLogger(__name__)
SESSION_ID_PATTERN = re.compile(r"^[0-9A-Za-z._:-]{2,100}$")

app = FastAPI(title="EDGAR AgentCore Orchestrator")

# CloudFront hosts the browser client separately from this Lambda Function URL.
# Keep the origin configurable for production, while allowing local development
# when FRONTEND_ORIGIN is not supplied.
frontend_origin = os.environ.get("FRONTEND_ORIGIN", "*")
app.add_middleware(
    CORSMiddleware,
    allow_origins=[frontend_origin] if frontend_origin != "*" else ["*"],
    allow_credentials=False,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Content-Type", "X-Amz-Content-Sha256", "X-Session-Id"],
    expose_headers=["X-Session-Id"],
)


def jobs_table():
    table_name = os.environ.get("RESEARCH_JOBS_TABLE")
    return boto3.resource("dynamodb").Table(table_name) if table_name else None


class PromptRequest(BaseModel):
    """
    Request sent by the client through CloudFront.
    """

    model_config = ConfigDict(populate_by_name=True)

    prompt: str = Field(min_length=1, max_length=25_000_000)
    session_id: str | None = Field(
        default=None,
        alias="sessionId",
        min_length=2,
        max_length=100,
        pattern=SESSION_ID_PATTERN.pattern,
    )
    end_session: bool = Field(default=False, alias="endSession")

    @field_validator("prompt")
    @classmethod
    def prompt_must_not_be_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("prompt cannot be blank")
        return value


@lru_cache(maxsize=1)
def get_bedrock_client():
    """
    Reuse the Bedrock Agent Runtime client across warm invocations.
    """
    return boto3.client("bedrock-agentcore", config=Config(read_timeout=160))


def get_runtime_arn() -> str:
    runtime_arn = os.environ.get("AGENTCORE_RUNTIME_ARN")
    if not runtime_arn:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="AGENTCORE_RUNTIME_ARN must be configured",
        )

    return runtime_arn


def resolve_session_id(body_session_id: str | None, header_session_id: str | None) -> str:
    """
    Use the body/header session ID or securely generate a new one.
    """
    session_id = body_session_id or header_session_id or str(uuid.uuid4())

    if not SESSION_ID_PATTERN.fullmatch(session_id):
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=(
                "sessionId must be 2-100 characters and contain only letters, "
                "numbers, periods, underscores, colons, or hyphens"
            ),
        )

    return session_id


def runtime_session_id(session_id: str) -> str:
    # A new runtime or guardrail release needs a fresh AgentCore microVM. Keep
    # the client-facing session ID stable for follow-up requests in that release.
    revision = os.environ.get("AGENTCORE_SESSION_REVISION", "1")
    return hashlib.sha256(f"{revision}:{session_id}".encode()).hexdigest()


def iter_completion_chunks(completion) -> Iterator[str]:
    """Forward AgentCore SSE frames so the browser can observe job state."""
    try:
        for line in completion.iter_lines(chunk_size=1):
            if not line.startswith(b"data:"):
                continue
            event = json.loads(line[5:])
            if "error" in event:
                LOGGER.error("AgentCore failed during generation: %s", event["error"])
            yield f"data: {json.dumps(event)}\n\n"
            if event.get("done"):
                return
        LOGGER.error("AgentCore response ended before completion")
        yield 'data: {"error":"Research stream ended unexpectedly."}\n\n'
    except Exception:
        LOGGER.exception("Unable to read AgentCore response stream")
        yield 'data: {"error":"Research stream ended unexpectedly."}\n\n'
    finally:
        completion.close()


@app.get("/")
def health_check() -> dict[str, str]:
    """
    Lambda Web Adapter readiness endpoint.
    """
    return {"status": "healthy"}


@app.post("/invoke", response_class=StreamingResponse)
def invoke_agent(
    request: PromptRequest,
    x_session_id: Annotated[str | None, Header()] = None,
) -> StreamingResponse:
    """
    Invoke the configured Bedrock Agent and stream its response to the client."""
    runtime_arn = get_runtime_arn()
    session_id = resolve_session_id(request.session_id, x_session_id)

    try:
        response = get_bedrock_client().invoke_agent_runtime(
            agentRuntimeArn=runtime_arn,
            runtimeSessionId=runtime_session_id(session_id),
            contentType="application/json",
            accept="text/event-stream",
            payload=json.dumps({
                "prompt": request.prompt,
                "endSession": request.end_session,
            }).encode(),
        )
    except (BotoCoreError, ClientError) as exc:
        LOGGER.exception("Unable to invoke AgentCore Runtime")
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Unable to invoke AgentCore Runtime",
        ) from exc

    completion = response.get("response")
    if (
        completion is None
        or response.get("statusCode", 200) != 200
        or not response.get("contentType", "").startswith("text/event-stream")
    ):
        if completion is not None:
            completion.close()
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="AgentCore Runtime returned an invalid stream",
        )

    return StreamingResponse(
        iter_completion_chunks(completion),
        media_type="text/event-stream",
        headers={
            "X-Session-Id": session_id,
            "Access-Control-Expose-Headers": "X-Session-Id",
            "Cache-Control": "no-cache, no-transform",
        },
    )


@app.get("/jobs/{job_id}")
def get_job(job_id: str = Path(min_length=6, max_length=80, pattern=r"^job-[0-9a-f]+$")) -> dict:
    """Return indexing state and refresh it from Bedrock when a job has started."""
    table = jobs_table()
    if table is None:
        raise HTTPException(status_code=503, detail="Research job tracking is not configured")
    item = table.get_item(Key={"jobId": job_id}).get("Item")
    if not item:
        raise HTTPException(status_code=404, detail="Research job not found")

    ingestion_job_id = item.get("ingestionJobId")
    if ingestion_job_id and item.get("status") not in {"COMPLETE", "FAILED"}:
        try:
            ingestion = boto3.client("bedrock-agent").get_ingestion_job(
                knowledgeBaseId=os.environ["KNOWLEDGE_BASE_ID"],
                dataSourceId=os.environ["DATA_SOURCE_ID"],
                ingestionJobId=ingestion_job_id,
            )["ingestionJob"]
            status_value = ingestion.get("status", item.get("status"))
            if status_value == "COMPLETE":
                status_value = "COMPLETE"
            elif status_value in {"FAILED", "STOPPED"}:
                status_value = "FAILED"
            else:
                status_value = "INDEXING"
            if status_value != item.get("status"):
                table.update_item(
                    Key={"jobId": job_id},
                    UpdateExpression="SET #status = :status, updatedAt = :updatedAt",
                    ExpressionAttributeNames={"#status": "status"},
                    ExpressionAttributeValues={":status": status_value, ":updatedAt": int(time.time())},
                )
                item["status"] = status_value
        except (BotoCoreError, ClientError):
            LOGGER.exception("Unable to refresh ingestion status for %s", job_id)

    return {
        "jobId": item["jobId"],
        "ticker": item.get("ticker"),
        "status": item.get("status", "INDEXING"),
        "filingUrl": item.get("filingUrl"),
        "error": item.get("error"),
    }


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
