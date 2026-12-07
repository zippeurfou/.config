#!/usr/bin/env bash
set -euo pipefail

# opencode.json sets "protocol": "2026-07-28" for this server. With the default
# "auto", OpenCode 2.4.x waits only 5 s for its startup probe, and a slow start
# fails with "initialize handshake is not accepted". Revisit once a release
# includes https://github.com/anomalyco/opencode/pull/66595. The setting needs
# fastmcp 4+, so use "legacy" instead if fastmcp is ever downgraded.
# Pinned, OpenCode has no fallback, so a start slower than timeout.startup
# fails the server. Several sessions starting it at once took 32 to 34 s,
# hence a 90 s startup timeout there.

# Navigate to project directory
cd "/Users/mferradou/Projects/semantic-scholar-fastmcp-mcp-server"

# The server imports httpx, but fastmcp 4 and MCP SDK 2 moved to httpx2, so add
# httpx explicitly. fastmcp is pinned because an unpinned upgrade broke this.
# Don't follow uv's --from fastmcp-slim hint, since plain fastmcp-slim lacks
# the [client,server] extras.
uvx --from 'fastmcp==4.1.6' --with 'httpx>=0.24.0,<1' fastmcp run run.py
