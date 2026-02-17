#!/bin/bash
# =============================================================================
# Query Audit Trail - Show full lifecycle of an event by request_id
#
# Usage: ./scripts/query-audit.sh <request-id>
# Example: ./scripts/query-audit.sh req-1234567890-42
# =============================================================================

# Colors
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

REQUEST_ID=${1}

if [ -z "$REQUEST_ID" ]; then
  echo -e "${RED}Usage: ./scripts/query-audit.sh <request-id>${NC}"
  echo -e "${DIM}Example: ./scripts/query-audit.sh req-1234567890-42${NC}"
  echo ""
  echo -e "${DIM}Recent request IDs in audit trail:${NC}"
  awslocal dynamodb scan --table-name EventAuditTrail \
    --projection-expression "request_id" \
    --max-items 10 2>/dev/null | python3 -c "
import sys, json
data = json.load(sys.stdin)
seen = set()
for item in data.get('Items', []):
    rid = item.get('request_id', {}).get('S', '')
    if rid and rid not in seen:
        seen.add(rid)
        print(f'  {rid}')
" 2>/dev/null
  exit 1
fi

echo -e "${BOLD}=========================================${NC}"
echo -e "${BOLD}  Audit Trail for: ${CYAN}${REQUEST_ID}${NC}"
echo -e "${BOLD}=========================================${NC}"
echo ""

RESULT=$(awslocal dynamodb query \
  --table-name EventAuditTrail \
  --key-condition-expression "request_id = :rid" \
  --expression-attribute-values "{\":rid\": {\"S\": \"${REQUEST_ID}\"}}" \
  --output json 2>/dev/null)

if [ -z "$RESULT" ]; then
  echo -e "${RED}No audit trail found for ${REQUEST_ID}${NC}"
  exit 1
fi

echo "$RESULT" | python3 -c "
import sys, json

data = json.load(sys.stdin)
items = data.get('Items', [])

if not items:
    print('\033[0;31mNo audit trail entries found.\033[0m')
    sys.exit(0)

nc = '\033[0m'
dim = '\033[2m'
bold = '\033[1m'

# Function colors
func_colors = {
    'router': '\033[0;36m',
    'claims-agent': '\033[0;32m',
    'fraud-agent': '\033[0;35m',
    'notification': '\033[0;33m',
}

status_colors = {
    'SUCCESS': '\033[0;32m',
    'FAILED': '\033[0;31m',
    'SKIPPED_DUPLICATE': '\033[0;33m',
}

print(f'{bold}Step  Function         Status            Duration  Detail Type{nc}')
print(f'{dim}{\"─\" * 80}{nc}')

for i, item in enumerate(items, 1):
    func = item.get('function_name', {}).get('S', 'unknown')
    status = item.get('status', {}).get('S', 'unknown')
    detail_type = item.get('detail_type', {}).get('S', 'unknown')
    duration = item.get('duration_ms', {}).get('N', '-')
    ts = item.get('timestamp', {}).get('S', '')[:19]

    fc = func_colors.get(func, nc)
    sc = status_colors.get(status, nc)

    dur_str = f'{float(duration):.0f}ms' if duration != '-' else '-'

    print(f'  {i}.   {fc}{bold}{func:16s}{nc} {sc}{status:18s}{nc} {dur_str:>8s}  {detail_type}')

    # Show metadata
    metadata = item.get('metadata', {}).get('M', {})
    if metadata:
        for key, val in metadata.items():
            v = val.get('S', val.get('N', val.get('BOOL', '')))
            print(f'       {dim}{key}: {v}{nc}')

print()
print(f'{bold}Total entries: {len(items)}{nc}')
" 2>/dev/null
