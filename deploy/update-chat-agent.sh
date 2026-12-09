#!/bin/bash
# Update a running chat agent (ai.perennial.chat.<owner>) to this checkout, optionally add more Claude
# subscription tokens for failover, and restart it. Run as root:
#
#   sudo ~/perennial/deploy/update-chat-agent.sh esben [--tokens-from ~/.odin.env]
#
# --tokens-from FILE: the CLAUDE_CODE_OAUTH_TOKEN, CLAUDE_CODE_OAUTH_TOKEN_ALT and CLAUDE_CODE_OAUTH_TOKEN_<N> lines
# of FILE are added to the agent's ~/.perennial/chat.env after the token it already has (duplicates dropped). The
# chat host then fails over to the next account when one hits its limit (chat.py Tokens). Only give an agent the
# subscriptions of its own owner. Nothing is printed: no token, no key.
set -euo pipefail

OWNER="${1:?usage: update-chat-agent.sh <owner> [--tokens-from FILE]}"
TOKENS_FROM=""
if [ "${2:-}" = "--tokens-from" ]; then TOKENS_FROM="${3:?--tokens-from needs a file}"; fi
[ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }

AGENT="agent-$OWNER"
AHOME="/Users/$AGENT"
CFG="$AHOME/.perennial"
ENVF="$CFG/chat.env"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="ai.perennial.chat.$OWNER"
ROOT_MCP_SRC="${ROOT_MCP_SRC:-/Users/${SUDO_USER:-$USER}/juniper-root-mcp}"
id "$AGENT" >/dev/null 2>&1 || { echo "No user $AGENT. Run setup-chat-agent.sh first."; exit 1; }
[ -f "$ENVF" ] || { echo "No $ENVF. Run setup-chat-agent.sh first."; exit 1; }

# 1. Code: this checkout and the root MCP server (the agent cannot read the admin's home).
rsync -a --delete --exclude .venv --exclude __pycache__ --exclude .pytest_cache "$REPO/" "$AHOME/perennial/"
if [ -f "$ROOT_MCP_SRC/server.js" ] && [ -d "$ROOT_MCP_SRC/node_modules" ]; then
  rsync -a --delete --exclude '*.bak-*' "$ROOT_MCP_SRC/" "$AHOME/root-mcp/"
else
  echo "No root MCP server with node_modules at $ROOT_MCP_SRC; the agent keeps its copy."
fi
chown -R "$AGENT":staff "$AHOME/perennial" "$AHOME/root-mcp"
sudo -u "$AGENT" -H bash -lc 'cd ~/perennial && ~/.local/bin/uv sync --no-dev -q'

# 2. Tokens: keep the agent's own token first, then add the file's tokens in their order.
if [ -n "$TOKENS_FROM" ]; then
  [ -r "$TOKENS_FROM" ] || { echo "Cannot read $TOKENS_FROM."; exit 1; }
  /usr/bin/python3 - "$ENVF" "$TOKENS_FROM" <<'PY'
import re, sys
envf, src = sys.argv[1], sys.argv[2]
def tokens(path):
    vals = {}
    for line in open(path).read().splitlines():
        m = re.match(r"(CLAUDE_CODE_OAUTH_TOKEN(?:_ALT|_\d+)?)=(.*)", line.strip())
        if m and m.group(2).strip():
            vals[m.group(1)] = m.group(2).strip()
    order = ["CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN_ALT"] + sorted(
        (k for k in vals if re.fullmatch(r"CLAUDE_CODE_OAUTH_TOKEN_\d+", k)), key=lambda k: int(k.rsplit("_", 1)[1]))
    return [vals[k] for k in order if k in vals]
merged = []
for t in tokens(envf) + tokens(src):
    if t not in merged:
        merged.append(t)
rest = [l for l in open(envf).read().splitlines() if not re.match(r"CLAUDE_CODE_OAUTH_TOKEN(_ALT|_\d+)?=", l.strip())]
names = ["CLAUDE_CODE_OAUTH_TOKEN"] + [f"CLAUDE_CODE_OAUTH_TOKEN_{i}" for i in range(2, len(merged) + 1)]
with open(envf + ".tmp", "w") as f:
    f.write("\n".join(rest + [f"{n}={t}" for n, t in zip(names, merged)]) + "\n")
print(f"chat.env: {len(merged)} Claude account(s)")
PY
  mv "$ENVF.tmp" "$ENVF"
  chown "$AGENT":staff "$ENVF"
  chmod 600 "$ENVF"
fi

# 3. Restart.
launchctl kickstart -k "system/$LABEL"
echo "Restarted $LABEL. Log: /Users/Shared/perennial/logs/chat-$OWNER.log"
