"""Build a Lambda image and publish it to a provisioned private ECR repository."""

import argparse
import os
import subprocess
import sys
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
PLATFORMS = {"x86_64": "linux/amd64", "arm64": "linux/arm64"}


def publish(
    image_directory: str, repository_suffix: str, *, agentcore: bool = False
) -> int:
    parser = argparse.ArgumentParser(
        description=f"Build and publish the {repository_suffix} image.",
    )
    parser.add_argument(
        "--project-name",
        default=os.getenv("TF_VAR_project_name") or "edgar-se-rag",
    )
    parser.add_argument(
        "--region",
        default=(
            os.getenv("TF_VAR_aws_region")
            or os.getenv("AWS_REGION")
            or os.getenv("AWS_DEFAULT_REGION")
            or "us-east-1"
        ),
    )
    parser.add_argument("--profile", help="Use a named AWS CLI profile for local runs.")
    parser.add_argument(
        "--architecture",
        choices=("arm64",) if agentcore else tuple(PLATFORMS),
        default="arm64" if agentcore else "x86_64",
    )
    parser.add_argument(
        "--tag", help="Override the default tag of Git commit SHA plus architecture."
    )
    args = parser.parse_args()

    aws = ["aws", "--no-cli-pager", "--region", args.region]
    if args.profile:
        aws.extend(["--profile", args.profile])

    repository_name = f"{args.project_name}-{repository_suffix}"
    source_root = REPO_ROOT / "src" / "edgar"
    context = (source_root if agentcore else source_root / "lambdas") / image_directory

    try:
        tag = args.tag
        if tag is None:
            commit = subprocess.check_output(
                ["git", "rev-parse", "HEAD"], cwd=REPO_ROOT, text=True
            ).strip()
            tag = f"{commit}-{args.architecture}"

        repository_uri = subprocess.check_output(
            [
                *aws, "ecr", "describe-repositories",
                "--repository-names", repository_name,
                "--query", "repositories[0].repositoryUri", "--output", "text",
            ],
            text=True,
        ).strip()
        registry, separator, repository_path = repository_uri.partition("/")
        if not registry or not separator or repository_path != repository_name:
            raise ValueError(f"AWS did not return the URI for {repository_name}.")

        password = subprocess.check_output([*aws, "ecr", "get-login-password"])
        subprocess.run(
            ["docker", "login", "--username", "AWS", "--password-stdin", registry],
            input=password,
            stdout=sys.stderr,
            check=True,
        )
        subprocess.run(
            [
                "docker", "buildx", "build",
                "--platform", PLATFORMS[args.architecture],
                "--provenance=false", "--sbom=false",
                "--tag", f"{repository_uri}:{tag}", "--push", str(context),
            ],
            stdout=sys.stderr,
            check=True,
        )

        digest = subprocess.check_output(
            [
                *aws, "ecr", "describe-images",
                "--repository-name", repository_name,
                "--image-ids", f"imageTag={tag}",
                "--query", "imageDetails[0].imageDigest", "--output", "text",
            ],
            text=True,
        ).strip()
        if not digest.startswith("sha256:"):
            raise ValueError(f"ECR did not return a digest for {repository_name}:{tag}.")
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print(f"Publish failed for {repository_name}: {exc}", file=sys.stderr)
        return 1

    print(f"{repository_uri}@{digest}")
    return 0
