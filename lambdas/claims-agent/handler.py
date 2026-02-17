"""
Claims Processing Agent Lambda

Simulates an AI-powered claims processing agent. In production, this would:
- Call Amazon Bedrock with the tenant's specified model
- Apply tenant-specific guardrails
- Use the tenant's confidence threshold for auto-adjudication

For this demo, it simulates the processing and publishes a result event.
"""

import json
import os
import random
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

events_client = boto3.client("events", endpoint_url=ENDPOINT, region_name=REGION)

log = StructuredLogger("claims-agent")
audit = AuditTrail("claims-agent")
idempotency = IdempotencyStore()

FUNCTION_NAME = "claims-agent"


def lambda_handler(event, context):
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Claims agent invoked", detail_type=detail_type)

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

        # Step 4: Business logic - simulate AI claims processing
        tenant_name = detail.get("tenant_name", tenant_id)
        model_id = detail.get("model_id", "claude-sonnet")
        auto_adjudicate = detail.get("auto_adjudicate", False)
        threshold = float(detail.get("confidence_threshold", "0.85"))
        claim_data = detail.get("claim_data", {})

        log.info(
            "Processing claim",
            model=model_id,
            auto_adjudicate=auto_adjudicate,
            threshold=threshold,
            claim_amount=claim_data.get("amount", 0),
        )

        # Simulate AI Processing
        confidence_score = round(random.uniform(0.70, 0.99), 2)
        claim_amount = claim_data.get("amount", 0)
        policy_type = claim_data.get("policy_type", "unknown")

        if auto_adjudicate and confidence_score >= threshold:
            decision = "AUTO_APPROVED"
            reason = f"Confidence {confidence_score} >= threshold {threshold}"
        elif confidence_score >= threshold:
            decision = "RECOMMENDED_APPROVE"
            reason = "High confidence but auto-adjudicate disabled for this tenant"
        else:
            decision = "MANUAL_REVIEW_REQUIRED"
            reason = f"Confidence {confidence_score} < threshold {threshold}"

        # AI predictions for downstream checkpoint evaluation
        predictions = {
            "subrogation_possible": random.random() < 0.3,
            "total_loss_likely": claim_amount > 40000,
            "bodily_injury_detected": random.random() < 0.2,
            "estimated_severity": "high" if claim_amount > 50000 else "medium" if claim_amount > 20000 else "low",
        }

        log.info(
            "Claim decision reached",
            decision=decision,
            confidence_score=confidence_score,
            reason=reason,
            predictions=predictions,
        )

        # Step 5: Publish result event with retry
        result_event = {
            "Source": "insuranceai.claims-agent",
            "DetailType": "ClaimProcessed",
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps({
                "tenant_id": tenant_id,
                "tenant_name": tenant_name,
                "request_id": request_id,
                "result": {
                    "decision": decision,
                    "confidence_score": confidence_score,
                    "reason": reason,
                    "model_used": model_id,
                    "claim_amount": claim_amount,
                    "policy_type": policy_type,
                },
                "predictions": predictions,
                "processed_at": datetime.utcnow().isoformat(),
            }),
        }

        retry_with_backoff(
            lambda: events_client.put_events(Entries=[result_event])
        )

        duration_ms = (time.time() - start_time) * 1000

        log.info("ClaimProcessed event published", duration_ms=round(duration_ms, 1))

        # Metrics
        log.metric("claims_processed", 1, decision=decision, tenant=tenant_id)
        log.metric("claims_confidence_score", confidence_score, unit="None", tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "decision": decision,
            "confidence_score": confidence_score,
            "claim_amount": claim_amount,
            "predictions": predictions,
        })

        return {"statusCode": 200, "body": json.dumps({"decision": decision})}

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Claims agent failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
