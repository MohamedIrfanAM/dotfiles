#!/bin/zsh -f
# headersHelper for the Forge MCP servers in ~/.mcp.json.
# Claude Code runs this when it connects and uses the JSON object printed on stdout as
# HTTP headers. Tokens come only from ~/.secrets.zsh, so rotating a token there is enough.
#
# Usage: mcp-headers.sh <server-name>
set -eu

source "$HOME/.secrets.zsh"

server="${1:-${CLAUDE_CODE_MCP_SERVER_NAME:-}}"

need() {
  local v
  for v in "$@"; do
    if [[ -z "${(P)v:-}" ]]; then
      print -u2 "mcp-headers: $v is not set in ~/.secrets.zsh (server: $server)"
      exit 1
    fi
  done
}

# Print a JSON object from alternating name/value arguments (python handles escaping).
emit() {
  /usr/bin/python3 -I -c 'import json,sys; a=sys.argv[1:]; print(json.dumps(dict(zip(a[::2], a[1::2]))))' "$@"
}

case "$server" in
  mowx-all)
    need FORGE_MOWX_TOKEN GITLAB_TOKEN JENKINS_URL JENKINS_USERNAME JENKINS_API_TOKEN \
         KONOM_USER_EMAIL KONOM_TOKEN
    emit Authorization "Bearer $FORGE_MOWX_TOKEN" \
         Private-Token "$GITLAB_TOKEN" \
         x-jenkins-url "$JENKINS_URL" \
         x-jenkins-username "$JENKINS_USERNAME" \
         x-jenkins-password "$JENKINS_API_TOKEN" \
         x-user-email "$KONOM_USER_EMAIL" \
         x-konom-token "$KONOM_TOKEN"
    ;;
  mowx-db)
    need FORGE_MOWX_TOKEN
    emit Authorization "Bearer $FORGE_MOWX_TOKEN"
    ;;
  mowx-sre-all)
    need FORGE_MOWX_SRE_TOKEN
    emit Authorization "Bearer $FORGE_MOWX_SRE_TOKEN"
    ;;
  youtrack)
    need YOUTRACK_TOKEN
    emit Authorization "Bearer $YOUTRACK_TOKEN"
    ;;
  *)
    print -u2 "mcp-headers: unknown server '$server'"
    exit 1
    ;;
esac
