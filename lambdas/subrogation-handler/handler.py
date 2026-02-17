"""
Subrogation Handler Lambda - Sample checkpoint event subscriber.

Demonstrates how any team can subscribe to checkpoint events by adding an
EventBridge rule. This Lambda:
1. Receives SubrogationIdentified events from the checkpoint-evaluator
2. Simulates creating a subrogation case (assigns case ID, estimates recovery)
3. Sends the case to a subrogation-cases SQS queue
4. Publishes a SubrogationCaseCreated event back to EventBridge

Adding a new subscriber for any checkpoint event follows the same pattern:
create a Lambda + EventBridge rule — no changes to agents or evaluator.
"""

import json
import os
import random
import time
import uuid
import boto3
from datetime import datetime

from reliability import (
    validate_event, IdempotencyStore, send_to_dlq,
    retry_with_backoff, check_poison_pill,
)
from observability import StructuredLogger, AuditTrail

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

events_client = boto3.client("events", endpoint_url=ENDPOINT, region_name=REGION)
sqs_client = boto3.client("sqs", endpoint_url=ENDPOINT, region_name=REGION)

log = StructuredLogger("subrogation-handler")
audit = AuditTrail("subrogation-handler")
idempotency = IdempotencyStore()

FUNCTION_NAME = "subrogation-handler"
SUBROGATION_QUEUE_URL = f"{ENDPOINT}/000000000000/subrogation-cases"


def lambda_handler(event, context):
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Subrogation handler invoked", detail_type=detail_type)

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

        # Step 4: Business logic - create subrogation case
        original_result = detail.get("original_result", {})
        original_predictions = detail.get("original_predictions", {})
        claim_amount = original_result.get("claim_amount", 0)

        case_id = f"SUB-{uuid.uuid4().hex[:8].upper()}"
        estimated_recovery = round(claim_amount * random.uniform(0.3, 0.7), 2)
        priority = "HIGH" if claim_amount > 50000 else "MEDIUM" if claim_amount > 20000 else "LOW"

        log.info(
            "Subrogation case created",
            case_id=case_id,
            estimated_recovery=estimated_recovery,
            priority=priority,
            claim_amount=claim_amount,
        )

        result = {
            "case_id": case_id,
            "estimated_recovery": estimated_recovery,
            "priority": priority,
            "claim_amount": claim_amount,
            "status": "OPENED",
        }

        # Step 5: Send case to subrogation-cases SQS queue
        case_message = {
            "tenant_id": tenant_id,
            "request_id": request_id,
            "case_id": case_id,
            "estimated_recovery": estimated_recovery,
            "priority": priority,
            "claim_amount": claim_amount,
            "original_result": original_result,
            "created_at": datetime.utcnow().isoformat(),
        }

        retry_with_backoff(
            lambda: sqs_client.send_message(
                QueueUrl=SUBROGATION_QUEUE_URL,
                MessageBody=json.dumps(case_message, default=str),
                MessageAttributes={
                    "tenant_id": {"DataType": "String", "StringValue": tenant_id},
                    "case_id": {"DataType": "String", "StringValue": case_id},
                    "priority": {"DataType": "String", "StringValue": priority},
                },
            )
        )
        log.info("Case sent to subrogation-cases queue", case_id=case_id)

        # Step 6: Publish SubrogationCaseCreated event
        result_event = {
            "Source": "insuranceai.subrogation-handler",
            "DetailType": "SubrogationCaseCreated",
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps({
                "tenant_id": tenant_id,
                "request_id": request_id,
                "result": result,
                "created_at": datetime.utcnow().isoformat(),
            }, default=str),
        }

        retry_with_backoff(
            lambda: events_client.put_events(Entries=[result_event])
        )

        duration_ms = (time.time() - start_time) * 1000

        log.info("SubrogationCaseCreated event published", duration_ms=round(duration_ms, 1))

        # Metrics
        log.metric("subrogation_cases_created", 1, priority=priority, tenant=tenant_id)
        log.metric("estimated_recovery_amount", estimated_recovery, unit="None", tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "case_id": case_id,
            "estimated_recovery": estimated_recovery,
            "priority": priority,
        })

        return {"statusCode": 200, "body": json.dumps({"case_id": case_id})}

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Subrogation handler failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
