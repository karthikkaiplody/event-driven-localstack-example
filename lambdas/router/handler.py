"""
Router Lambda - The brain of the multi-tenant routing system.

This function:
1. Receives a ClaimsSubmitted event from EventBridge
2. Extracts the tenant_id from the event
3. Looks up the tenant's config from DynamoDB
4. Uses the adapter pattern to dispatch to the correct backend per-tenant
5. Publishes routing events to EventBridge

THIS IS THE KEY PATTERN: The EventBridge rule is generic (matches by detail-type),
but the Lambda makes tenant-specific routing decisions at RUNTIME using config from DynamoDB.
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
from adapters import get_adapter

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

dynamodb = boto3.resource("dynamodb", endpoint_url=ENDPOINT, region_name=REGION)
events_client = boto3.client("events", endpoint_url=ENDPOINT, region_name=REGION)

config_table = dynamodb.Table("TenantConfig")

log = StructuredLogger("router")
audit = AuditTrail("router")
idempotency = IdempotencyStore()

# Simple in-memory cache (persists across warm Lambda invocations)
_config_cache = {}

FUNCTION_NAME = "router"


def get_tenant_config(tenant_id):
    """Fetch tenant config from DynamoDB with simple caching."""
    if tenant_id in _config_cache:
        log.info("Cache hit for tenant config", cache="hit")
        return _config_cache[tenant_id]

    log.info("Cache miss, fetching from DynamoDB", cache="miss")
    response = config_table.get_item(Key={"tenant_id": tenant_id})

    if "Item" not in response:
        raise ValueError(f"No config found for tenant: {tenant_id}")

    config = response["Item"]
    _config_cache[tenant_id] = config
    return config


def _dispatch_to_agent(agent_type, detail_type, payload, tenant_config):
    """Dispatch event using the tenant's configured adapter for this agent type."""
    service_config = tenant_config.get("service_config", {})
    service_type = service_config.get(agent_type, "lambda")

    adapter = get_adapter(service_type)
    log.info(
        f"Dispatching via {adapter.name} adapter",
        agent_type=agent_type,
        adapter=adapter.name,
        detail_type=detail_type,
    )

    return adapter.dispatch(detail_type, payload, tenant_config)


def lambda_handler(event, context):
    """Main handler - receives EventBridge event and routes based on tenant config."""
    start_time = time.time()

    detail = event.get("detail", {})
    detail_type = event.get("detail-type", "Unknown")
    tenant_id = detail.get("tenant_id")
    request_id = detail.get("request_id", "unknown")

    log.bind(request_id=request_id, tenant_id=tenant_id)
    log.info("Router invoked", detail_type=detail_type)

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

        # Step 4: Business logic - look up tenant config
        config = get_tenant_config(tenant_id)
        tenant_name = config.get("tenant_name", tenant_id)
        tier = config.get("tier", "basic")
        fraud_required = config.get("fraud_check_required", False)

        log.info(
            "Tenant config loaded",
            tenant_name=tenant_name,
            tier=tier,
            fraud_required=fraud_required,
        )

        # Step 5: Build routing plan using adapters
        events_to_publish = []
        routing_plan = []
        adapters_used = []

        if fraud_required:
            fraud_payload = {
                "tenant_id": tenant_id,
                "tenant_name": tenant_name,
                "tier": tier,
                "model_id": config.get("model_id", "claude-sonnet"),
                "confidence_threshold": str(config.get("confidence_threshold", "0.85")),
                "claim_data": detail.get("claim_data", {}),
                "request_id": request_id,
                "routed_at": datetime.utcnow().isoformat(),
            }
            entry = _dispatch_to_agent("fraud-detection", "FraudCheckRequested", fraud_payload, config)
            events_to_publish.append(entry)
            routing_plan.append("FraudCheckRequested")
            service_config = config.get("service_config", {})
            adapters_used.append(f"fraud-detection:{service_config.get('fraud-detection', 'lambda')}")

        claims_payload = {
            "tenant_id": tenant_id,
            "tenant_name": tenant_name,
            "tier": tier,
            "model_id": config.get("model_id", "claude-sonnet"),
            "auto_adjudicate": config.get("auto_adjudicate", False),
            "confidence_threshold": str(config.get("confidence_threshold", "0.85")),
            "fraud_check_pending": fraud_required,
            "claim_data": detail.get("claim_data", {}),
            "request_id": request_id,
            "routed_at": datetime.utcnow().isoformat(),
        }
        entry = _dispatch_to_agent("claims-processing", "ClaimsProcessingRequested", claims_payload, config)
        events_to_publish.append(entry)
        routing_plan.append("ClaimsProcessingRequested")
        service_config = config.get("service_config", {})
        adapters_used.append(f"claims-processing:{service_config.get('claims-processing', 'lambda')}")

        # Step 6: Publish events with retry
        response = retry_with_backoff(
            lambda: events_client.put_events(Entries=events_to_publish)
        )
        failed = response.get("FailedEntryCount", 0)

        duration_ms = (time.time() - start_time) * 1000

        log.info(
            "Routing complete",
            events_published=len(events_to_publish),
            failed_count=failed,
            routing_plan=routing_plan,
            adapters_used=adapters_used,
            duration_ms=round(duration_ms, 1),
        )

        # Metrics
        log.metric("events_routed", len(events_to_publish), tenant=tenant_id, tier=tier)
        log.metric("routing_duration_ms", round(duration_ms, 1), unit="Milliseconds", tenant=tenant_id)
        for adapter_info in adapters_used:
            agent, adapter_type = adapter_info.split(":")
            log.metric("adapter_type_used", 1, adapter=adapter_type, agent=agent, tenant=tenant_id)

        # Audit trail
        audit.record(request_id, detail_type, "SUCCESS", duration_ms=duration_ms, metadata={
            "routing_plan": routing_plan,
            "adapters_used": adapters_used,
            "tenant_tier": tier,
        })

        return {
            "statusCode": 200,
            "body": json.dumps({
                "tenant_id": tenant_id,
                "events_published": len(events_to_publish),
                "failed_count": failed,
                "routing_plan": routing_plan,
            }),
        }

    except Exception as e:
        duration_ms = (time.time() - start_time) * 1000
        log.error("Router failed", error=str(e), error_type=type(e).__name__)
        send_to_dlq(event, e, FUNCTION_NAME)
        audit.record(request_id, detail_type, "FAILED", duration_ms=duration_ms, metadata={
            "error": str(e),
            "error_type": type(e).__name__,
        })
        return {"statusCode": 500, "body": str(e)}
