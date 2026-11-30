"""Find sources on the web (1.3.0): the cheap model writes a few searches, a search MCP server (Firecrawl, Tavily
or a custom one) runs them, and the cheap model picks the results worth adding. The user then chooses which to add.

Settings live in app_settings["source_finder"]: {"provider": "firecrawl" | "tavily" | "custom", "url", "key"}
with the API key encrypted.
"""
from __future__ import annotations

import asyncio
import json
import logging
import re
from typing import Any
from urllib.parse import quote

from . import memory
from .mcp_client import MCPClient, MCPError
from .providers import get_role
from .security import decrypt, encrypt, mask

log = logging.getLogger("verlium.finder")

PROVIDERS = {
    "firecrawl": {"name": "Firecrawl", "url": "https://mcp.firecrawl.dev/{key}/v2/mcp",
                  "tools": ["firecrawl_search"]},
    "tavily": {"name": "Tavily", "url": "https://mcp.tavily.com/mcp/?tavilyApiKey={key}",
               "tools": ["tavily_search", "tavily-search"]},
    "custom": {"name": "Custom MCP server", "url": "", "tools": []},
}


class FinderError(Exception):
    pass


async def get_config() -> dict:
    return await memory.get_setting("source_finder") or {}


async def public_config() -> dict:
    c = await get_config()
    key = decrypt(c.get("key_enc")) if c.get("key_enc") else None
    return {"provider": c.get("provider"), "url": c.get("url") or "", "key_hint": mask(key) if key else None,
            "configured": bool(c.get("provider") and (key or c.get("provider") == "custom" and c.get("url")))}


async def save_config(provider: str | None, api_key: str | None, url: str | None) -> dict:
    c = await get_config()
    if provider not in (None, *PROVIDERS):
        raise FinderError("Unknown search provider")
    if provider != c.get("provider"):
        c.pop("key_enc", None)  # a key belongs to one provider
    c["provider"] = provider
    c["url"] = (url or "").strip()
    if api_key is not None:
        if api_key.strip():
            c["key_enc"] = encrypt(api_key.strip())
        else:
            c.pop("key_enc", None)
    await memory.set_setting("source_finder", c)
    return await public_config()


async def _client() -> tuple[MCPClient, list[str]]:
    c = await get_config()
    prov = PROVIDERS.get(c.get("provider") or "")
    if not prov:
        raise FinderError("Pick a web search provider first (Firecrawl, Tavily or your own MCP server).")
    key = decrypt(c["key_enc"]) if c.get("key_enc") else ""
    headers: dict[str, str] = {}
    if c["provider"] == "custom":
        if not c.get("url"):
            raise FinderError("Enter your MCP server's URL.")
        url = c["url"]
        if key:
            headers["Authorization"] = f"Bearer {key}"
    else:
        if not key:
            raise FinderError(f"Add your {prov['name']} API key first.")
        url = prov["url"].replace("{key}", quote(key, safe=""))
    return MCPClient(url, headers), prov["tools"]


def _pick_tool(tools: list[dict], preferred: list[str]) -> dict:
    by_name = {t.get("name"): t for t in tools}
    for name in preferred:
        if name in by_name:
            return by_name[name]
    for t in tools:  # any tool that looks like a web search
        if re.search(r"(^|[_-])(web_?)?search$", t.get("name", ""), re.I):
            return t
    for t in tools:
        if "search" in t.get("name", "").lower():
            return t
    raise FinderError("That MCP server has no search tool.")


def _search_args(tool: dict, query: str, limit: int) -> dict:
    props = (tool.get("inputSchema") or {}).get("properties") or {}
    args: dict[str, Any] = {("q" if "q" in props and "query" not in props else "query"): query}
    for k in ("limit", "max_results", "maxResults", "num_results"):
        if k in props:
            args[k] = limit
            break
    return args


URL_RE = re.compile(r"https?://[^\s)\]>\"']+")


def _results(text: str) -> list[dict]:
    """Search results (url, title, snippet) from a tool's output, whatever shape it came in."""
    out: list[dict] = []

    def walk(x: Any) -> None:
        if isinstance(x, dict):
            url = x.get("url") or x.get("link")
            if isinstance(url, str) and url.startswith("http"):
                out.append({"url": url, "title": str(x.get("title") or x.get("name") or "")[:300],
                            "snippet": str(x.get("description") or x.get("content") or x.get("snippet")
                                           or x.get("markdown") or "")[:500]})
                return
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x:
                walk(v)

    try:
        walk(json.loads(text))
    except (json.JSONDecodeError, TypeError):
        pass
    if not out:  # plain text output: take the links and the line each one is on
        for line in text.splitlines():
            for u in URL_RE.findall(line):
                out.append({"url": u.rstrip(".,"), "title": "", "snippet": line.strip()[:500]})
    return out


def _conversation(history: list[dict] | None) -> str:
    """Earlier turns of the "find on the web" chat, so "more like the second one" or "only videos" make sense."""
    lines = []
    for h in (history or [])[-10:]:
        who = "Student" if h.get("role") == "user" else "You"
        lines.append(f"{who}: {str(h.get('content') or '')[:600]}")
    return "\n".join(lines)


async def find_sources(topic: str, context: str = "", limit: int = 8, history: list[dict] | None = None,
                       exclude: list[str] | None = None) -> dict:
    """One turn of the source-finder chat: the student's message (plus the chat so far) -> searches -> picks, and a
    short reply that says what was found. URLs in `exclude` (already shown) aren't offered again."""
    cfg = await get_role("vision")  # the cheap model; falls back to chat
    if not cfg:
        raise FinderError("No model configured. Open Settings → Models.")
    convo = _conversation(history)
    try:
        plan = await cfg.client().chat_json(cfg.model_id, (
            "A student is chatting with you to find good sources (articles, lecture notes, papers, documentation, "
            "textbooks, videos) to add to their study notebook. From their latest message and the chat so far, "
            "write 2-3 different web searches that would find what they want now (follow their refinements: "
            "\"only videos\", \"more advanced\", \"in Chinese\"). Reply with JSON only: "
            '{"queries": ["...", "..."]}\n\n'
            + (f"CHAT SO FAR:\n{convo}\n\n" if convo else "")
            + f"LATEST MESSAGE: {topic}\n" + (f"\nTHEIR NOTEBOOK SO FAR: {context[:2000]}" if context else "")),
            temperature=0.3)
        queries = [q for q in (plan.get("queries") if isinstance(plan, dict) else []) or [] if isinstance(q, str)][:3]
    except Exception as e:
        log.warning("query planning failed: %s", e)
        queries = []
    queries = queries or [topic]

    client, preferred = await _client()
    found: dict[str, dict] = {}
    try:
        async with client as mcp:
            tool = _pick_tool(await mcp.list_tools(), preferred)
            outs = await asyncio.gather(*(mcp.call_tool(tool["name"], _search_args(tool, q, 8)) for q in queries),
                                        return_exceptions=True)
    except MCPError as e:
        raise FinderError(str(e)) from e
    errors = [o for o in outs if isinstance(o, Exception)]
    for o in outs:
        if isinstance(o, str):
            for r in _results(o):
                found.setdefault(r["url"].rstrip("/"), r)
    seen = {u.rstrip("/") for u in exclude or []}
    found = {u: r for u, r in found.items() if u not in seen}
    if not found:
        if errors:
            raise FinderError(f"The search failed: {errors[0]}")
        return {"queries": queries, "sources": [],
                "reply": "I couldn't find anything new for that. Try describing it differently."}

    cands = list(found.values())[:30]
    listing = "\n".join(f"[{i}] {c['title']} — {c['url']}\n    {c['snippet'][:300]}" for i, c in enumerate(cands))
    try:
        pick = await cfg.client().chat_json(cfg.model_id, (
            f"Pick up to {limit} of these search results that would be the most useful sources for studying the "
            "topic: reliable, substantial and on topic; prefer a mix (an overview, a deeper treatment, worked "
            "examples) and follow what they asked for. Skip shops, forums with no answer and near-duplicates. Also "
            "write a short, friendly reply (1-2 sentences) telling them what you found and how they could narrow "
            "it down. Reply with JSON only: "
            '{"reply": "...", "picks": [{"i": 0, "title": "clean title", "why": "one short line on what it offers", '
            '"kind": "article | video | paper | docs | book | course | other"}]}\n\n'
            + (f"CHAT SO FAR:\n{convo}\n\n" if convo else "")
            + f"LATEST MESSAGE: {topic}\n\nRESULTS:\n{listing}"), temperature=0.2)
        picks = pick.get("picks") if isinstance(pick, dict) else None
        reply = str(pick.get("reply") or "").strip()[:600] if isinstance(pick, dict) else ""
    except Exception as e:
        log.warning("ranking failed: %s", e)
        picks, reply = None, ""
    out = []
    for p in picks or [{"i": i} for i in range(min(limit, len(cands)))]:
        try:
            c = cands[int(p.get("i"))]
        except (TypeError, ValueError, IndexError):
            continue
        kind = str(p.get("kind") or "").lower()
        out.append({"url": c["url"], "title": (p.get("title") or c["title"] or c["url"])[:200],
                    "why": (p.get("why") or c["snippet"][:160] or "")[:300],
                    "kind": kind if kind in ("article", "video", "paper", "docs", "book", "course") else "other"})
    out = out[:limit]
    if not reply:
        reply = f"Here {'is' if len(out) == 1 else 'are'} {len(out)} source{'' if len(out) == 1 else 's'} I found."
    return {"queries": queries, "sources": out, "reply": reply}
