"""
Notification Lambda - The last mile of the event pipeline.

This function:
1. Receives ClaimProcessed or FraudCheckCompleted events
2. Looks up the tenant's notification preferences from DynamoDB
3. Sends the result to the tenant's configured channel (SQS queue in this demo)

In production, this would support: email (SES), webhook (API Destinations),
Slack, cross-account EventBridge, SNS, etc.
"""

import json
import os
import time
import boto3
from datetime import datetime

from reliability import (
    validate_event, IdempotencyStore, send_to_dlq,
    retry_with_backoff, check_poison_pill,
)
from observability import StructuredLogger, AuditTrail

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

dynamodb = boto3.resource("dynamodb", endpoint_url=ENDPOINT, region_name=REGION)
sqs_client = boto3.client("sqs", endpoint_url=ENDPOINT, region_name=REGION)

config_table = dynamodb.Table("TenantConfig")
_config_cache = {}

log = StructuredLogger("notification")
audit = AuditTrail("notification")
idempotency = IdempotencyStore()

FUNCTION_NAME = "notification"


def get_tenant_config(tenant_id):
    if tenant_id in _config_cache:
        return _config_cache[tenant_id]
    response = config_table.get_item(Key={"tenant_id": tenant_id})
    if "Item" not in response:
        raise ValueError(f"No config found for tenant: {tenant_id}")
    config = response["Item"]
    _config_cache[tenant_id] = config
    return config


def lambda_handler(event, context):
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Notification lambda invoked", detail_type=detail_type)

    try:
        # Step 1: Validate event
        valid, error_msg = validate_event(event)
        if not valid:
            log.error("Event validation failed", error=error_msg)
            send_to_dlq(event, ValueError(error_msg), FUNCTION_NAME)
            return {"statusCode": 400, "body": error_msg}

        # Step 2: Check poison pill
        if check_poison_pill(event, FUNCTION_NAME):
            log.warn("Poison pill detected, sent to DLQ")
            return {"statusCode": 429, "body": "Poison pill detected"}

        # Step 3: Idempotency check
        if idempotency.is_duplicate(event, FUNCTION_NAME):
            log.warn("Duplicate event detected, skipping")
            audit.record(request_id, detail_type, "SKIPPED_DUPLICATE")
            return {"statusCode": 200, "body": "Duplicate event"}

        # Step 4: Business logic - look up tenant notification preferences
        config = get_tenant_config(tenant_id)
        channel = config.get("notification_channel", "sqs")
        target = config.get("notification_target", "default-results")
        tenant_name = config.get("tenant_name", tenant_id)

        log.info(
            "Delivering notification",
            channel=channel,
            target=target,
        )

        # Build notification message
        notification = {
            "tenant_id": tenant_id,
            "tenant_name": tenant_name,
            "event_type": detail_type,
            "result": detail.get("result", {}),
            "request_id": request_id,
            "notified_at": datetime.utcnow().isoformat(),
        }

        # Step 5: Route to tenant's configured channel with retry
        if channel == "sqs":
            queue_url = f"{ENDPOINT}/000000000000/{target}"
            retry_with_backoff(
                lambda: sqs_client.send_message(
                    QueueUrl=queue_url,
                    MessageBody=json.dumps(notification, indent=2),
                    MessageAttributes={
                        "tenant_id": {"DataType": "String", "StringValue": tenant_id},
                        "event_type": {"DataType": "String", "StringValue": detail_type},
                    },
                )
            )
            log.info("Notification sent to SQS", queue=target)

        elif channel == "webhook":
            log.info("Webhook notification simulated", webhook_target=target)

        elif channel == "email":
            log.info("Email notification simulated", email_target=target)

        duration_ms = (time.time() - start_time) * 1000

        # Metrics
        log.metric("notifications_sent", 1, channel=channel, tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "channel": channel,
            "target": target,
        })

        return {"statusCode": 200, "body": "Notification sent"}

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Notification failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
