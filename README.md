# Multi-Tenant EventBridge Demo: Insurance AI SaaS

A complete, runnable demo of the **EventBridge + DynamoDB Config + Lambda routing** pattern for multi-tenant AI services, running entirely on your laptop with LocalStack. Features an adapter pattern for pluggable backends, reliability patterns, and structured observability.

## Architecture

```
┌─────────────┐     ┌──────────────────┐     ┌─────────────────┐     ┌──────────────────┐
│  Insurer A   │     │                  │     │  Router Lambda   │     │  Claims Agent    │
│  Insurer B   │────▶│  EventBridge     │────▶│  (config lookup  │────▶│  Fraud Agent     │
│  Insurer C   │     │  (shared bus)    │     │   + adapter      │     │  (per-tenant     │
│  Insurer N   │     │                  │     │   dispatch)      │     │   model config)  │
└─────────────┘     └──────────────────┘     └────────┬─────────┘     └────────┬─────────┘
                           │                          │                        │
                    ┌──────▼──────┐            ┌──────▼──────┐         ┌──────▼──────────┐
                    │ Catch-All   │            │  DynamoDB    │         │  Notification    │
                    │ Audit Queue │            │  TenantConfig│         │  Lambda → SQS    │
                    └─────────────┘            └─────────────┘         └──────┬───────────┘
                                                                              │
                                                                   ┌──────────▼───────────┐
                                                                   │ Checkpoint Evaluator  │
                                                                   │ (tenant checkpoint    │
                                                                   │  rules from DynamoDB) │
                                                                   └──────────┬────────────┘
                                                                              │
                                                              ┌───────────────┼───────────────┐
                                                              ▼               ▼               ▼
                                                    SubrogationIdentified  TotalLoss   HighValueEscalation
                                                              │
                                                    ┌─────────▼──────────┐
                                                    │ Subrogation Handler│
                                                    │ → SQS + Event     │
                                                    └────────────────────┘
```

**Key Patterns:**

- **Config-driven routing:** EventBridge rules are *generic* (match by event type). Tenant-specific routing is done by Lambda at runtime using config from DynamoDB. Adding a tenant = writing a DynamoDB record (no infra changes).
- **Adapter pattern:** Per-tenant backend selection (Lambda/SageMaker/AgentCore) via `service_config` in DynamoDB. Swap backends without code changes.
- **AI Checkpoint pattern:** Per-tenant `checkpoint_rules` in DynamoDB drive a `checkpoint-evaluator` Lambda that inspects AI agent outputs and publishes checkpoint events (e.g., `SubrogationIdentified`, `HighValueClaimEscalation`). Adding a new checkpoint = add a rule to tenant config. Adding a new subscriber = add an EventBridge rule + Lambda/SQS.
- **Reliability:** Event validation, idempotency (DynamoDB conditional puts), retry with exponential backoff, DLQ routing, poison pill detection.
- **Observability:** Structured JSON logging with correlation IDs, event audit trail in DynamoDB, metrics emission, real-time watcher scripts.

## Prerequisites

- **Docker** and **Docker Compose** installed
- **AWS CLI v2** installed
- **`awslocal`** wrapper (optional but recommended):
  ```bash
  pip install awscli-local
  ```
  Or just use: `aws --endpoint-url=http://localhost:4566`

## Quick Start

### 1. Start LocalStack

```bash
docker compose up -d
```

Wait ~30 seconds for LocalStack to start and the init scripts to run.

### 2. Verify Setup

```bash
chmod +x *.sh scripts/*.sh
./inspect.sh
```

You should see: 3 tenants with `service_config` + `checkpoint_rules`, 7 EventBridge rules, 6 Lambda functions, 6 SQS queues, 3 DynamoDB tables.

### 3. Multi-Terminal Demo (Recommended)

Open 4 terminal windows and run `./scripts/demo.sh` for the full guide, or:

```bash
# Terminal 1: Watch all EventBridge events in real-time
./scripts/watch-events.sh

# Terminal 2: Watch structured Lambda logs
./scripts/watch-logs.sh

# Terminal 3: Watch tenant results and DLQ
./scripts/watch-results.sh

# Terminal 4: Send events (command pane)
./send-event.sh insurer-a           # Basic: no fraud, auto-approve
./send-event.sh insurer-b           # Premium: fraud check + claims
./send-event.sh insurer-c 75000     # Enterprise: AgentCore adapter, high-value
```

### 4. Dynamic Config Changes

```bash
# Turn ON fraud checking for Insurer A (was OFF)
./update-config.sh insurer-a fraud_check_required true
./send-event.sh insurer-a  # Now includes fraud check in the flow

# Switch Insurer A to SageMaker adapter
./update-config.sh insurer-a service_type claims-processing:sagemaker
./send-event.sh insurer-a  # Check logs for SageMaker adapter stub

# Enable auto-adjudication for Insurer B
./update-config.sh insurer-b auto_adjudicate true
```

### 5. Query Audit Trail

```bash
# Get the request_id from send-event.sh output, then:
./scripts/query-audit.sh req-1234567890-42
```

## What Each Component Does

| Component | Role | Production Equivalent |
|-----------|------|----------------------|
| `insurance-ai-bus` | Shared EventBridge bus | Same (custom event bus) |
| `router` Lambda | Config lookup + adapter dispatch | Same + ElastiCache |
| `claims-agent` Lambda | Simulates AI claims processing | Bedrock Agent / SageMaker |
| `fraud-agent` Lambda | Simulates AI fraud detection | Bedrock Agent / Custom ML |
| `notification` Lambda | Routes results to tenant's channel | SES / API Destinations / SNS |
| `TenantConfig` DynamoDB | Per-tenant config + service_config | Same + DynamoDB Streams |
| `EventIdempotency` DynamoDB | Exactly-once processing | Same (with TTL) |
| `EventAuditTrail` DynamoDB | Event lifecycle tracking | Same + CloudWatch |
| `checkpoint-evaluator` Lambda | Evaluates tenant checkpoint rules against AI output | Same + Step Functions |
| `subrogation-handler` Lambda | Sample checkpoint subscriber (creates subrogation cases) | Real subrogation workflow |
| `shared/reliability.py` | Validation, retry, DLQ, idempotency | Lambda Powertools |
| `shared/observability.py` | Structured logging, audit trail | Lambda Powertools + X-Ray |
| `router/adapters.py` | Backend adapter pattern | Full SageMaker/AgentCore SDK |
| SQS queues | Notification targets + DLQ + audit + subrogation | Webhook / Email / Cross-account EB |

## Demo Scripts

| Script | Purpose |
|--------|---------|
| `scripts/watch-events.sh` | Real-time EventBridge event stream (color-coded) |
| `scripts/watch-logs.sh` | Structured Lambda log stream (color-coded by function) |
| `scripts/watch-results.sh` | Tenant results + DLQ watcher (color-coded decisions) |
| `scripts/demo.sh` | 4-terminal demo guide with scenarios |
| `scripts/query-audit.sh` | Query full event lifecycle by request_id |

## Exercises

### Exercise 1: Add a New Tenant
Add "Insurer D" with fraud detection ON, auto-adjudicate ON, using model "claude-haiku":
```bash
awslocal dynamodb put-item --table-name TenantConfig --item '{
  "tenant_id": {"S": "insurer-d"},
  "tenant_name": {"S": "QuickClaim Direct"},
  "tier": {"S": "basic"},
  "agents_enabled": {"L": [{"S": "claims-processing"}, {"S": "fraud-detection"}]},
  "fraud_check_required": {"BOOL": true},
  "confidence_threshold": {"N": "0.80"},
  "auto_adjudicate": {"BOOL": true},
  "model_id": {"S": "claude-haiku"},
  "notification_channel": {"S": "sqs"},
  "notification_target": {"S": "insurer-d-results"},
  "service_config": {"M": {
    "claims-processing": {"S": "lambda"},
    "fraud-detection": {"S": "lambda"}
  }}
}'
awslocal sqs create-queue --queue-name insurer-d-results
./send-event.sh insurer-d
```
**No Lambda changes. No EventBridge rule changes. Just config.**

### Exercise 2: Observe Different Routing Paths
Send events for all tenants and compare across terminals:
```bash
./send-event.sh insurer-a  # Claims only (lambda adapter)
./send-event.sh insurer-b  # Fraud + Claims (lambda adapter)
./send-event.sh insurer-c  # Fraud + Claims (agentcore adapter - see logs)
```

### Exercise 3: Test Error Handling
```bash
# Unknown tenant → DLQ
./send-event.sh nonexistent-tenant

# Watch Terminal 3 (results) for DLQ entry
```

### Exercise 4: Switch Adapters at Runtime
```bash
# Switch insurer-a from lambda to sagemaker adapter
./update-config.sh insurer-a service_type claims-processing:sagemaker
./send-event.sh insurer-a
# Check Terminal 2 (logs) for "SageMaker adapter invoked (stub)"
```

### Exercise 5: AI Checkpoint Pattern
```bash
# Enterprise tenant with all checkpoints — high-value claim
./send-event.sh insurer-c 75000
# Watch Terminal 1: TotalLossDetected + HighValueClaimEscalation guaranteed
# SubrogationIdentified (30% chance) → SubrogationCaseCreated in Terminal 3

# Basic tenant with NO checkpoints
./send-event.sh insurer-a
# Watch Terminal 1: No checkpoint events (insurer-a has empty checkpoint_rules)
```

### Exercise 6: Add Checkpoints at Runtime
```bash
# Add subrogation checkpoint to insurer-a
awslocal dynamodb update-item --table-name TenantConfig \
  --key '{"tenant_id": {"S": "insurer-a"}}' \
  --update-expression "SET checkpoint_rules = :cr" \
  --expression-attribute-values '{
    ":cr": {"M": {
      "subrogation_check": {"M": {
        "enabled": {"BOOL": true},
        "source_events": {"L": [{"S": "ClaimProcessed"}]},
        "field": {"S": "predictions.subrogation_possible"},
        "operator": {"S": "equals"},
        "value": {"S": "true"},
        "emit_event": {"S": "SubrogationIdentified"}
      }}
    }}
  }'
./send-event.sh insurer-a
# Now insurer-a fires SubrogationIdentified checkpoints (30% chance)
```

## Cleanup

```bash
docker compose down -v
```

## Next Steps (Production)

To evolve this demo into a production architecture:

1. **Replace adapter stubs** with real SageMaker/AgentCore SDK calls
2. **Replace SQS targets** with API Destinations (webhooks), SES (email), or cross-account EventBridge
3. **Add Step Functions** between Router and Agents for sequential orchestration
4. **Add Bedrock Guardrails** per tenant using guardrail IDs in config
5. **Add ElastiCache** for config caching across Lambda invocations
6. **Add DynamoDB Streams** → Lambda to invalidate config cache on changes
7. **Add CloudWatch dashboards** with per-tenant metrics dimensions
8. **Add API Gateway + Cognito** for real tenant authentication
9. **Replace shared modules** with AWS Lambda Powertools for production-grade observability
10. **Add TTL** to EventIdempotency table for automatic cleanup
