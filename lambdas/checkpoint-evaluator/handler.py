"""
Checkpoint Evaluator Lambda

A fully decoupled Lambda that inspects AI agent outputs, evaluates per-tenant
checkpoint rules from DynamoDB, and publishes checkpoint events to EventBridge.

This enables downstream teams to subscribe to specific AI predictions
(e.g., SubrogationIdentified) by adding an EventBridge rule — zero changes
to existing agents or this evaluator.

Checkpoint rules are stored in the tenant's DynamoDB config under `checkpoint_rules`.
Each rule specifies:
  - field: dot-path into the event detail (e.g., "predictions.subrogation_possible")
  - operator: comparison type ("equals", "greater_than", "contains", "exists")
  - value: expected value (string-encoded)
  - source_events: which event types this rule applies to
  - emit_event: the DetailType to publish when the rule matches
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
events_client = boto3.client("events", endpoint_url=ENDPOINT, region_name=REGION)

config_table = dynamodb.Table("TenantConfig")
_config_cache = {}

log = StructuredLogger("checkpoint-evaluator")
audit = AuditTrail("checkpoint-evaluator")
idempotency = IdempotencyStore()

FUNCTION_NAME = "checkpoint-evaluator"


def get_tenant_config(tenant_id):
    """Fetch tenant config from DynamoDB with simple caching."""
    if tenant_id in _config_cache:
        return _config_cache[tenant_id]
    response = config_table.get_item(Key={"tenant_id": tenant_id})
    if "Item" not in response:
        raise ValueError(f"No config found for tenant: {tenant_id}")
    config = response["Item"]
    _config_cache[tenant_id] = config
    return config


def resolve_field(data, field_path):
    """Resolve a dot-separated field path in a nested dict.

    e.g., resolve_field({"predictions": {"subrogation_possible": True}},
                        "predictions.subrogation_possible") -> True
    """
    parts = field_path.split(".")
    current = data
    for part in parts:
        if isinstance(current, dict) and part in current:
            current = current[part]
        else:
            return None
    return current


def evaluate_rule(rule, event_detail):
    """Evaluate a single checkpoint rule against event detail.

    Returns True if the rule matches, False otherwise.
    """
    field_path = rule.get("field", "")
    operator = rule.get("operator", "equals")
    expected = rule.get("value", "")

    actual = resolve_field(event_detail, field_path)

    if operator == "equals":
        # Compare as strings for DynamoDB compatibility
        return str(actual).lower() == str(expected).lower()
    elif operator == "greater_than":
        try:
            return float(actual) > float(expected)
        except (TypeError, ValueError):
            return False
    elif operator == "contains":
        if actual is None:
            return False
        return str(expected) in str(actual)
    elif operator == "exists":
        return actual is not None

    return False


def lambda_handler(event, context):
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Checkpoint evaluator invoked", detail_type=detail_type)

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

        # Step 4: Look up tenant checkpoint rules
        config = get_tenant_config(tenant_id)
        checkpoint_rules = config.get("checkpoint_rules", {})

        if not checkpoint_rules:
            log.info("No checkpoint rules configured for tenant, skipping")
            audit.record(request_id, detail_type, "SKIPPED_NO_RULES")
            return {"statusCode": 200, "body": "No checkpoint rules"}

        # Step 5: Evaluate each rule against the event
        checkpoint_events = []
        matched_rules = []

        for rule_name, rule in checkpoint_rules.items():
            # Check if rule is enabled
            if not rule.get("enabled", False):
                continue

            # Check if this rule applies to the current event type
            source_events = rule.get("source_events", [])
            if detail_type not in source_events:
                continue

            # Evaluate the rule
            if evaluate_rule(rule, detail):
                emit_event = rule.get("emit_event", "")
                matched_field = rule.get("field", "")
                matched_value = resolve_field(detail, matched_field)

                log.info(
                    "Checkpoint rule matched",
                    rule_name=rule_name,
                    emit_event=emit_event,
                    matched_field=matched_field,
                    matched_value=matched_value,
                )

                checkpoint_event = {
                    "Source": "insuranceai.checkpoint-evaluator",
                    "DetailType": emit_event,
                    "EventBusName": "insurance-ai-bus",
                    "Detail": json.dumps({
                        "tenant_id": tenant_id,
                        "request_id": request_id,
                        "checkpoint_name": rule_name,
                        "source_event_type": detail_type,
                        "matched_field": matched_field,
                        "matched_value": matched_value,
                        "original_result": detail.get("result", {}),
                        "original_predictions": detail.get("predictions", {}),
                        "evaluated_at": datetime.utcnow().isoformat(),
                    }, default=str),
                }
                checkpoint_events.append(checkpoint_event)
                matched_rules.append(rule_name)

        # Step 6: Publish checkpoint events
        if checkpoint_events:
            # EventBridge allows up to 10 entries per put_events call
            for i in range(0, len(checkpoint_events), 10):
                batch = checkpoint_events[i:i + 10]
                retry_with_backoff(
                    lambda b=batch: events_client.put_events(Entries=b)
                )

            log.info(
                "Checkpoint events published",
                count=len(checkpoint_events),
                matched_rules=matched_rules,
            )
        else:
            log.info("No checkpoint rules matched")

        duration_ms = (time.time() - start_time) * 1000

        # Metrics
        log.metric("checkpoints_evaluated", len(checkpoint_rules), tenant=tenant_id)
        log.metric("checkpoints_matched", len(matched_rules), tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "rules_evaluated": len(checkpoint_rules),
            "rules_matched": len(matched_rules),
            "matched_rules": matched_rules,
        })

        return {
            "statusCode": 200,
            "body": json.dumps({
                "rules_evaluated": len(checkpoint_rules),
                "checkpoints_fired": len(checkpoint_events),
                "matched_rules": matched_rules,
            }),
        }

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Checkpoint evaluator failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
