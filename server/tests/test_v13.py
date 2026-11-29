"""1.3.0: source guide key points, web source finder parsing, MCP SSE replies."""
import json

import httpx

from verlium import finder, ingest, mcp_client


def test_guide_has_key_points():
    md = ingest.guide_markdown({"summary": "About **LU**.", "key_points": ["A = LU", " ", "Solve Ly = b first"]})
    assert md == "About **LU**.\n\n**Key points**\n\n- A = LU\n- Solve Ly = b first"
    assert ingest.guide_markdown({}) is None


def test_results_from_json_and_text():
    j = json.dumps({"data": {"web": [{"url": "https://a.org/x", "title": "A", "description": "about a"}]}})
    assert finder._results(j) == [{"url": "https://a.org/x", "title": "A", "snippet": "about a"}]
    t = finder._results("1. Intro to LU https://b.edu/lu.pdf.\n2. none")
    assert t[0]["url"] == "https://b.edu/lu.pdf"


def test_search_tool_and_args():
    tools = [{"name": "firecrawl_map"}, {"name": "firecrawl_search", "inputSchema": {"properties": {
        "query": {}, "limit": {}}}}]
    tool = finder._pick_tool(tools, [])
    assert tool["name"] == "firecrawl_search"
    assert finder._search_args(tool, "lu", 5) == {"query": "lu", "limit": 5}
    tav = {"name": "tavily_search", "inputSchema": {"properties": {"query": {}, "max_results": {}}}}
    assert finder._search_args(tav, "x", 3) == {"query": "x", "max_results": 3}


def test_mcp_sse_reply():
    body = 'event: message\ndata: {"jsonrpc":"2.0","id":2,"result":{"tools":[]}}\n\n'
    r = httpx.Response(200, headers={"content-type": "text/event-stream"}, text=body)
    assert mcp_client._messages(r) == [{"jsonrpc": "2.0", "id": 2, "result": {"tools": []}}]
