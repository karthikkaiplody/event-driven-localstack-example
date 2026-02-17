"""
Fraud Detection Agent Lambda

Simulates an AI-powered fraud detection system. In production, this would:
- Call a tenant-specific ML model (SageMaker or Bedrock)
- Apply tenant's fraud scoring thresholds
- Flag suspicious claims for human review

For this demo, it simulates fraud scoring and publishes a result event.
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

log = StructuredLogger("fraud-agent")
audit = AuditTrail("fraud-agent")
idempotency = IdempotencyStore()

FUNCTION_NAME = "fraud-agent"


def lambda_handler(event, context):
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Fraud agent invoked", detail_type=detail_type)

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

        # Step 4: Business logic - simulate fraud detection
        tenant_name = detail.get("tenant_name", tenant_id)
        model_id = detail.get("model_id", "claude-sonnet")
        threshold = float(detail.get("confidence_threshold", "0.85"))
        claim_data = detail.get("claim_data", {})

        log.info(
            "Analyzing claim for fraud",
            model=model_id,
            claim_amount=claim_data.get("amount", 0),
        )

        # Simulate Fraud Detection AI
        fraud_score = round(random.uniform(0.01, 0.60), 2)
        fraud_indicators = []

        if fraud_score > 0.3:
            fraud_indicators.append("unusual_claim_pattern")
        if claim_data.get("amount", 0) > 50000:
            fraud_indicators.append("high_value_claim")
            fraud_score = min(fraud_score + 0.15, 0.99)
        if fraud_score > 0.5:
            fraud_indicators.append("multiple_risk_factors")

        is_suspicious = fraud_score > 0.4
        recommendation = "FLAG_FOR_REVIEW" if is_suspicious else "CLEAR"

        log.info(
            "Fraud analysis complete",
            fraud_score=fraud_score,
            recommendation=recommendation,
            indicators=fraud_indicators,
        )

        # Step 5: Publish result event with retry
        result_event = {
            "Source": "insuranceai.fraud-agent",
            "DetailType": "FraudCheckCompleted",
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps({
                "tenant_id": tenant_id,
                "tenant_name": tenant_name,
                "request_id": request_id,
                "result": {
                    "fraud_score": fraud_score,
                    "is_suspicious": is_suspicious,
                    "recommendation": recommendation,
                    "indicators": fraud_indicators,
                    "model_used": model_id,
                },
                "processed_at": datetime.utcnow().isoformat(),
            }),
        }

        retry_with_backoff(
            lambda: events_client.put_events(Entries=[result_event])
        )

        duration_ms = (time.time() - start_time) * 1000

        log.info("FraudCheckCompleted event published", duration_ms=round(duration_ms, 1))

        # Metrics
        log.metric("fraud_checks_completed", 1, recommendation=recommendation, tenant=tenant_id)
        log.metric("fraud_score", fraud_score, unit="None", tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "recommendation": recommendation,
            "fraud_score": fraud_score,
            "indicators": fraud_indicators,
        })

        return {"statusCode": 200, "body": json.dumps({"recommendation": recommendation})}

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Fraud agent failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
