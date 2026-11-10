#!/usr/bin/env bash
set -euo pipefail

# Navigate to project directory
cd "/Users/mferradou/Projects/semantic-scholar-fastmcp-mcp-server"

# The server imports httpx, but fastmcp 4 and MCP SDK 2 moved to httpx2, so add
# httpx explicitly. fastmcp is pinned because an unpinned upgrade broke this.
# Don't follow uv's --from fastmcp-slim hint, since plain fastmcp-slim lacks
# the [client,server] extras.
uvx --from 'fastmcp==4.1.6' --with 'httpx>=0.24.0,<1' fastmcp run run.py
