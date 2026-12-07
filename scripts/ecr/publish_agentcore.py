"""Publish the ARM64 EDGAR AgentCore Runtime image."""

from publish import publish


if __name__ == "__main__":
    raise SystemExit(publish("agentcore", "agentcore", agentcore=True))
