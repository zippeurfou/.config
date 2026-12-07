#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/keychain-helper.sh"

export SLACK_MCP_XOXC_TOKEN=$(get_credential "SLACK_MCP_XOXC_TOKEN" "op://Employee/SLACK_MCP_XOXC_TOKEN/credential")
export SLACK_MCP_XOXD_TOKEN=$(get_credential "SLACK_MCP_XOXD_TOKEN" "op://Employee/SLACK_MCP_XOXD_TOKEN/credential")
export SLACK_MCP_CUSTOM_TLS=1
export SLACK_MCP_USER_AGENT="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/139.0.0.0 Safari/537.36"

# Optional extra root CA, for networks that intercept TLS. The .pem stays out of git.
CA_FILE="$SCRIPT_DIR/certs/root-ca.pem"
CA_ARGS=()
if [[ -f "$CA_FILE" ]]; then
  CA_ARGS=(-v "$CA_FILE:/certs/root-ca.pem:ro" -e SLACK_MCP_SERVER_CA=/certs/root-ca.pem)
fi

docker run -i --rm \
  ${CA_ARGS[@]+"${CA_ARGS[@]}"} \
  -e SLACK_MCP_XOXC_TOKEN \
  -e SLACK_MCP_XOXD_TOKEN \
  -e SLACK_MCP_CUSTOM_TLS \
  -e SLACK_MCP_USER_AGENT \
  ghcr.io/korotovsky/slack-mcp-server:latest mcp-server --transport stdio
