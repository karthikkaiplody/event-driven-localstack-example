#!/bin/bash
# =============================================================================
# Watch Results - Poll tenant SQS result queues and DLQ for outcomes
#
# Usage:
#   ./scripts/watch-results.sh              # Watch all tenants + DLQ
#   ./scripts/watch-results.sh insurer-a    # Watch specific tenant + DLQ
#   ./scripts/watch-results.sh all          # Watch all tenants + DLQ
# =============================================================================

# Colors
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

TENANT_FILTER=${1:-"all"}
BASE_URL="http://localhost:4566/000000000000"

echo -e "${BOLD}=========================================${NC}"
echo -e "${BOLD}  Results Watcher${NC}"
echo -e "${BOLD}=========================================${NC}"

if [ "$TENANT_FILTER" = "all" ]; then
  QUEUES="insurer-a-results insurer-b-results insurer-c-results subrogation-cases dead-letter-queue"
  echo -e "${DIM}Watching all tenant queues + subrogation-cases + DLQ${NC}"
else
  QUEUES="${TENANT_FILTER}-results subrogation-cases dead-letter-queue"
  echo -e "${DIM}Watching ${TENANT_FILTER} + subrogation-cases + DLQ${NC}"
fi

echo -e "${DIM}Press Ctrl+C to stop${NC}"
echo ""

while true; do
  for queue in ${QUEUES}; do
    QUEUE_URL="${BASE_URL}/${queue}"
    RESPONSE=$(awslocal sqs receive-message \
      --queue-url ${QUEUE_URL} \
      --max-number-of-messages 10 \
      --wait-time-seconds 1 2>/dev/null)

    if [ -z "$RESPONSE" ]; then
      continue
    fi

    echo "$RESPONSE" | python3 -c "
import sys, json
from datetime import datetime

queue = '${queue}'
data = json.load(sys.stdin)
msgs = data.get('Messages', [])
if not msgs:
    sys.exit(0)

for msg in msgs:
    try:
        body = json.loads(msg['Body'])
        ts = datetime.now().strftime('%H:%M:%S')
        nc = '\033[0m'
        dim = '\033[2m'
        bold = '\033[1m'

        if queue == 'dead-letter-queue':
            # DLQ message
            error = body.get('error', 'unknown')
            func = body.get('function_name', 'unknown')
            orig = body.get('original_event', {})
            detail = orig.get('detail', {})
            if isinstance(detail, str):
                detail = json.loads(detail)
            tenant = detail.get('tenant_id', 'unknown')
            req = detail.get('request_id', 'unknown')
            print(f'{dim}{ts}{nc} \033[0;31m{bold}DLQ{nc} {dim}|{nc} func={func} tenant={tenant} req={req[:16]}')
            print(f'       \033[0;31merror: {error}{nc}')
        elif queue == 'subrogation-cases':
            # Subrogation case
            case_id = body.get('case_id', 'unknown')
            tenant = body.get('tenant_id', 'unknown')
            req = body.get('request_id', 'unknown')
            recovery = body.get('estimated_recovery', '?')
            priority = body.get('priority', '?')
            amount = body.get('claim_amount', '?')
            pcolor = '\033[0;31m' if priority == 'HIGH' else '\033[0;33m' if priority == 'MEDIUM' else nc
            print(f'{dim}{ts}{nc} \033[0;34m{bold}SUBROGATION{nc} {dim}|{nc} {tenant} {dim}|{nc} {req[:16]}')
            print(f'       Case: {bold}{case_id}{nc}  Priority: {pcolor}{bold}{priority}{nc}  Recovery: ${recovery}  Claim: ${amount}')
        else:
            # Normal result
            event_type = body.get('event_type', 'unknown')
            tenant = body.get('tenant_id', 'unknown')
            req = body.get('request_id', 'unknown')
            result = body.get('result', {})

            # Color by decision
            decision = result.get('decision', result.get('recommendation', ''))
            if decision in ('AUTO_APPROVED', 'CLEAR'):
                dcolor = '\033[0;32m'  # Green
            elif decision in ('MANUAL_REVIEW_REQUIRED', 'RECOMMENDED_APPROVE'):
                dcolor = '\033[0;33m'  # Yellow
            elif decision in ('FLAG_FOR_REVIEW',):
                dcolor = '\033[0;31m'  # Red
            else:
                dcolor = nc

            print(f'{dim}{ts}{nc} \033[0;36m{bold}{queue}{nc} {dim}|{nc} {event_type} {dim}|{nc} {tenant} {dim}|{nc} {req[:16]}')

            # Show scores and decisions
            if 'decision' in result:
                score = result.get('confidence_score', '')
                print(f'       Decision: {dcolor}{bold}{decision}{nc}  Confidence: {score}')
            elif 'recommendation' in result:
                score = result.get('fraud_score', '')
                indicators = result.get('indicators', [])
                print(f'       Recommendation: {dcolor}{bold}{decision}{nc}  Fraud Score: {score}')
                if indicators:
                    print(f'       Indicators: {\", \".join(indicators)}')
    except Exception as e:
        print(f'  [parse error: {e}]')
" 2>/dev/null

    # Delete processed messages
    echo "$RESPONSE" | python3 -c "
import sys, json, subprocess
data = json.load(sys.stdin)
for msg in data.get('Messages', []):
    receipt = msg.get('ReceiptHandle', '')
    if receipt:
        subprocess.run([
            'awslocal', 'sqs', 'delete-message',
            '--queue-url', '${QUEUE_URL}',
            '--receipt-handle', receipt
        ], capture_output=True)
" 2>/dev/null

  done

  sleep 1
done
