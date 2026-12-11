import os
import time
import urllib.parse

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

bedrock_agent = boto3.client("bedrock-agent")
KNOWLEDGE_BASE_ID = os.environ.get("KNOWLEDGE_BASE_ID")
DATA_SOURCE_ID = os.environ.get("DATA_SOURCE_ID")
RESEARCH_JOBS_TABLE = os.environ.get("RESEARCH_JOBS_TABLE")
dynamodb = boto3.resource("dynamodb")


def lambda_handler(event, context):
    """AWS Lambda function triggered by S3 ObjectCreated events to sync Bedrock KB."""
    if not KNOWLEDGE_BASE_ID or not DATA_SOURCE_ID:
        raise ValueError("KNOWLEDGE_BASE_ID and DATA_SOURCE_ID environment variables must be set")

    records = event.get("Records", [])
    if not records:
        return {"statusCode": 200, "body": "No records to process"}

    for record in records:
        bucket_name = record["s3"]["bucket"]["name"]
        object_key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
        print(f"Detected {record['eventName']} for s3://{bucket_name}/{object_key}")

        if RESEARCH_JOBS_TABLE:
            table = dynamodb.Table(RESEARCH_JOBS_TABLE)
            matches = table.query(
                IndexName="filingKey-index",
                KeyConditionExpression=Key("filingKey").eq(object_key),
                Limit=1,
            ).get("Items", [])
            for job in matches:
                table.update_item(
                    Key={"jobId": job["jobId"]},
                    UpdateExpression="SET #status = :status, updatedAt = :updatedAt",
                    ExpressionAttributeNames={"#status": "status"},
                    ExpressionAttributeValues={":status": "INGESTION_STARTING", ":updatedAt": int(time.time())},
                )

    try:
        response = bedrock_agent.start_ingestion_job(
            knowledgeBaseId=KNOWLEDGE_BASE_ID,
            dataSourceId=DATA_SOURCE_ID,
            description=f"Triggered by S3 upload ({len(records)} object(s))",
        )
        job = response["ingestionJob"]
        print(f"Started ingestion job: {job['ingestionJobId']} | Status: {job['status']}")

        if RESEARCH_JOBS_TABLE:
            table = dynamodb.Table(RESEARCH_JOBS_TABLE)
            for record in records:
                object_key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
                matches = table.query(
                    IndexName="filingKey-index",
                    KeyConditionExpression=Key("filingKey").eq(object_key),
                    Limit=1,
                ).get("Items", [])
                for research_job in matches:
                    table.update_item(
                        Key={"jobId": research_job["jobId"]},
                        UpdateExpression="SET #status = :status, ingestionJobId = :ingestionJobId, updatedAt = :updatedAt",
                        ExpressionAttributeNames={"#status": "status"},
                        ExpressionAttributeValues={
                            ":status": "INDEXING",
                            ":ingestionJobId": job["ingestionJobId"],
                            ":updatedAt": int(time.time()),
                        },
                    )

        return {
            "statusCode": 200,
            "ingestionJobId": job["ingestionJobId"],
            "status": job["status"],
        }

    except ClientError as e:
        error_code = e.response["Error"]["Code"]
        if error_code == "ConflictException":
            # An ingestion job is already running for this data source
            print("Ingestion job already in progress; skipping duplicate trigger.")
            return {"statusCode": 202, "body": "Ingestion job already in progress"}
        raise
