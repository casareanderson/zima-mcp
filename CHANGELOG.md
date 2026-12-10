# Changelog

## Unreleased

Security hardening (least privilege). Existing setups keep working unchanged; the new protections
are either on by default and harmless (audit log, annotations, rate limit) or opt-in (pinning,
dispatcher, logs allowlist).

### Added
- `ZIMA_SSH_KNOWN_HOSTS`: pin the box's host key. When set, ssh runs with
  `StrictHostKeyChecking=yes`, `UserKnownHostsFile=<path>` and
  `GlobalKnownHostsFile=/dev/null`, so only the pinned file is trusted. When unset, behaviour is unchanged
  (`accept-new`) and a one-time warning recommending pinning is printed on stderr. docs/SETUP.md
  step 7a has an `ssh-keyscan` plus fingerprint-check procedure.
- `scripts/zima-mcp-dispatch.sh`: a POSIX `sh` forced command for `authorized_keys`
  (`restrict,from="...",command="..."`). It accepts only the exact command lines zima-mcp sends,
  validates container names and bounds numbers, never passes the request to a shell, has its own
  `--restart-allow` (restarts refused without it) and optional `--logs-allow`, and logs each request
  with `logger -t zima-mcp`. See docs/SETUP.md step 7b, including the `docker` group = root caveat.
- MCP tool annotations: `readOnlyHint` on the six read tools; `destructiveHint` (not read-only, not
  idempotent) on `zima_restart_container`.
- Audit log: one JSON line per tool call (time, tool, container name and counts only, ok/error,
  never the output) in `${XDG_STATE_HOME:-~/.local/state}/zima-mcp/audit.log`, directory mode 700,
  file mode 600.
- Restart rate limit: at most one restart per container per `ZIMA_RESTART_MIN_INTERVAL_S`
  (default 600 s), kept in `restarts.json` in the same directory so it survives a server restart.
- `ZIMA_LOGS_ALLOWLIST`: optionally limit `zima_container_logs` to named containers. Default
  unchanged (any container); the docs now explain the secrets and prompt-injection risk.
- Tests: annotations, a write-verb test (any tool named with restart/add/remove/delete/update/set/
  write/exec/run/start/stop/kill/reboot must be `destructiveHint`), audit log contents and modes,
  rate limit, logs allowlist, pinned argv, and the dispatcher against allowed shapes and injection
  attempts with fake commands on `PATH`.
- setup-check (CI) now also runs the dispatcher against a real `sshd`: a dedicated key locked to
  `zima-mcp-dispatch.sh` with `restrict,from=...,command=... --restart-allow demo-web`, a pinned host key
  (`ZIMA_SSH_KNOWN_HOSTS`), every tool called through it, and raw requests such as
  `docker restart demo-web; id`, a non-allowlisted restart, `id` and an interactive login checked to be
  refused (exit 126, `id` never runs). The workflow also runs when the dispatcher changes.

### Security
- `requirements-lock.txt`: a hash-pinned lockfile of the runtime and test dependencies for Python
  3.10 to 3.13 (`uv pip compile --universal --generate-hashes`, nothing newer than 2026-11-26). The test
  workflow installs from it with `pip install --require-hashes`, then the package with `--no-deps`, then
  runs `pip check`. `pip install zima-mcp` / pipx for users is unchanged (`mcp>=1.7,<2`).
  `tests/test_lockfile.py` fails if a dependency in `pyproject.toml` is missing from the lock or unhashed.

### Changed
- When `ZIMA_SSH_KEY` is set, ssh also gets `-o IdentitiesOnly=yes`, so the agent's key is the only
  one offered.
- `zima_container_logs` description warns the model that logs are untrusted text.
- Requires `mcp>=1.7` (first release with `ToolAnnotations`).
