#!/bin/bash
# =============================================================================
# Watch Logs - Real-time structured log stream from Lambda functions
#
# Tails docker logs and filters for structured JSON log lines,
# color-coded by function name.
#
# Usage: ./scripts/watch-logs.sh
# =============================================================================

# Colors
CYAN='\033[0;36m'
GREEN='\033[0;32m'
MAGENTA='\033[0;35m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

CONTAINER="localstack-eventbridge"

echo -e "${BOLD}=========================================${NC}"
echo -e "${BOLD}  Structured Log Watcher${NC}"
echo -e "${BOLD}=========================================${NC}"
echo -e "${DIM}Tailing Lambda logs from ${CONTAINER}...${NC}"
echo -e "${DIM}Press Ctrl+C to stop${NC}"
echo ""

docker logs -f ${CONTAINER} 2>&1 | while IFS= read -r line; do
  # Only process lines that look like structured JSON logs
  echo "$line" | python3 -c "
import sys, json

line = sys.stdin.readline().strip()
if '\"function\":' not in line and '\"level\":' not in line:
    sys.exit(0)

# Try to extract JSON from the line
try:
    # Find JSON object in the line
    start = line.index('{')
    json_str = line[start:]
    data = json.loads(json_str)
except (ValueError, json.JSONDecodeError):
    sys.exit(0)

func = data.get('function', 'unknown')
level = data.get('level', 'INFO')
message = data.get('message', '')
tenant = data.get('tenant_id', '')
request_id = data.get('request_id', '')
ts = data.get('timestamp', '')[:19]

# Color by function
func_colors = {
    'router': '\033[0;36m',        # Cyan
    'claims-agent': '\033[0;32m',  # Green
    'fraud-agent': '\033[0;35m',   # Magenta
    'notification': '\033[0;33m',  # Yellow
}
color = func_colors.get(func, '\033[0m')

# Level indicator
level_indicators = {
    'INFO': '\033[0;34m\u2139\033[0m',
    'WARN': '\033[0;33m\u26a0\033[0m',
    'ERROR': '\033[0;31m\u2717\033[0m',
    'METRIC': '\033[0;36m\u25c8\033[0m',
}
indicator = level_indicators.get(level, ' ')

nc = '\033[0m'
dim = '\033[2m'
bold = '\033[1m'

# Build output
parts = [f'{indicator} {color}{bold}{func:14s}{nc} {message}']
if tenant and tenant != 'unknown':
    parts.append(f'{dim}tenant={nc}{tenant}')
if request_id and request_id != 'unknown':
    parts.append(f'{dim}req={nc}{request_id[:16]}')

# Show extra fields for metrics
if level == 'METRIC':
    val = data.get('metric_value', '')
    unit = data.get('metric_unit', '')
    if val:
        parts.append(f'{dim}value={nc}{val}')

print(' '.join(parts))
" 2>/dev/null
done
