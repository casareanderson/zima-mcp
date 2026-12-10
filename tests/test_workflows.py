"""Every GitHub Action in .github/workflows must be pinned to a full commit SHA, not a movable tag."""
import re
from pathlib import Path

WORKFLOWS = Path(__file__).resolve().parent.parent / ".github" / "workflows"
USES = re.compile(r"^\s*-?\s*uses:\s*(\S+)")
PINNED = re.compile(r"^[\w.-]+/[\w./-]+@[0-9a-f]{40}$")


def _uses():
    for f in sorted(WORKFLOWS.glob("*.yml")):
        for n, line in enumerate(f.read_text().splitlines(), 1):
            m = USES.match(line)
            if m:
                yield f"{f.name}:{n}", m.group(1)


def test_there_are_actions_to_check():
    assert len(list(_uses())) >= 5


def test_every_action_is_sha_pinned():
    bad = [f"{where} {ref}" for where, ref in _uses() if not ref.startswith("./") and not PINNED.match(ref)]
    assert not bad, "not pinned to a full commit SHA:\n" + "\n".join(bad)
