"""Runs scripts/zima-mcp-dispatch.sh with SSH_ORIGINAL_COMMAND set, against fake commands on PATH."""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

from zima_mcp import server as S

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "zima-mcp-dispatch.sh"
SHELLS = [s for s in ("sh", "dash", "bash") if shutil.which(s)]
FAKES = ("uptime", "df", "docker", "top", "id", "reboot")
TAB = "\t"
PS = "docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'"
STATS = "docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}'"


@pytest.fixture
def box(tmp_path):
    """A fake box: every command it may run just prints its own name and argv."""
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    for name in FAKES:
        p = bin_ / name
        p.write_text(f'#!/bin/sh\nprintf "FAKE {name}"; for a in "$@"; do printf " [%s]" "$a"; done; echo\n')
        p.chmod(0o755)
    (bin_ / "head").write_text('#!/bin/sh\necho "FAKE head $*"; cat\n')
    (bin_ / "head").chmod(0o755)
    syslog = tmp_path / "syslog"
    (bin_ / "logger").write_text(f'#!/bin/sh\necho "$*" >> "{syslog}"\n')
    (bin_ / "logger").chmod(0o755)
    return bin_, syslog


def run(box, cmd, *opts, shell="sh"):
    bin_, _ = box
    env = {"PATH": f"{bin_}:/usr/bin:/bin", "SSH_CLIENT": "192.0.2.50 51234 22"}
    if cmd is not None:
        env["SSH_ORIGINAL_COMMAND"] = cmd
    return subprocess.run([shell, str(SCRIPT), *opts], env=env, capture_output=True, text=True, timeout=10)


ALLOWED = [
    ("uptime", "FAKE uptime"),
    ("df -h", "FAKE df [-h]"),
    (PS, "FAKE docker [ps] [--format] [table {{.Names}}\t{{.Status}}\t{{.Image}}]"),
    (STATS, "FAKE docker [stats] [--no-stream] [--format] "
            "[table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}]"),
    ("top -b -n1 -o %CPU | head -n 19", "FAKE head -n 19\nFAKE top [-b] [-n1] [-o] [%CPU]"),
    ("top -b -n1 -o %CPU | head -n 8", "FAKE head -n 8"),
    ("top -b -n1 -o %CPU | head -n 47", "FAKE head -n 47"),
    ("docker logs --tail 80 immich-server 2>&1", "FAKE docker [logs] [--tail] [80] [immich-server]"),
    ("docker logs --tail 1 a 2>&1", "FAKE docker [logs] [--tail] [1] [a]"),
    ("docker logs --tail 500 my_app.v2-x 2>&1", "FAKE docker [logs] [--tail] [500] [my_app.v2-x]"),
    ("docker restart immich-server", "FAKE docker [restart] [immich-server]"),
]


@pytest.mark.parametrize("shell", SHELLS)
@pytest.mark.parametrize("cmd,expect", ALLOWED)
def test_allows_each_command_shape(box, cmd, expect, shell):
    r = run(box, cmd, "--restart-allow", "immich-server,other", shell=shell)
    assert r.returncode == 0, r.stderr
    assert expect in r.stdout
    assert "allowed" in box[1].read_text() and "from=192.0.2.50" in box[1].read_text()


REJECTED = [
    "docker restart immich-server; id",
    "docker restart immich-server && id",
    "docker restart immich-server || id",
    "docker restart immich-server | id",
    "docker restart $(id)",
    "docker restart `id`",
    "$(id)",
    "`id`",
    "docker restart immich-server\nid",
    "uptime\nid",
    "uptime; id",
    "uptime ",
    " uptime",
    "uptime -p",
    "df -h /",
    "df -h; id",
    "docker restart immich-server other",
    "docker restart --help",
    "docker restart -t 0 immich-server",
    "docker restart ../x",
    "docker restart",
    "docker logs --tail 80 immich-server",
    "docker logs --tail 80 immich-server 2>&1; id",
    "docker logs --tail 80 immich-server extra 2>&1",
    "docker logs --tail 80 -f immich-server 2>&1",
    "docker logs --tail 80 --follow 2>&1",
    "docker logs --tail 0 immich-server 2>&1",
    "docker logs --tail 501 immich-server 2>&1",
    "docker logs --tail 080 immich-server 2>&1",
    "docker logs --tail -5 immich-server 2>&1",
    "docker logs --tail 9999999999999999999999 immich-server 2>&1",
    "docker logs --tail 1+1 immich-server 2>&1",
    "docker logs --tail 80 $(id) 2>&1",
    "docker logs --tail 80 a\nb 2>&1",
    "docker logs --tail 80 " + "x" * 129 + " 2>&1",
    "top -b -n1 -o %CPU | head -n 7",
    "top -b -n1 -o %CPU | head -n 48",
    "top -b -n1 -o %CPU | head -n 19; id",
    "top -b -n1 -o %CPU | head -n 19 | sh",
    "top -b -n1 | head -n 19",
    "docker ps",
    "docker ps --format '{{.Names}}'",
    PS + "; id",
    "docker stats",
    "docker exec immich-server sh",
    "docker run --privileged -v /:/host alpine",
    "reboot",
    "sh",
    "bash -i",
    "id",
    "",
]


@pytest.mark.parametrize("shell", SHELLS)
@pytest.mark.parametrize("cmd", REJECTED)
def test_rejects_anything_else(box, cmd, shell):
    r = run(box, cmd, "--restart-allow", "immich-server,other", shell=shell)
    assert r.returncode == 126, (r.stdout, r.stderr)
    assert "FAKE" not in r.stdout, "a command ran"
    assert "refused" in r.stderr
    log = box[1].read_text()
    assert log.startswith("-t zima-mcp denied") and "\n" not in log.rstrip("\n")  # one line per request


def test_interactive_login_refused(box):
    r = run(box, None)
    assert r.returncode == 126 and "interactive" in r.stderr


def test_restart_needs_box_side_allowlist(box):
    assert run(box, "docker restart immich-server").returncode == 126
    r = run(box, "docker restart authelia", "--restart-allow", "immich-server")
    assert r.returncode == 126 and "not in --restart-allow" in r.stderr
    # list membership is exact, not a substring match
    assert run(box, "docker restart immich", "--restart-allow", "immich-server").returncode == 126


def test_logs_allowlist_on_the_box(box):
    assert run(box, "docker logs --tail 5 authelia 2>&1").returncode == 0  # default: any container
    r = run(box, "docker logs --tail 5 authelia 2>&1", "--logs-allow", "immich-server")
    assert r.returncode == 126 and "FAKE" not in r.stdout
    assert run(box, "docker logs --tail 5 immich-server 2>&1", "--logs-allow", "immich-server").returncode == 0


def test_works_without_logger(box):
    (box[0] / "logger").unlink()
    bin_ = box[0]
    env = {"PATH": str(bin_), "SSH_ORIGINAL_COMMAND": "uptime"}
    # only the fakes on PATH: no logger, no tr/cut. Use the absolute shell path.
    r = subprocess.run(["/bin/sh", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=10)
    assert r.returncode == 0 and "FAKE uptime" in r.stdout


def test_every_command_the_server_sends_is_allowed(box, monkeypatch, tmp_path):
    """The dispatcher and server.py must agree on the exact bytes, so check them against each other."""
    sent = []
    real_run = subprocess.run  # S.subprocess is this same module, so keep the real one first
    monkeypatch.setattr(S.subprocess, "run",
                        lambda argv, **kw: sent.append(argv[-1]) or subprocess.CompletedProcess(argv, 0, "", ""))
    cfg = S.Config(host="192.0.2.10", user="zima", restart_allowlist={"immich-server"},
                   restart_min_interval=0, state_dir=tmp_path / "state")
    for count in (None, 1, 12, 40, 1000):
        S.t_top(cfg, {} if count is None else {"count": count})
    for lines in (None, 1, 80, 500, 99999, "x"):
        S.t_logs(cfg, {"container": "immich-server", **({} if lines is None else {"lines": lines})})
    for _, fn in S.TOOLS:
        fn(cfg, {"container": "immich-server"})
    assert len(set(sent)) >= 10
    for cmd in sent:
        r = real_run(["sh", str(SCRIPT), "--restart-allow", "immich-server"],
                     env={"PATH": f"{box[0]}:/usr/bin:/bin", "SSH_ORIGINAL_COMMAND": cmd},
                     capture_output=True, text=True, timeout=10)
        assert r.returncode == 0, (cmd, r.stderr)


def test_script_is_executable_posix_sh():
    assert os.access(SCRIPT, os.X_OK)
    assert SCRIPT.read_text().startswith("#!/bin/sh\n")
    if shutil.which("dash"):
        subprocess.run(["dash", "-n", str(SCRIPT)], check=True)
