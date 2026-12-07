import hashlib
import json
import logging
import os
import re
import uuid
from collections.abc import Iterator
from functools import lru_cache
from typing import Annotated

import boto3
from botocore.exceptions import BotoCoreError, ClientError
from botocore.config import Config
from fastapi import FastAPI, Header, HTTPException, status
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator


LOGGER = logging.getLogger(__name__)
SESSION_ID_PATTERN = re.compile(r"^[0-9A-Za-z._:-]{2,100}$")

app = FastAPI(title="EDGAR AgentCore Orchestrator")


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
    """Unwrap the runtime's JSON SSE frames into the public plain-text stream."""
    try:
        for line in completion.iter_lines(chunk_size=1):
            if not line.startswith(b"data:"):
                continue
            event = json.loads(line[5:])
            if event.get("done"):
                return
            if "error" in event:
                LOGGER.error("AgentCore failed during generation: %s", event["error"])
                yield "Research request failed. Please try again."
                return
            if "text" in event:
                yield event["text"]
        LOGGER.error("AgentCore response ended before completion")
        yield "Research stream ended unexpectedly. Please try again."
    except Exception:
        LOGGER.exception("Unable to read AgentCore response stream")
        yield "Research stream ended unexpectedly. Please try again."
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
        media_type="text/plain; charset=utf-8",
        headers={
            "X-Session-Id": session_id,
            "Access-Control-Expose-Headers": "X-Session-Id",
            "Cache-Control": "no-cache, no-transform",
        },
    )


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
