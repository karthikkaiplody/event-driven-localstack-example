#!/bin/bash
# =============================================================================
# Send a test ClaimsSubmitted event for a specific tenant
# Usage: ./send-event.sh <tenant-id> [claim-amount]
#
# Examples:
#   ./send-event.sh insurer-a           # Basic tier, no fraud check
#   ./send-event.sh insurer-b           # Premium tier, fraud check enabled
#   ./send-event.sh insurer-c 75000     # Enterprise, high-value claim
# =============================================================================

# Colors
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

TENANT_ID=${1:-"insurer-a"}
CLAIM_AMOUNT=${2:-12500}
REQUEST_ID="req-$(date +%s)-$(( RANDOM % 1000 ))"

echo ""
echo -e "${BOLD}${CYAN}============================================${NC}"
echo -e "${BOLD}  Sending ClaimsSubmitted event${NC}"
echo -e "${BOLD}${CYAN}============================================${NC}"
echo -e "  Tenant:    ${GREEN}${TENANT_ID}${NC}"
echo -e "  Amount:    ${YELLOW}\$${CLAIM_AMOUNT}${NC}"
echo -e "  RequestID: ${BOLD}${REQUEST_ID}${NC}"
echo -e "${BOLD}${CYAN}============================================${NC}"
echo ""

awslocal events put-events --entries "[
  {
    \"Source\": \"insuranceai.saas\",
    \"DetailType\": \"ClaimsSubmitted\",
    \"EventBusName\": \"insurance-ai-bus\",
    \"Detail\": \"{\\\"tenant_id\\\": \\\"${TENANT_ID}\\\", \\\"request_id\\\": \\\"${REQUEST_ID}\\\", \\\"claim_data\\\": {\\\"amount\\\": ${CLAIM_AMOUNT}, \\\"policy_type\\\": \\\"auto\\\", \\\"description\\\": \\\"Vehicle collision claim\\\"}}\"
  }
]"

echo ""
echo -e "${GREEN}Event sent!${NC}"
echo ""
echo -e "${DIM}Track this request:${NC}"
echo -e "  ${DIM}Audit trail:${NC} ./scripts/query-audit.sh ${BOLD}${REQUEST_ID}${NC}"
echo -e "  ${DIM}Watch logs:${NC}  ./scripts/watch-logs.sh"
echo -e "  ${DIM}Watch results:${NC} ./scripts/watch-results.sh ${TENANT_ID}"
