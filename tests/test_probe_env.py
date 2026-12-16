import asyncio
import os
import sys


def test_stdio_session():
    import anyio
    from mcp import ClientSession, StdioServerParameters
    from mcp.client.stdio import stdio_client

    env = dict(os.environ)
    env.setdefault("ZIMA_HOST", "localhost")
    env.setdefault("ZIMA_USER", os.environ.get("USER", "runner"))
    env.setdefault("ZIMA_RESTART_ALLOWLIST", "demo-web")

    async def main():
        p = StdioServerParameters(command=sys.executable, args=["-m", "zima_mcp"], env=env)
        async with stdio_client(p) as (r, w):
            async with ClientSession(r, w) as s:
                await s.initialize()
                tools = await s.list_tools()
                print("NUM TOOLS:", len(tools.tools), file=sys.stderr)
                out = await s.call_tool("zima_docker_ps", {})
                print("CALL RESULT TEXT:", out.content[0].text[:80], file=sys.stderr)

    anyio.run(main)
