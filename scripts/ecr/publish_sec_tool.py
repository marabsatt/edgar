"""Publish the SEC tool Lambda image."""

from publish import publish


if __name__ == "__main__":
    raise SystemExit(publish("sec_tool", "sec-tool"))
