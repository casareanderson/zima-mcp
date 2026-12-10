#!/usr/bin/env bash
# Follows docs/SETUP.md on a GitHub runner. The runner plays both parts: it is the computer running
# the AI client AND the "ZimaBlade" (SSH to localhost, Docker without sudo, a real nginx container).
# Steps 2-4 of the guide are proven here; ZimaOS specifics and client config files are not (see SETUP.md).
set -euo pipefail
say() { printf '\n== %s\n' "$*"; }
fail() { echo "SETUP-CHECK FAILED: $*" >&2; [ -n "${GITHUB_ACTIONS:-}" ] && echo "::error::SETUP-CHECK FAILED: $*"; exit 1; }
# Any other failing command: name the line, so the cause shows in the run's annotations without reading the log.
trap 'rc=$?; echo "SETUP-CHECK FAILED at line $LINENO (exit $rc): $BASH_COMMAND" >&2; [ -n "${GITHUB_ACTIONS:-}" ] && echo "::error::SETUP-CHECK FAILED at line $LINENO (exit $rc): $BASH_COMMAND"' ERR

say "stand-in box: sshd + a key that logs in without a password (guide step 2)"
if ! command -v sshd >/dev/null; then sudo apt-get update -qq && sudo apt-get install -y -qq openssh-server; fi
sudo mkdir -p /run/sshd && (sudo systemctl start ssh 2>/dev/null || sudo /usr/sbin/sshd)
mkdir -p ~/.ssh && chmod 700 ~/.ssh
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -f ~/.ssh/id_ed25519 -N ""
cat ~/.ssh/id_ed25519.pub >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$USER@localhost" docker ps >/dev/null \
  || fail "ssh + docker without a password did not work"
docker rm -f demo-web >/dev/null 2>&1 || true
docker run -d --name demo-web nginx:alpine >/dev/null

say "install (guide step 3) - from this checkout so CI tests the commit, not main"
# The runner image ships a shared, group-writable /opt/pipx, which current pipx refuses to install into.
# Use a pipx home only this user can change (what a real user's ~/.local already is).
export PIPX_HOME="$HOME/.local/share/pipx" PIPX_BIN_DIR="$HOME/.local/bin"
mkdir -p "$PIPX_HOME" "$PIPX_BIN_DIR" && chmod 700 "$PIPX_HOME"
python3 -m pip install -q pipx && python3 -m pipx ensurepath >/dev/null
python3 -m pipx install --force . >/tmp/pipx-install.log 2>&1 \
  || fail "pipx install: $(tail -c 800 /tmp/pipx-install.log | tr '\n' ' ')"
export PATH="$HOME/.local/bin:$PATH"
n=$(zima-mcp --list-tools | wc -l); [ "$n" -eq 7 ] || fail "expected 7 tools, got $n"

say "try it from the terminal (guide step 4)"
export ZIMA_HOST=localhost ZIMA_USER="$USER" ZIMA_RESTART_ALLOWLIST=demo-web
zima-mcp --call zima_load | grep -q "load average" || fail "zima_load"
zima-mcp --call zima_docker_ps | grep -q demo-web || fail "zima_docker_ps did not list demo-web"
zima-mcp --call zima_docker_stats | grep -q demo-web || fail "zima_docker_stats"
zima-mcp --call zima_disk | grep -q Filesystem || fail "zima_disk"
zima-mcp --call zima_container_logs --arg container=demo-web --arg lines=5 >/dev/null || fail "logs"

say "the safety net (guide step 6)"
zima-mcp --call zima_restart_container --arg container=demo-web | grep -q '"restarted": "demo-web"' || fail "allowlisted restart"
zima-mcp --call zima_restart_container --arg container=reverse-proxy | grep -q "not in the restart allowlist" || fail "allowlist"
zima-mcp --call zima_container_logs --arg 'container=--help' | grep -q "must be a Docker container name" || fail "name check"

say "a real MCP client over stdio"
# anyio comes with mcp, so the venv already has everything the client below needs.
"$(python3 -m pipx environment --value PIPX_LOCAL_VENVS)/zima-mcp/bin/python" - <<'PY'
import asyncio, os
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
async def main():
    p = StdioServerParameters(command="zima-mcp", args=[], env=dict(os.environ))
    async with stdio_client(p) as (r, w):
        async with ClientSession(r, w) as s:
            await s.initialize()
            assert len((await s.list_tools()).tools) == 7
            out = (await s.call_tool("zima_docker_ps", {})).content[0].text
            assert "demo-web" in out, out
asyncio.run(main())
print("MCP stdio session OK")
PY

say "dedicated key locked to the dispatcher, host key pinned (guide steps 7a + 7b)"
# A second key for zima-mcp only. sshd runs scripts/zima-mcp-dispatch.sh for it, whatever the client asks.
DKEY="$HOME/.ssh/zima_mcp_ed25519"
rm -f "$DKEY" "$DKEY.pub" && ssh-keygen -q -t ed25519 -f "$DKEY" -N "" -C zima-mcp
install -m 755 scripts/zima-mcp-dispatch.sh "$HOME/zima-mcp-dispatch.sh"
printf 'restrict,from="127.0.0.1,::1",command="%s --restart-allow demo-web" %s\n' \
  "$HOME/zima-mcp-dispatch.sh" "$(cat "$DKEY.pub")" >> ~/.ssh/authorized_keys
# Pin the host key (step 7a): only this file is trusted, the global known_hosts is ignored.
KH="$HOME/.ssh/zima_mcp_known_hosts"
ssh-keyscan -t ed25519 localhost 2>/dev/null > "$KH"
[ -s "$KH" ] || fail "ssh-keyscan returned no host key"
# Fresh state dir so the rate limit from the restart above does not block the one below.
export ZIMA_SSH_KEY="$DKEY" ZIMA_SSH_KNOWN_HOSTS="$KH" XDG_STATE_HOME="$HOME/.zima-mcp-dispatch-state"
rm -rf "$XDG_STATE_HOME"

say "the same tool calls, now through the dispatcher"
zima-mcp --call zima_load | grep -q "load average" || fail "dispatch: zima_load"
zima-mcp --call zima_top --arg count=5 | grep -q PID || fail "dispatch: zima_top"
zima-mcp --call zima_docker_ps | grep -q demo-web || fail "dispatch: zima_docker_ps"
zima-mcp --call zima_docker_stats | grep -q demo-web || fail "dispatch: zima_docker_stats"
zima-mcp --call zima_disk | grep -q Filesystem || fail "dispatch: zima_disk"
zima-mcp --call zima_container_logs --arg container=demo-web --arg lines=200 | grep -q docker-entrypoint || fail "dispatch: logs"
zima-mcp --call zima_restart_container --arg container=demo-web | grep -q '"restarted": "demo-web"' \
  || fail "dispatch: allowlisted restart"
[ "$(stat -c %a "$XDG_STATE_HOME/zima-mcp/audit.log")" = 600 ] || fail "audit.log is not mode 600"

say "the dispatcher refuses everything else (raw ssh with the dispatcher key)"
dssh() { ssh -T -i "$DKEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes \
  -o UserKnownHostsFile="$KH" -o GlobalKnownHostsFile=/dev/null "$USER@localhost" "$@" 2>&1; }
refused() {  # $1 = label, rest = remote command. Must exit 126, say "refused", and never run id.
  local label=$1; shift
  local out rc=0
  out=$(dssh "$@" </dev/null) || rc=$?
  [ "$rc" -eq 126 ] || fail "$label: expected exit 126, got $rc: $out"
  printf '%s' "$out" | grep -q "zima-mcp-dispatch: refused" || fail "$label: no refusal message: $out"
  if printf '%s' "$out" | grep -q "uid="; then fail "$label: injected command ran: $out"; fi
  echo "refused as expected: $label"
}
refused "restart + ; id"      'docker restart demo-web; id'
refused "restart non-allowed" 'docker restart other-container'
refused "plain id"            'id'
refused "logs + && id"        'docker logs --tail 5 demo-web && id 2>&1'
# shellcheck disable=SC2016  # the $(id) must reach the box unexpanded
refused "ps + \$(id)"         'docker ps --format "$(id)"'
refused "interactive login"
docker ps --format '{{.Names}}' | grep -qx demo-web || fail "demo-web is not running after the checks"

docker rm -f demo-web >/dev/null
say "setup-check passed"
