"""The release job must verify the mcp-publisher download against a pinned SHA-256 before running it."""
import re
from pathlib import Path

RELEASE = Path(__file__).resolve().parent.parent / ".github" / "workflows" / "release.yml"


def _install_step() -> str:
    text = RELEASE.read_text()
    start = text.index("- name: Install mcp-publisher")
    end = text.index("- run: ./mcp-publisher validate", start)
    return text[start:end]


def test_publisher_hash_is_pinned():
    m = re.search(r"MCP_PUBLISHER_SHA256:\s*([0-9a-f]+)\s*$", _install_step(), re.M)
    assert m and len(m.group(1)) == 64


def test_publisher_is_verified_before_unpacking():
    step = _install_step()
    assert "sha256sum -c" in step
    assert step.index("sha256sum -c") < step.index("tar ")
    assert "| tar" not in step, "download must not be piped straight into tar"
    assert "curl -fsSL" in step, "curl must fail on HTTP errors"
