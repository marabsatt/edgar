"""Publish the orchestrator Lambda image."""

from publish import publish


if __name__ == "__main__":
    raise SystemExit(publish("orchestrator", "orchestrator"))
