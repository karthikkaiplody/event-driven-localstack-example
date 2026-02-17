"""
Adapter pattern for routing events to different backend services.

Supports per-tenant backend selection via DynamoDB config:
- lambda (default): Publish event to EventBridge for Lambda processing
- sagemaker: Stub that logs SageMaker endpoint, falls back to EventBridge
- agentcore: Stub that logs AgentCore agent, falls back to EventBridge

Adapters are selected per agent type (claims-processing, fraud-detection)
based on the tenant's service_config map in DynamoDB.
"""

import json
import os
import boto3
from observability import StructuredLogger

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

_events_client = None


def _get_events_client():
    global _events_client
    if _events_client is None:
        _events_client = boto3.client("events", endpoint_url=ENDPOINT, region_name=REGION)
    return _events_client


log = StructuredLogger("router")


class LambdaEventBridgeAdapter:
    """Default adapter: publishes event to EventBridge for Lambda processing."""

    name = "lambda"

    def dispatch(self, detail_type, payload, tenant_config):
        entry = {
            "Source": "insuranceai.router",
            "DetailType": detail_type,
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps(payload, default=str),
        }
        return entry


class SageMakerAdapter:
    """Stub adapter: logs SageMaker invocation, falls back to EventBridge."""

    name = "sagemaker"

    def dispatch(self, detail_type, payload, tenant_config):
        endpoint_name = tenant_config.get("sagemaker_endpoint", "default-claims-endpoint")
        log.info(
            "SageMaker adapter invoked (stub)",
            adapter="sagemaker",
            sagemaker_endpoint=endpoint_name,
            detail_type=detail_type,
            tenant_id=payload.get("tenant_id"),
        )
        # Fall back to EventBridge for the demo
        entry = {
            "Source": "insuranceai.router",
            "DetailType": detail_type,
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps(payload, default=str),
        }
        return entry


class AgentCoreAdapter:
    """Stub adapter: logs AgentCore invocation, falls back to EventBridge."""

    name = "agentcore"

    def dispatch(self, detail_type, payload, tenant_config):
        agent_id = tenant_config.get("agentcore_agent_id", "default-agent-id")
        log.info(
            "AgentCore adapter invoked (stub)",
            adapter="agentcore",
            agentcore_agent_id=agent_id,
            detail_type=detail_type,
            tenant_id=payload.get("tenant_id"),
        )
        # Fall back to EventBridge for the demo
        entry = {
            "Source": "insuranceai.router",
            "DetailType": detail_type,
            "EventBusName": "insurance-ai-bus",
            "Detail": json.dumps(payload, default=str),
        }
        return entry


# Adapter registry
_ADAPTERS = {
    "lambda": LambdaEventBridgeAdapter(),
    "sagemaker": SageMakerAdapter(),
    "agentcore": AgentCoreAdapter(),
}


def get_adapter(service_type):
    """Look up adapter by service type. Defaults to lambda."""
    return _ADAPTERS.get(service_type, _ADAPTERS["lambda"])
