"""requirements-lock.txt must cover every dependency in pyproject.toml, pinned with == and hashed."""
import re
from pathlib import Path

try:
    import tomllib
except ModuleNotFoundError:  # Python 3.10
    import tomli as tomllib

ROOT = Path(__file__).resolve().parent.parent
LOCK = ROOT / "requirements-lock.txt"


def _norm(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def _locked() -> dict[str, list[str]]:
    """name -> the lock entries (each entry = its own lines) for that name."""
    entries: dict[str, list[str]] = {}
    current = None
    for line in LOCK.read_text().splitlines():
        m = re.match(r"^([A-Za-z0-9][A-Za-z0-9._-]*)==\S+", line)
        if m:
            current = _norm(m.group(1))
            entries.setdefault(current, []).append(line)
        elif current and line.startswith("    "):
            entries[current][-1] += "\n" + line
    return entries


def _declared() -> set[str]:
    proj = tomllib.loads((ROOT / "pyproject.toml").read_text())["project"]
    reqs = list(proj["dependencies"]) + list(proj["optional-dependencies"]["test"])
    return {_norm(re.match(r"[A-Za-z0-9._-]+", r).group(0)) for r in reqs}


def test_every_declared_dependency_is_locked():
    missing = _declared() - set(_locked())
    assert not missing, f"in pyproject.toml but not in requirements-lock.txt: {sorted(missing)}"


def test_every_locked_entry_has_a_hash():
    unhashed = [e.splitlines()[0] for es in _locked().values() for e in es if "--hash=sha256:" not in e]
    assert not unhashed, f"entries without a hash: {unhashed}"
