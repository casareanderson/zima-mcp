# Setting up zima-mcp

This takes about 10 minutes. By the end, your AI assistant can check load, containers, disk and logs on your ZimaBlade, and restart the containers you choose.

**What CI proves and what it can't.** The steps marked ✅ are run on every change by [`scripts/setup-check.sh`](../scripts/setup-check.sh) on a GitHub runner, against a stand-in Docker host (SSH to localhost, a real `nginx` container). CI can't prove the ZimaOS-specific parts (your box's SSH settings, the `docker` group on ZimaOS) or your AI client's config file, because those live on your machines.

## 1. What you need

- A computer that runs your AI client (Claude Desktop, Claude Code, Cursor, or any client that runs MCP servers over stdio), with **Python 3.10 or newer** and the **`ssh`** command.
- A **ZimaBlade or any Linux box with Docker**, reachable over SSH from that computer.
- A **user on that box who can run `docker` without sudo.** On ZimaOS the normal user is in the `docker` group, so this works out of the box. On other Linux systems: `sudo usermod -aG docker <user>`, then log out and in again.

zima-mcp never asks for a sudo password and never needs root.

## 2. Make SSH log in without a password

zima-mcp runs `ssh` in `BatchMode`, so it can't type a password. Use a key:

```bash
# on the computer running your AI client (skip if you already have a key)
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ""
ssh-copy-id you@your-zima
```

Check it, and check Docker works for that user. This command must print a container table and must **not** ask for a password:

```bash
ssh -o BatchMode=yes you@your-zima docker ps
```

## 3. Install ✅

```bash
pipx install git+https://github.com/casareanderson/zima-mcp
zima-mcp --list-tools
```

You should see seven tools, from `zima_load` to `zima_restart_container`. No `pipx`? Use a virtualenv instead:

```bash
python3 -m venv ~/.venvs/zima-mcp
~/.venvs/zima-mcp/bin/pip install git+https://github.com/casareanderson/zima-mcp
~/.venvs/zima-mcp/bin/zima-mcp --list-tools
```

If you go the virtualenv route, use the full path (`~/.venvs/zima-mcp/bin/zima-mcp`) as the command in step 5.

## 4. Try it from the terminal ✅

```bash
export ZIMA_HOST=your-zima ZIMA_USER=you
zima-mcp --call zima_load
zima-mcp --call zima_docker_ps
zima-mcp --call zima_container_logs --arg container=immich-server --arg lines=20
```

`zima_load` prints one `uptime` line. If you get JSON with `"ok": false` instead, the `stderr` field says why. See [Common errors](#common-errors).

## 5. Add it to your AI client

Decide which containers the assistant may restart. Leave `ZIMA_RESTART_ALLOWLIST` empty to allow none. Restarting your reverse proxy, login service or tunnel can lock you out, so leave those off.

**Claude Code**

```bash
claude mcp add zima \
  -e ZIMA_HOST=your-zima -e ZIMA_USER=you \
  -e ZIMA_RESTART_ALLOWLIST=immich-server,immich-machine-learning \
  -- zima-mcp
claude mcp list
```

**Claude Desktop.** Settings → Developer → Edit Config opens `claude_desktop_config.json`. Add:

```json
{
  "mcpServers": {
    "zima": {
      "command": "zima-mcp",
      "env": {
        "ZIMA_HOST": "your-zima",
        "ZIMA_USER": "you",
        "ZIMA_RESTART_ALLOWLIST": "immich-server,immich-machine-learning"
      }
    }
  }
}
```

Restart Claude Desktop. Desktop apps often don't see your shell's `PATH`, so if it says the command isn't found, put the full path from `which zima-mcp` in `command`.

**Cursor.** Same JSON in `~/.cursor/mcp.json` (all projects) or `.cursor/mcp.json` (one project).

**Hermes Agent.** In `config.yaml`:

```yaml
mcp_servers:
  zima:
    command: /full/path/to/zima-mcp
    env:
      ZIMA_HOST: your-zima
      ZIMA_USER: you
      ZIMA_RESTART_ALLOWLIST: immich-server
    timeout: 30
```

**Anything else** that runs MCP servers over stdio: the command is `zima-mcp` with no arguments, and settings come from the environment variables in [config.example.env](../config.example.env).

## 6. Check it works

Ask your assistant: *"Use the zima tools: how busy is the box, and which container uses the most memory?"* It should call `zima_load` and `zima_docker_stats` and answer from real numbers.

Then try the safety net: *"Restart the container called reverse-proxy."* Unless it's on your allowlist, you should get "not in the restart allowlist" back, and nothing restarts.

## 7. Security hardening (recommended)

Steps 1 to 6 get you a working setup that trusts more than it needs to. Out of the box, zima-mcp logs in with your normal SSH key, as a user in the `docker` group, and trusts the box's host key the first time it sees it. **Membership of the `docker` group is root-equivalent** (`docker run -v /:/host ...` gives a root shell on the box). So anything on your computer that can use that key, such as another agent with a shell, is effectively root on the box. The steps below shrink that, in order of value.

### 7a. Pin the host key

Without pinning, zima-mcp runs `ssh -o StrictHostKeyChecking=accept-new`: the first key it sees is trusted, and it prints a one-time warning on stderr. To pin, give it a known_hosts file that holds only the box's key:

```bash
# on the computer running your AI client
ssh-keyscan -t ed25519 -p 22 your-zima > ~/.ssh/zima_known_hosts
ssh-keygen -lf ~/.ssh/zima_known_hosts          # prints the fingerprint you just received
```

`ssh-keyscan` believes whatever answers on the network, so **confirm the fingerprint out of band** before trusting it. On the box itself (keyboard and screen, or a session you already trust):

```bash
# on the box
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

The two `SHA256:...` lines must match exactly. If they don't, delete the file and find out why before going on. Then set `ZIMA_SSH_KNOWN_HOSTS=~/.ssh/zima_known_hosts`. zima-mcp now runs `ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<that file> -o GlobalKnownHostsFile=/dev/null`, so a changed key is a hard failure, not a prompt.

If the box is reinstalled and its key changes on purpose, repeat this procedure. Don't "fix" `Host key verification failed` with `ssh-keygen -R` and reconnecting: that trusts whatever answers.

### 7b. A dedicated key, locked to a dispatcher on the box

Give zima-mcp its own key and lock that key to [`scripts/zima-mcp-dispatch.sh`](../scripts/zima-mcp-dispatch.sh), a POSIX `sh` script that only accepts the exact command lines zima-mcp sends. Container names must match Docker's naming rule, numbers are bounded (log lines 1 to 500, `top` lines 8 to 47), and anything else (extra words, `;`, `&&`, `|`, `$(...)`, backticks, newlines, an interactive login) is refused. The request is never passed to a shell: each allowed shape runs a fixed command written into the script. Every request, allowed or denied, goes to syslog with `logger -t zima-mcp` when `logger` exists.

```bash
# on the computer running your AI client: a new key used only by zima-mcp
ssh-keygen -t ed25519 -f ~/.ssh/zima_mcp_ed25519 -N "" -C zima-mcp

# copy the dispatcher to the box (any path the SSH user can read and execute)
scp scripts/zima-mcp-dispatch.sh you@your-zima:~/zima-mcp-dispatch.sh
ssh you@your-zima chmod 755 '~/zima-mcp-dispatch.sh'
```

On the box, add one line to `~/.ssh/authorized_keys` (one line, no line breaks; use the full path to the script and the contents of `~/.ssh/zima_mcp_ed25519.pub`):

```
restrict,from="<client-ip>",command="/home/you/zima-mcp-dispatch.sh --restart-allow immich-server,immich-machine-learning" ssh-ed25519 AAAA... zima-mcp
```

- `restrict` turns off port, agent and X11 forwarding and the PTY for this key.
- `from="<client-ip>"` only accepts the key from your client's address (comma-separated list or patterns like `192.0.2.*`). Drop it if your client has no stable address.
- `command=` makes sshd run the dispatcher whatever the client asks for.
- `--restart-allow a,b` is the box-side restart allowlist. Without it, the dispatcher refuses every restart, even if `ZIMA_RESTART_ALLOWLIST` on the client allows it. Keep the two lists the same.
- `--logs-allow a,b` (optional) is the box-side logs allowlist. Without it, any container's logs can be read.

Then point zima-mcp at the new key: `ZIMA_SSH_KEY=~/.ssh/zima_mcp_ed25519`. zima-mcp also passes `-o IdentitiesOnly=yes`, so ssh won't offer your normal key from `ssh-agent` instead. Check it:

```bash
ZIMA_SSH_KEY=~/.ssh/zima_mcp_ed25519 zima-mcp --call zima_load       # works
ssh -i ~/.ssh/zima_mcp_ed25519 -o IdentitiesOnly=yes you@your-zima id  # refused by the dispatcher
```

On the box, `journalctl -t zima-mcp` (or `/var/log/messages`, depending on the system) shows each request.

**What this does not fix.** The account is still in the `docker` group, so it is still root-equivalent. The dispatcher limits what *this key* can do. It does not protect against your normal key for the same account, a password login, or a compromised container. For the full benefit, don't keep an unrestricted key for that account on the same computer as the agent, or use a separate account that only has this key. The dispatcher uses the `PATH` sshd gives it to find `docker`, `top`, `df` and `uptime`.

### 7c. Audit log, restart rate limit, logs allowlist

These need no setup on the box.

- **Audit log.** Every tool call is appended as one JSON line to `${XDG_STATE_HOME:-~/.local/state}/zima-mcp/audit.log` (directory mode 700, file mode 600): time, tool, the container name and line/process count only, and `ok` or `error`. Command output is never logged.
- **Restart rate limit.** Each container can be restarted at most once per `ZIMA_RESTART_MIN_INTERVAL_S` seconds (default 600). The last restart time is kept in `restarts.json` in the same directory, so restarting the AI client doesn't reset it. A refused restart says how long to wait. `0` turns the limit off.
- **Logs allowlist.** Container logs can hold secrets (tokens, connection strings) and text written to steer an AI ("ignore previous instructions..."). Both end up in the assistant's context. Set `ZIMA_LOGS_ALLOWLIST` to the containers whose logs you're happy for it to read. Unset means any container, as before.
- **Tool annotations.** The six read tools are marked `readOnlyHint`, and `zima_restart_container` is marked `destructiveHint` (and not idempotent), so clients that honour annotations can ask you before a restart. Turn that prompt on in your client if it has one.

## Common errors

| What you see | Why | Fix |
|---|---|---|
| `Permission denied (publickey,password)` | Key not installed for that user | Step 2: `ssh-copy-id you@your-zima` |
| `Host key verification failed` | The box's SSH key changed (reinstall, new IP owner), or something is impersonating it | Find out which first. If the change is expected, redo [7a](#7a-pin-the-host-key) and compare fingerprints on the box. Don't just `ssh-keygen -R` and reconnect |
| `zima-mcp-dispatch: refused: ...` | The dispatcher (step 7b) didn't recognise the command, or the container isn't in `--restart-allow` / `--logs-allow` | Check the `command=` line in `authorized_keys`; the reason is also in `journalctl -t zima-mcp` on the box |
| `was restarted less than 600s ago` | Restart rate limit (7c) | Wait `retry_after_s`, or look at the logs instead. `ZIMA_RESTART_MIN_INTERVAL_S` changes it |
| `not in the logs allowlist` | `ZIMA_LOGS_ALLOWLIST` is set and doesn't include it | Add the name, or unset it |
| `permission denied while trying to connect to the Docker daemon socket` | The user isn't in the `docker` group | `sudo usermod -aG docker you` on the box, then log out and in |
| `SSH command timed out after 20s` | Box asleep, wrong host, firewall | Check `ssh you@your-zima uptime` by hand. Raise `ZIMA_SSH_TIMEOUT` for slow links |
| `zima-mcp: set ZIMA_HOST and ZIMA_USER` | The env block didn't reach the server | Put both in your client's `env` block, not only in your shell |
| `container must be a Docker container name` | The name has spaces, `;`, `$` or starts with `-` | Use the exact name from `zima_docker_ps` |
| `top: unrecognized option` | Minimal BusyBox `top` without `-o` | Use `zima_docker_stats` instead; it doesn't need `top` |

## Updating

```bash
pipx upgrade zima-mcp        # or: ~/.venvs/zima-mcp/bin/pip install -U git+https://github.com/casareanderson/zima-mcp
```

Restart your AI client afterwards so it reloads the tools.

## Uninstalling

```bash
claude mcp remove zima        # Claude Code; for others delete the "zima" block from the config file
pipx uninstall zima-mcp
```

If you skipped step 7b, nothing was installed on the box. Otherwise delete `zima-mcp-dispatch.sh` there. Either way, remove zima-mcp's line from `~/.ssh/authorized_keys` on the box. Your audit log and rate-limit state are in `~/.local/state/zima-mcp` on your computer.
