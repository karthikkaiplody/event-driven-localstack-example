"""
Shared observability module for all Lambda functions.

Provides:
- StructuredLogger: JSON-formatted logging with correlation IDs
- AuditTrail: DynamoDB-backed event lifecycle tracking
"""

import json
import os
import time
import boto3
from datetime import datetime

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

_dynamodb_resource = None


def _get_dynamodb_resource():
    global _dynamodb_resource
    if _dynamodb_resource is None:
        _dynamodb_resource = boto3.resource("dynamodb", endpoint_url=ENDPOINT, region_name=REGION)
    return _dynamodb_resource


class StructuredLogger:
    """Emits single-line JSON logs with correlation context."""

    def __init__(self, function_name):
        self.function_name = function_name
        self.request_id = None
        self.tenant_id = None

    def bind(self, request_id=None, tenant_id=None):
        if request_id:
            self.request_id = request_id
        if tenant_id:
            self.tenant_id = tenant_id

    def _emit(self, level, message, **kwargs):
        entry = {
            "timestamp": datetime.utcnow().isoformat() + "Z",
            "level": level,
            "function": self.function_name,
            "request_id": self.request_id or "unknown",
            "tenant_id": self.tenant_id or "unknown",
            "message": message,
        }
        entry.update(kwargs)
        print(json.dumps(entry, default=str))

    def info(self, message, **kwargs):
        self._emit("INFO", message, **kwargs)

    def warn(self, message, **kwargs):
        self._emit("WARN", message, **kwargs)

    def error(self, message, **kwargs):
        self._emit("ERROR", message, **kwargs)

    def metric(self, metric_name, value, unit="Count", **dimensions):
        self._emit("METRIC", metric_name, metric_value=value, metric_unit=unit, **dimensions)


class AuditTrail:
    """Writes event lifecycle entries to EventAuditTrail DynamoDB table.

    Best-effort writes - never fails the Lambda.
    """

    def __init__(self, function_name):
        self.function_name = function_name
        self._table = None

    @property
    def table(self):
        if self._table is None:
            self._table = _get_dynamodb_resource().Table("EventAuditTrail")
        return self._table

    def record(self, request_id, detail_type, status, duration_ms=None, metadata=None):
        """Record an audit trail entry.

        Args:
            request_id: The event's request ID
            detail_type: The EventBridge detail-type
            status: Processing status (e.g. "SUCCESS", "FAILED", "SKIPPED")
            duration_ms: Processing duration in milliseconds
            metadata: Additional context dict
        """
        try:
            ts = datetime.utcnow().isoformat() + "Z"
            event_key = f"{ts}#{self.function_name}#{detail_type}"

            item = {
                "request_id": request_id,
                "event_key": event_key,
                "function_name": self.function_name,
                "detail_type": detail_type,
                "status": status,
                "timestamp": ts,
            }

            if duration_ms is not None:
                item["duration_ms"] = int(duration_ms)

            if metadata:
                # Convert non-string values for DynamoDB compatibility
                clean_metadata = {}
                for k, v in metadata.items():
                    if isinstance(v, (dict, list)):
                        clean_metadata[k] = json.dumps(v, default=str)
                    elif isinstance(v, float):
                        clean_metadata[k] = str(v)
                    else:
                        clean_metadata[k] = v
                item["metadata"] = clean_metadata

            self.table.put_item(Item=item)
        except Exception:
            pass  # Best-effort - never fail the Lambda
