#!/bin/bash
# =============================================================================
# Demo Guide - 4-Terminal Insurance AI Event-Driven Demo
# =============================================================================

# Colors
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
MAGENTA='\033[0;35m'
RED='\033[0;31m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

echo -e "${BOLD}${CYAN}"
echo "  =============================================="
echo "   Insurance AI - Event-Driven Claims Processing"
echo "   Multi-Terminal Demo Guide"
echo "  =============================================="
echo -e "${NC}"

echo -e "${BOLD}TERMINAL LAYOUT:${NC}"
echo ""
echo -e "  ${CYAN}Terminal 1 (Event Stream):${NC}"
echo -e "    ${DIM}\$ ./scripts/watch-events.sh${NC}"
echo -e "    ${DIM}Shows all EventBridge events flowing through the system${NC}"
echo ""
echo -e "  ${GREEN}Terminal 2 (Lambda Logs):${NC}"
echo -e "    ${DIM}\$ ./scripts/watch-logs.sh${NC}"
echo -e "    ${DIM}Shows structured JSON logs from all Lambda functions${NC}"
echo ""
echo -e "  ${YELLOW}Terminal 3 (Results):${NC}"
echo -e "    ${DIM}\$ ./scripts/watch-results.sh${NC}"
echo -e "    ${DIM}Shows tenant notification results and DLQ entries${NC}"
echo ""
echo -e "  ${MAGENTA}Terminal 4 (Commands):${NC}"
echo -e "    ${DIM}Run the demo scenarios below${NC}"
echo ""

echo -e "${BOLD}${CYAN}DEMO SCENARIOS:${NC}"
echo ""

echo -e "${BOLD}1. Basic Tier - Simple Claim${NC}"
echo -e "   ${DIM}Insurer A: No fraud check, auto-adjudicate enabled${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-a${NC}"
echo -e "   ${DIM}Expected: ClaimsSubmitted -> ClaimsProcessingRequested -> ClaimProcessed -> Notification${NC}"
echo ""

echo -e "${BOLD}2. Premium Tier - Fraud + Claims${NC}"
echo -e "   ${DIM}Insurer B: Fraud check enabled, manual review only${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-b${NC}"
echo -e "   ${DIM}Expected: ClaimsSubmitted -> FraudCheckRequested + ClaimsProcessingRequested -> Results${NC}"
echo ""

echo -e "${BOLD}3. Enterprise Tier - High Value with AgentCore Adapter${NC}"
echo -e "   ${DIM}Insurer C: AgentCore adapter stubs visible in logs, \$75K claim${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-c 75000${NC}"
echo -e "   ${DIM}Expected: Same flow but with AgentCore adapter log entries${NC}"
echo ""

echo -e "${BOLD}4. Dynamic Config Change${NC}"
echo -e "   ${DIM}Enable fraud checking for Insurer A at runtime${NC}"
echo -e "   ${GREEN}\$ ./update-config.sh insurer-a fraud_check_required true${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-a${NC}"
echo -e "   ${DIM}Expected: Now includes FraudCheckRequested in the flow${NC}"
echo ""

echo -e "${BOLD}5. Adapter Switch${NC}"
echo -e "   ${DIM}Switch Insurer A to SageMaker adapter${NC}"
echo -e "   ${GREEN}\$ ./update-config.sh insurer-a service_type claims-processing:sagemaker${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-a${NC}"
echo -e "   ${DIM}Expected: SageMaker adapter stub visible in logs${NC}"
echo ""

echo -e "${BOLD}6. Error Handling - Unknown Tenant${NC}"
echo -e "   ${DIM}Send event for non-existent tenant${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh nonexistent-tenant${NC}"
echo -e "   ${DIM}Expected: Error in logs, event lands in DLQ (visible in Terminal 3)${NC}"
echo ""

echo -e "${BOLD}7. AI Checkpoint Pattern - Enterprise${NC}"
echo -e "   ${DIM}Insurer C: All 4 checkpoint types enabled, high-value claim${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-c 75000${NC}"
echo -e "   ${DIM}Expected: ClaimProcessed -> checkpoint-evaluator fires:${NC}"
echo -e "   ${DIM}  TotalLossDetected (>40K), HighValueClaimEscalation (>50K)${NC}"
echo -e "   ${DIM}  SubrogationIdentified (30% chance), BodilyInjuryFlagged (20% chance)${NC}"
echo -e "   ${DIM}  If SubrogationIdentified -> SubrogationCaseCreated (check Terminal 3)${NC}"
echo ""

echo -e "${BOLD}8. AI Checkpoint Pattern - Basic (No Checkpoints)${NC}"
echo -e "   ${DIM}Insurer A: No checkpoint rules configured${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-a${NC}"
echo -e "   ${DIM}Expected: Normal flow, NO checkpoint events in Terminal 1${NC}"
echo ""

echo -e "${BOLD}9. AI Checkpoint Pattern - Premium${NC}"
echo -e "   ${DIM}Insurer B: Subrogation + high-value checkpoints${NC}"
echo -e "   ${GREEN}\$ ./send-event.sh insurer-b 75000${NC}"
echo -e "   ${DIM}Expected: HighValueClaimEscalation fires, SubrogationIdentified (30% chance)${NC}"
echo ""

echo -e "${BOLD}10. Audit Trail Query${NC}"
echo -e "   ${DIM}Query the full lifecycle of a request${NC}"
echo -e "   ${GREEN}\$ ./scripts/query-audit.sh <request-id>${NC}"
echo -e "   ${DIM}Copy a request_id from Terminal 1 or Terminal 3${NC}"
echo ""

echo -e "${BOLD}${CYAN}CLEANUP:${NC}"
echo -e "   ${GREEN}\$ docker compose down -v${NC}"
