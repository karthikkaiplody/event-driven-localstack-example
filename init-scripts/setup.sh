#!/bin/bash
# =============================================================================
# LocalStack EventBridge Multi-Tenant Insurance AI Demo
# This script runs automatically when LocalStack starts (mounted in ready.d)
# =============================================================================

set -e
echo "========================================="
echo "  Setting up Multi-Tenant EventBridge Demo"
echo "========================================="

REGION=us-east-1
ACCOUNT=000000000000

# -----------------------------------------------------------------------------
# 1. Create DynamoDB tables
# -----------------------------------------------------------------------------
echo "[1/9] Creating DynamoDB tables..."

awslocal dynamodb create-table \
  --table-name TenantConfig \
  --key-schema AttributeName=tenant_id,KeyType=HASH \
  --attribute-definitions AttributeName=tenant_id,AttributeType=S \
  --billing-mode PAY_PER_REQUEST

awslocal dynamodb create-table \
  --table-name EventIdempotency \
  --key-schema AttributeName=idempotency_key,KeyType=HASH \
  --attribute-definitions AttributeName=idempotency_key,AttributeType=S \
  --billing-mode PAY_PER_REQUEST

awslocal dynamodb create-table \
  --table-name EventAuditTrail \
  --key-schema AttributeName=request_id,KeyType=HASH AttributeName=event_key,KeyType=RANGE \
  --attribute-definitions AttributeName=request_id,AttributeType=S AttributeName=event_key,AttributeType=S \
  --billing-mode PAY_PER_REQUEST

# Seed tenant configs
echo "[2/9] Seeding tenant configurations..."

# Insurer A - Basic: Claims processing only, lambda adapters, no checkpoints
awslocal dynamodb put-item --table-name TenantConfig --item '{
  "tenant_id": {"S": "insurer-a"},
  "tenant_name": {"S": "Acme Insurance Co"},
  "tier": {"S": "basic"},
  "agents_enabled": {"L": [{"S": "claims-processing"}]},
  "fraud_check_required": {"BOOL": false},
  "confidence_threshold": {"N": "0.85"},
  "auto_adjudicate": {"BOOL": true},
  "model_id": {"S": "claude-sonnet"},
  "notification_channel": {"S": "sqs"},
  "notification_target": {"S": "insurer-a-results"},
  "service_config": {"M": {
    "claims-processing": {"S": "lambda"},
    "fraud-detection": {"S": "lambda"}
  }},
  "checkpoint_rules": {"M": {}}
}'

# Insurer B - Premium: Fraud + Claims, lambda adapters, subrogation + high-value checkpoints
awslocal dynamodb put-item --table-name TenantConfig --item '{
  "tenant_id": {"S": "insurer-b"},
  "tenant_name": {"S": "BrightShield Insurance"},
  "tier": {"S": "premium"},
  "agents_enabled": {"L": [{"S": "claims-processing"}, {"S": "fraud-detection"}]},
  "fraud_check_required": {"BOOL": true},
  "confidence_threshold": {"N": "0.92"},
  "auto_adjudicate": {"BOOL": false},
  "model_id": {"S": "claude-opus"},
  "notification_channel": {"S": "sqs"},
  "notification_target": {"S": "insurer-b-results"},
  "service_config": {"M": {
    "claims-processing": {"S": "lambda"},
    "fraud-detection": {"S": "lambda"}
  }},
  "checkpoint_rules": {"M": {
    "subrogation_check": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "predictions.subrogation_possible"},
      "operator": {"S": "equals"},
      "value": {"S": "true"},
      "emit_event": {"S": "SubrogationIdentified"}
    }},
    "high_value_escalation": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "result.claim_amount"},
      "operator": {"S": "greater_than"},
      "value": {"S": "50000"},
      "emit_event": {"S": "HighValueClaimEscalation"}
    }}
  }}
}'

# Insurer C - Enterprise: Full pipeline, agentcore adapters, all 4 checkpoint types
awslocal dynamodb put-item --table-name TenantConfig --item '{
  "tenant_id": {"S": "insurer-c"},
  "tenant_name": {"S": "GlobalGuard Enterprise"},
  "tier": {"S": "enterprise"},
  "agents_enabled": {"L": [{"S": "claims-processing"}, {"S": "fraud-detection"}, {"S": "document-idp"}]},
  "fraud_check_required": {"BOOL": true},
  "confidence_threshold": {"N": "0.95"},
  "auto_adjudicate": {"BOOL": false},
  "model_id": {"S": "custom-fine-tuned"},
  "notification_channel": {"S": "sqs"},
  "notification_target": {"S": "insurer-c-results"},
  "service_config": {"M": {
    "claims-processing": {"S": "agentcore"},
    "fraud-detection": {"S": "agentcore"}
  }},
  "checkpoint_rules": {"M": {
    "subrogation_check": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "predictions.subrogation_possible"},
      "operator": {"S": "equals"},
      "value": {"S": "true"},
      "emit_event": {"S": "SubrogationIdentified"}
    }},
    "total_loss_check": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "predictions.total_loss_likely"},
      "operator": {"S": "equals"},
      "value": {"S": "true"},
      "emit_event": {"S": "TotalLossDetected"}
    }},
    "bodily_injury_check": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "predictions.bodily_injury_detected"},
      "operator": {"S": "equals"},
      "value": {"S": "true"},
      "emit_event": {"S": "BodilyInjuryFlagged"}
    }},
    "high_value_escalation": {"M": {
      "enabled": {"BOOL": true},
      "source_events": {"L": [{"S": "ClaimProcessed"}]},
      "field": {"S": "result.claim_amount"},
      "operator": {"S": "greater_than"},
      "value": {"S": "50000"},
      "emit_event": {"S": "HighValueClaimEscalation"}
    }}
  }}
}'

# -----------------------------------------------------------------------------
# 2. Create SQS queues
# -----------------------------------------------------------------------------
echo "[3/9] Creating SQS queues..."
awslocal sqs create-queue --queue-name insurer-a-results
awslocal sqs create-queue --queue-name insurer-b-results
awslocal sqs create-queue --queue-name insurer-c-results
awslocal sqs create-queue --queue-name dead-letter-queue
awslocal sqs create-queue --queue-name event-audit-queue
awslocal sqs create-queue --queue-name subrogation-cases

# -----------------------------------------------------------------------------
# 3. Create custom EventBridge event bus
# -----------------------------------------------------------------------------
echo "[4/9] Creating custom EventBridge bus..."
awslocal events create-event-bus --name insurance-ai-bus

# -----------------------------------------------------------------------------
# 4. Create Lambda functions (with shared modules bundled)
# -----------------------------------------------------------------------------
echo "[5/9] Creating Lambda functions..."

# Copy shared modules into each Lambda directory before zipping
SHARED_DIR="/opt/lambdas/shared"
for func_dir in router claims-agent fraud-agent notification checkpoint-evaluator subrogation-handler; do
  FUNC_PATH="/opt/lambdas/${func_dir}"
  if [ -d "${FUNC_PATH}" ]; then
    # Copy shared modules into Lambda directory
    if [ -d "${SHARED_DIR}" ]; then
      cp ${SHARED_DIR}/*.py ${FUNC_PATH}/
    fi
    # Zip all Python files in the directory
    cd ${FUNC_PATH}
    zip -j /tmp/${func_dir}.zip *.py
    awslocal lambda create-function \
      --function-name ${func_dir} \
      --runtime python3.11 \
      --role arn:aws:iam::${ACCOUNT}:role/lambda-role \
      --handler handler.lambda_handler \
      --zip-file fileb:///tmp/${func_dir}.zip \
      --timeout 30 \
      --environment "Variables={REGION=${REGION}}"
    echo "  Created Lambda: ${func_dir}"
  fi
done

# Wait for lambdas to be active
sleep 3

# -----------------------------------------------------------------------------
# 5. Create EventBridge rules
# -----------------------------------------------------------------------------
echo "[6/9] Creating EventBridge rules..."

# Rule 1: Route ClaimsSubmitted events to Router Lambda
awslocal events put-rule \
  --name route-claims-submitted \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.saas"],
    "detail-type": ["ClaimsSubmitted"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-claims-submitted \
  --targets "Id=router-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:router"

# Rule 2: Route FraudCheckRequested to Fraud Agent
awslocal events put-rule \
  --name route-fraud-check \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.router"],
    "detail-type": ["FraudCheckRequested"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-fraud-check \
  --targets "Id=fraud-agent-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:fraud-agent"

# Rule 3: Route ClaimsProcessingRequested to Claims Agent
awslocal events put-rule \
  --name route-claims-processing \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.router"],
    "detail-type": ["ClaimsProcessingRequested"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-claims-processing \
  --targets "Id=claims-agent-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:claims-agent"

# Rule 4: Route results to Notification Lambda
awslocal events put-rule \
  --name route-notifications \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.claims-agent", "insuranceai.fraud-agent"],
    "detail-type": ["ClaimProcessed", "FraudCheckCompleted"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-notifications \
  --targets "Id=notification-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:notification"

# Rule 5: Catch-all audit rule - sends ALL events to audit queue
awslocal events put-rule \
  --name catch-all-audit \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": [{"prefix": "insuranceai."}]
  }' \
  --state ENABLED

AUDIT_QUEUE_ARN="arn:aws:sqs:${REGION}:${ACCOUNT}:event-audit-queue"
awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule catch-all-audit \
  --targets "Id=audit-queue-target,Arn=${AUDIT_QUEUE_ARN}"

# Rule 6: Route ClaimProcessed and FraudCheckCompleted to Checkpoint Evaluator
awslocal events put-rule \
  --name route-to-checkpoint-evaluator \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.claims-agent", "insuranceai.fraud-agent"],
    "detail-type": ["ClaimProcessed", "FraudCheckCompleted"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-to-checkpoint-evaluator \
  --targets "Id=checkpoint-evaluator-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:checkpoint-evaluator"

# Rule 7: Route SubrogationIdentified to Subrogation Handler
awslocal events put-rule \
  --name route-subrogation \
  --event-bus-name insurance-ai-bus \
  --event-pattern '{
    "source": ["insuranceai.checkpoint-evaluator"],
    "detail-type": ["SubrogationIdentified"]
  }' \
  --state ENABLED

awslocal events put-targets \
  --event-bus-name insurance-ai-bus \
  --rule route-subrogation \
  --targets "Id=subrogation-handler-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT}:function:subrogation-handler"

# Grant EventBridge permission to invoke Lambdas
for func in router claims-agent fraud-agent notification checkpoint-evaluator subrogation-handler; do
  awslocal lambda add-permission \
    --function-name ${func} \
    --statement-id eb-invoke-${func} \
    --action lambda:InvokeFunction \
    --principal events.amazonaws.com \
    --source-arn "arn:aws:events:${REGION}:${ACCOUNT}:rule/insurance-ai-bus/*" 2>/dev/null || true
done

# -----------------------------------------------------------------------------
# 6. Verify setup
# -----------------------------------------------------------------------------
echo "[7/9] Verifying setup..."
echo ""
echo "Event Buses:"
awslocal events list-event-buses --query 'EventBuses[].Name' --output table
echo ""
echo "Rules on insurance-ai-bus:"
awslocal events list-rules --event-bus-name insurance-ai-bus --query 'Rules[].Name' --output table
echo ""
echo "DynamoDB Tables:"
awslocal dynamodb list-tables --query 'TableNames' --output table
echo ""
echo "Tenant Configs:"
awslocal dynamodb scan --table-name TenantConfig --query 'Items[].{TenantID: tenant_id.S, Name: tenant_name.S, Tier: tier.S}' --output table

echo ""
echo "========================================="
echo "  Setup Complete! Ready to test."
echo "========================================="
echo ""
echo "Quick start:"
echo '  ./send-event.sh insurer-a          # Basic tier (no checkpoints)'
echo '  ./send-event.sh insurer-b          # Premium tier (subrogation + high-value checkpoints)'
echo '  ./send-event.sh insurer-c 75000    # Enterprise (all checkpoints), high-value'
echo ""
echo "Multi-terminal demo:"
echo '  Terminal 1: ./scripts/watch-events.sh'
echo '  Terminal 2: ./scripts/watch-logs.sh'
echo '  Terminal 3: ./scripts/watch-results.sh'
echo '  Terminal 4: ./send-event.sh insurer-a'
