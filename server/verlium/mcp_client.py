"""A small MCP client over Streamable HTTP (JSON-RPC 2.0), enough to list and call a remote server's tools.

Used by the source finder to reach Firecrawl's or Tavily's hosted MCP servers, or any other search MCP the user
points it at. Responses may come back as plain JSON or as a short SSE stream; both are handled.
"""
from __future__ import annotations

import itertools
import json
from typing import Any

import httpx

PROTOCOL = "2025-03-26"


class MCPError(Exception):
    pass


class MCPClient:
    def __init__(self, url: str, headers: dict[str, str] | None = None, timeout: float = 60):
        self.url = url
        self.headers = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json",
                        **(headers or {})}
        self.session: str | None = None
        self._ids = itertools.count(1)
        self._http = httpx.AsyncClient(timeout=timeout, follow_redirects=True)

    async def __aenter__(self) -> "MCPClient":
        await self.request("initialize", {"protocolVersion": PROTOCOL, "capabilities": {},
                                          "clientInfo": {"name": "verlium", "version": "1.3.0"}})
        await self._post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return self

    async def __aexit__(self, *exc) -> None:
        if self.session:
            try:
                await self._http.delete(self.url, headers=self._hdrs())
            except httpx.HTTPError:
                pass
        await self._http.aclose()

    def _hdrs(self) -> dict[str, str]:
        return {**self.headers, **({"Mcp-Session-Id": self.session} if self.session else {})}

    async def _post(self, msg: dict) -> httpx.Response:
        try:
            r = await self._http.post(self.url, headers=self._hdrs(), json=msg)
        except httpx.HTTPError as e:
            raise MCPError(f"Could not reach the search server: {e}") from e
        if r.status_code in (401, 403):
            raise MCPError("The search server rejected the API key")
        if r.status_code >= 400:
            raise MCPError(f"Search server error {r.status_code}: {r.text[:300]}")
        self.session = r.headers.get("mcp-session-id") or self.session
        return r

    async def request(self, method: str, params: dict | None = None) -> Any:
        rid = next(self._ids)
        r = await self._post({"jsonrpc": "2.0", "id": rid, "method": method, "params": params or {}})
        for msg in _messages(r):
            if msg.get("id") == rid:
                if msg.get("error"):
                    raise MCPError(str(msg["error"].get("message") or msg["error"])[:300])
                return msg.get("result")
        raise MCPError(f"No reply to {method}")

    async def list_tools(self) -> list[dict]:
        return (await self.request("tools/list") or {}).get("tools") or []

    async def call_tool(self, name: str, arguments: dict) -> str:
        """The tool's text output (all text parts joined)."""
        res = await self.request("tools/call", {"name": name, "arguments": arguments}) or {}
        text = "\n".join(c.get("text", "") for c in res.get("content") or [] if c.get("type") == "text")
        if res.get("isError"):
            raise MCPError(text[:300] or f"{name} failed")
        if not text and res.get("structuredContent") is not None:
            text = json.dumps(res["structuredContent"])
        return text


def _messages(r: httpx.Response) -> list[dict]:
    if "text/event-stream" in r.headers.get("content-type", ""):
        out, data = [], []
        for line in r.text.splitlines() + [""]:
            if line.startswith("data:"):
                data.append(line[5:].strip())
            elif not line.strip() and data:
                try:
                    out.append(json.loads("\n".join(data)))
                except json.JSONDecodeError:
                    pass
                data = []
        return out
    if not r.content:
        return []
    body = r.json()
    return body if isinstance(body, list) else [body]
