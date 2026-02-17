#!/bin/bash
# =============================================================================
# Inspect the full state of the LocalStack EventBridge multi-tenant demo
# =============================================================================

echo ""
echo "============================================"
echo "  System State Inspector"
echo "============================================"

echo ""
echo "--- EVENT BUSES ---"
awslocal events list-event-buses --output table

echo ""
echo "--- RULES on insurance-ai-bus ---"
awslocal events list-rules --event-bus-name insurance-ai-bus \
  --query 'Rules[].{Name:Name, State:State}' --output table

echo ""
echo "--- RULE DETAILS (event patterns) ---"
for rule in $(awslocal events list-rules --event-bus-name insurance-ai-bus --query 'Rules[].Name' --output text); do
  echo ""
  echo "  Rule: $rule"
  echo "  Pattern: $(awslocal events describe-rule --name $rule --event-bus-name insurance-ai-bus --query 'EventPattern' --output text)"
  echo "  Targets:"
  awslocal events list-targets-by-rule --rule $rule --event-bus-name insurance-ai-bus \
    --query 'Targets[].{Id:Id, Arn:Arn}' --output table
done

echo ""
echo "--- DYNAMODB TABLES ---"
awslocal dynamodb list-tables --query 'TableNames' --output table

echo ""
echo "--- TABLE ITEM COUNTS ---"
for table in TenantConfig EventIdempotency EventAuditTrail; do
  count=$(awslocal dynamodb scan --table-name $table --select COUNT --query 'Count' --output text 2>/dev/null || echo "N/A")
  echo "  $table: $count items"
done

echo ""
echo "--- TENANT CONFIGS ---"
awslocal dynamodb scan --table-name TenantConfig \
  --query 'Items[].{
    ID: tenant_id.S,
    Name: tenant_name.S,
    Tier: tier.S,
    FraudCheck: fraud_check_required.BOOL,
    AutoAdj: auto_adjudicate.BOOL,
    Model: model_id.S,
    Threshold: confidence_threshold.N
  }' --output table

echo ""
echo "--- SERVICE CONFIG (Adapters) ---"
awslocal dynamodb scan --table-name TenantConfig --output json 2>/dev/null | python3 -c "
import sys, json
data = json.load(sys.stdin)
for item in data.get('Items', []):
    tid = item.get('tenant_id', {}).get('S', 'unknown')
    sc = item.get('service_config', {}).get('M', {})
    configs = {k: v.get('S', '?') for k, v in sc.items()}
    if configs:
        print(f'  {tid}: {configs}')
    else:
        print(f'  {tid}: (no service_config - defaults to lambda)')
" 2>/dev/null

echo ""
echo "--- CHECKPOINT RULES ---"
awslocal dynamodb scan --table-name TenantConfig --output json 2>/dev/null | python3 -c "
import sys, json
data = json.load(sys.stdin)
for item in data.get('Items', []):
    tid = item.get('tenant_id', {}).get('S', 'unknown')
    cr = item.get('checkpoint_rules', {}).get('M', {})
    if cr:
        rules = []
        for name, rule in cr.items():
            r = rule.get('M', {})
            enabled = r.get('enabled', {}).get('BOOL', False)
            emit = r.get('emit_event', {}).get('S', '?')
            if enabled:
                rules.append(f'{name} -> {emit}')
        if rules:
            print(f'  {tid}: {len(rules)} active rule(s)')
            for r in rules:
                print(f'    - {r}')
        else:
            print(f'  {tid}: (no active checkpoint rules)')
    else:
        print(f'  {tid}: (no checkpoint_rules configured)')
" 2>/dev/null

echo ""
echo "--- LAMBDA FUNCTIONS ---"
awslocal lambda list-functions --query 'Functions[].{Name:FunctionName, Runtime:Runtime, State:State}' --output table

echo ""
echo "--- SQS QUEUES ---"
for queue in $(awslocal sqs list-queues --query 'QueueUrls[]' --output text 2>/dev/null); do
  queue_name=$(echo $queue | rev | cut -d'/' -f1 | rev)
  count=$(awslocal sqs get-queue-attributes --queue-url $queue --attribute-names ApproximateNumberOfMessages --query 'Attributes.ApproximateNumberOfMessages' --output text 2>/dev/null)
  echo "  Queue: $queue_name  Messages: ${count:-0}"
done

echo ""
echo "============================================"
