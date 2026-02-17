"""
Shared reliability module for all Lambda functions.

Provides:
- Event validation by detail-type
- Idempotency via DynamoDB conditional writes
- DLQ routing for failed events
- Retry with exponential backoff for outbound AWS calls
- Poison pill detection based on attempt count
"""

import json
import os
import time
import boto3
from datetime import datetime, timedelta
from botocore.exceptions import ClientError

ENDPOINT = os.environ.get("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.environ.get("REGION", "us-east-1")

_sqs_client = None
_dynamodb_resource = None


def _get_sqs_client():
    global _sqs_client
    if _sqs_client is None:
        _sqs_client = boto3.client("sqs", endpoint_url=ENDPOINT, region_name=REGION)
    return _sqs_client


def _get_dynamodb_resource():
    global _dynamodb_resource
    if _dynamodb_resource is None:
        _dynamodb_resource = boto3.resource("dynamodb", endpoint_url=ENDPOINT, region_name=REGION)
    return _dynamodb_resource


# --- Event Validation ---

REQUIRED_FIELDS = {
    "ClaimsSubmitted": ["tenant_id", "request_id", "claim_data"],
    "FraudCheckRequested": ["tenant_id", "request_id", "claim_data"],
    "ClaimsProcessingRequested": ["tenant_id", "request_id", "claim_data"],
    "ClaimProcessed": ["tenant_id", "request_id", "result"],
    "FraudCheckCompleted": ["tenant_id", "request_id", "result"],
    "SubrogationIdentified": ["tenant_id", "request_id", "checkpoint_name"],
    "TotalLossDetected": ["tenant_id", "request_id", "checkpoint_name"],
    "BodilyInjuryFlagged": ["tenant_id", "request_id", "checkpoint_name"],
    "HighValueClaimEscalation": ["tenant_id", "request_id", "checkpoint_name"],
    "SubrogationCaseCreated": ["tenant_id", "request_id", "result"],
}


def validate_event(event):
    """Validate event has required fields for its detail-type.

    Returns (True, None) if valid, (False, error_message) if invalid.
    """
    detail_type = event.get("detail-type", "")
    detail = event.get("detail", {})

    if not detail_type:
        return False, "Missing detail-type"

    if not detail:
        return False, "Missing detail"

    required = REQUIRED_FIELDS.get(detail_type, [])
    missing = [f for f in required if f not in detail]

    if missing:
        return False, f"Missing required fields for {detail_type}: {', '.join(missing)}"

    return True, None


# --- Idempotency ---

class IdempotencyStore:
    """DynamoDB-backed idempotency check using conditional puts."""

    def __init__(self, ttl_minutes=60):
        self._table = None
        self.ttl_minutes = ttl_minutes

    @property
    def table(self):
        if self._table is None:
            self._table = _get_dynamodb_resource().Table("EventIdempotency")
        return self._table

    def _make_key(self, event):
        detail = event.get("detail", {})
        request_id = detail.get("request_id", "unknown")
        detail_type = event.get("detail-type", "unknown")
        return f"{request_id}:{detail_type}"

    def is_duplicate(self, event, function_name):
        """Check if this event has already been processed.

        Returns True if duplicate (should skip), False if new.
        """
        key = self._make_key(event)
        ttl = int((datetime.utcnow() + timedelta(minutes=self.ttl_minutes)).timestamp())

        try:
            self.table.put_item(
                Item={
                    "idempotency_key": key,
                    "function_name": function_name,
                    "processed_at": datetime.utcnow().isoformat(),
                    "ttl": ttl,
                },
                ConditionExpression="attribute_not_exists(idempotency_key)",
            )
            return False
        except ClientError as e:
            if e.response["Error"]["Code"] == "ConditionalCheckFailedException":
                return True
            raise


# --- DLQ Routing ---

def send_to_dlq(event, error, function_name):
    """Send a failed event to the dead-letter-queue with error context."""
    sqs = _get_sqs_client()
    queue_url = f"{ENDPOINT}/000000000000/dead-letter-queue"

    dlq_message = {
        "original_event": event,
        "error": str(error),
        "error_type": type(error).__name__,
        "function_name": function_name,
        "failed_at": datetime.utcnow().isoformat(),
    }

    try:
        sqs.send_message(
            QueueUrl=queue_url,
            MessageBody=json.dumps(dlq_message, default=str),
            MessageAttributes={
                "error_type": {"DataType": "String", "StringValue": type(error).__name__},
                "function_name": {"DataType": "String", "StringValue": function_name},
            },
        )
    except Exception:
        pass  # Best-effort DLQ send


# --- Retry with Backoff ---

def retry_with_backoff(func, max_retries=3, base_delay=0.5):
    """Execute func with exponential backoff on failure.

    Returns the result of func() on success.
    Raises the last exception after max_retries exhausted.
    """
    last_error = None
    for attempt in range(max_retries + 1):
        try:
            return func()
        except Exception as e:
            last_error = e
            if attempt < max_retries:
                delay = base_delay * (2 ** attempt)
                time.sleep(delay)
    raise last_error


# --- Poison Pill Detection ---

MAX_ATTEMPTS = 3


def check_poison_pill(event, function_name):
    """Check if an event has been retried too many times.

    Returns True if the event is a poison pill (should be DLQ'd), False otherwise.
    """
    detail = event.get("detail", {})
    attempt_count = detail.get("_attempt_count", 0)

    if attempt_count >= MAX_ATTEMPTS:
        error = Exception(f"Poison pill detected: {attempt_count} attempts for event in {function_name}")
        send_to_dlq(event, error, function_name)
        return True

    return False
