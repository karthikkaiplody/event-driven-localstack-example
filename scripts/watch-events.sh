#!/bin/bash
# =============================================================================
# Watch Events - Real-time event stream from EventBridge catch-all audit queue
#
# Polls the event-audit-queue (which receives ALL events on insurance-ai-bus)
# and displays them color-coded by event type.
#
# Usage: ./scripts/watch-events.sh
# =============================================================================

# Colors
CYAN='\033[0;36m'
YELLOW='\033[0;33m'
GREEN='\033[0;32m'
MAGENTA='\033[0;35m'
RED='\033[0;31m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

QUEUE_URL="http://localhost:4566/000000000000/event-audit-queue"

echo -e "${BOLD}=========================================${NC}"
echo -e "${BOLD}  Event Stream Watcher${NC}"
echo -e "${BOLD}=========================================${NC}"
echo -e "${DIM}Polling event-audit-queue for all EventBridge events...${NC}"
echo -e "${DIM}Press Ctrl+C to stop${NC}"
echo ""

while true; do
  RESPONSE=$(awslocal sqs receive-message \
    --queue-url ${QUEUE_URL} \
    --max-number-of-messages 10 \
    --wait-time-seconds 5 2>/dev/null)

  if [ -z "$RESPONSE" ]; then
    continue
  fi

  MESSAGE_COUNT=$(echo "$RESPONSE" | python3 -c "
import sys, json
try:
    data = json.load(sys.stdin)
    msgs = data.get('Messages', [])
    print(len(msgs))
except:
    print(0)
" 2>/dev/null)

  if [ "$MESSAGE_COUNT" = "0" ] || [ -z "$MESSAGE_COUNT" ]; then
    continue
  fi

  echo "$RESPONSE" | python3 -c "
import sys, json
from datetime import datetime

data = json.load(sys.stdin)
for msg in data.get('Messages', []):
    try:
        body = json.loads(msg['Body'])
        source = body.get('source', 'unknown')
        detail_type = body.get('detail-type', 'unknown')
        detail = body.get('detail', {})
        if isinstance(detail, str):
            detail = json.loads(detail)
        tenant_id = detail.get('tenant_id', 'unknown')
        request_id = detail.get('request_id', 'unknown')
        ts = datetime.now().strftime('%H:%M:%S')

        # Color by event type
        colors = {
            'ClaimsSubmitted': '\033[0;36m',      # Cyan
            'FraudCheckRequested': '\033[0;33m',   # Yellow
            'FraudCheckCompleted': '\033[0;33m',   # Yellow
            'ClaimsProcessingRequested': '\033[0;32m',  # Green
            'ClaimProcessed': '\033[0;32m',        # Green
            'SubrogationIdentified': '\033[0;34m', # Blue
            'TotalLossDetected': '\033[0;31m',     # Red
            'BodilyInjuryFlagged': '\033[0;31m',   # Red
            'HighValueClaimEscalation': '\033[1;31m',  # Bold Red
            'SubrogationCaseCreated': '\033[0;34m', # Blue
        }
        color = colors.get(detail_type, '\033[0;35m')
        nc = '\033[0m'
        dim = '\033[2m'
        bold = '\033[1m'

        print(f'{dim}{ts}{nc} {color}{bold}{detail_type}{nc} {dim}|{nc} {tenant_id} {dim}|{nc} {request_id[:20]}', end='')

        # Show result data if present
        result = detail.get('result', {})
        checkpoint = detail.get('checkpoint_name', '')
        if checkpoint:
            matched = detail.get('matched_field', '')
            print(f' {dim}-> checkpoint:{nc}{checkpoint} {dim}({matched}){nc}', end='')
        elif result:
            if 'decision' in result:
                print(f' {dim}-> {nc}{result[\"decision\"]}', end='')
            elif 'recommendation' in result:
                print(f' {dim}-> {nc}{result[\"recommendation\"]}', end='')
            elif 'case_id' in result:
                print(f' {dim}-> case:{nc}{result[\"case_id\"]} {dim}recovery:{nc}{result.get(\"estimated_recovery\", \"?\")}', end='')
        print()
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
