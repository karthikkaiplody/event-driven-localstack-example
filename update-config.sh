#!/bin/bash
# =============================================================================
# Dynamically update a tenant's configuration at runtime
# This demonstrates how config changes take effect WITHOUT any redeployment
#
# Usage: ./update-config.sh <tenant-id> <field> <value>
#
# Examples:
#   ./update-config.sh insurer-a fraud_check_required true
#   ./update-config.sh insurer-a model_id claude-opus
#   ./update-config.sh insurer-b auto_adjudicate true
#   ./update-config.sh insurer-c confidence_threshold 0.80
#   ./update-config.sh insurer-a notification_target insurer-a-premium-results
#   ./update-config.sh insurer-a service_type claims-processing:sagemaker
# =============================================================================

# Colors
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

TENANT_ID=${1:-"insurer-a"}
FIELD=${2:-"fraud_check_required"}
VALUE=${3:-"true"}

echo ""
echo -e "${BOLD}${CYAN}============================================${NC}"
echo -e "${BOLD}  Updating Tenant Config (RUNTIME)${NC}"
echo -e "${BOLD}${CYAN}============================================${NC}"
echo -e "  Tenant: ${GREEN}${TENANT_ID}${NC}"
echo -e "  Field:  ${YELLOW}${FIELD}${NC}"
echo -e "  Value:  ${BOLD}${VALUE}${NC}"
echo -e "${BOLD}${CYAN}============================================${NC}"
echo ""

# Handle service_type updates (updates service_config map)
if [ "$FIELD" = "service_type" ]; then
  # Value format: agent-type:service-type (e.g., claims-processing:sagemaker)
  AGENT_TYPE=$(echo "$VALUE" | cut -d':' -f1)
  SERVICE_TYPE=$(echo "$VALUE" | cut -d':' -f2)

  echo -e "${DIM}Updating service_config.${AGENT_TYPE} = ${SERVICE_TYPE}${NC}"

  awslocal dynamodb update-item \
    --table-name TenantConfig \
    --key "{\"tenant_id\": {\"S\": \"${TENANT_ID}\"}}" \
    --update-expression "SET service_config.#agent = :stype" \
    --expression-attribute-names "{\"#agent\": \"${AGENT_TYPE}\"}" \
    --expression-attribute-values "{\":stype\": {\"S\": \"${SERVICE_TYPE}\"}}"

  echo ""
  echo -e "${GREEN}Updated!${NC} service_config.${AGENT_TYPE} = ${SERVICE_TYPE}"
  echo ""
  echo -e "${DIM}Current service config:${NC}"
  awslocal dynamodb get-item \
    --table-name TenantConfig \
    --key "{\"tenant_id\": {\"S\": \"${TENANT_ID}\"}}" \
    --projection-expression "service_config" \
    --output json | jq '.Item.service_config.M // {}' 2>/dev/null

  echo ""
  echo -e "Try: ${GREEN}./send-event.sh ${TENANT_ID}${NC} ${DIM}(check logs for adapter type)${NC}"
  exit 0
fi

# Determine DynamoDB attribute type
case "$FIELD" in
  fraud_check_required|auto_adjudicate)
    ATTR_TYPE="BOOL"
    EXPR_VALUE="{\"$ATTR_TYPE\": $VALUE}"
    ;;
  confidence_threshold)
    ATTR_TYPE="N"
    EXPR_VALUE="{\"$ATTR_TYPE\": \"$VALUE\"}"
    ;;
  *)
    ATTR_TYPE="S"
    EXPR_VALUE="{\"$ATTR_TYPE\": \"$VALUE\"}"
    ;;
esac

echo -e "${DIM}Before update:${NC}"
awslocal dynamodb get-item \
  --table-name TenantConfig \
  --key "{\"tenant_id\": {\"S\": \"${TENANT_ID}\"}}" \
  --projection-expression "${FIELD}" \
  --output json | jq '.Item'

awslocal dynamodb update-item \
  --table-name TenantConfig \
  --key "{\"tenant_id\": {\"S\": \"${TENANT_ID}\"}}" \
  --update-expression "SET #f = :v" \
  --expression-attribute-names "{\"#f\": \"${FIELD}\"}" \
  --expression-attribute-values "{\":v\": ${EXPR_VALUE}}"

echo ""
echo -e "${DIM}After update:${NC}"
awslocal dynamodb get-item \
  --table-name TenantConfig \
  --key "{\"tenant_id\": {\"S\": \"${TENANT_ID}\"}}" \
  --projection-expression "${FIELD}" \
  --output json | jq '.Item'

echo ""
echo -e "${GREEN}Config updated!${NC} Next event for ${BOLD}${TENANT_ID}${NC} will use the new config."
echo -e "Try: ${GREEN}./send-event.sh ${TENANT_ID}${NC}"
echo ""
echo -e "${DIM}NOTE: In production, this update would also publish a${NC}"
echo -e "${DIM}'TenantConfigUpdated' event to invalidate Lambda caches.${NC}"
