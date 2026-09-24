from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any


OPENCODE_CONFIG = Path.home() / ".config" / "opencode" / "opencode.jsonc"


def strip_jsonc(text: str) -> str:
    output: list[str] = []
    index = 0
    in_string = escaped = False
    while index < len(text):
        char = text[index]
        if in_string:
            output.append(char)
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                in_string = False
            index += 1
            continue
        if char == '"':
            in_string = True
            output.append(char)
            index += 1
            continue
        if char == "/" and index + 1 < len(text) and text[index + 1] == "/":
            index += 2
            while index < len(text) and text[index] not in "\r\n":
                index += 1
            continue
        if char == "/" and index + 1 < len(text) and text[index + 1] == "*":
            index += 2
            while index + 1 < len(text) and text[index:index + 2] != "*/":
                index += 1
            index += 2
            continue
        output.append(char)
        index += 1
    import re
    return re.sub(r",(\s*[}\]])", r"\1", "".join(output))


def configured_mcps() -> list[dict[str, Any]]:
    if not OPENCODE_CONFIG.exists():
        return []
    try:
        data = json.loads(strip_jsonc(OPENCODE_CONFIG.read_text(encoding="utf-8")))
    except (OSError, json.JSONDecodeError):
        return []
    items = []
    for name, config in data.get("mcp", {}).items():
        items.append({
            "name": name,
            "configured": True,
            "globally_enabled": config.get("enabled", True),
            "kind": config.get("type", "unknown"),
            "web_search": name.casefold() in {"tavily", "firecrawl"},
        })
    return items


def opencode_models() -> list[dict[str, Any]]:
    if not OPENCODE_CONFIG.exists():
        return []
    try:
        data = json.loads(strip_jsonc(OPENCODE_CONFIG.read_text(encoding="utf-8")))
    except (OSError, json.JSONDecodeError):
        return []
    result = []
    for provider_id, provider in data.get("provider", {}).items():
        for configured_id, model in provider.get("models", {}).items():
            model_id = model.get("id") or model.get("modelID") or configured_id
            modalities = model.get("modalities", {}).get("input", [])
            variants = model.get("variants", {})
            result.append({
                "id": f"{provider_id}/{model_id}",
                "provider": provider_id,
                "name": model.get("name") or model_id,
                "context": model.get("limit", {}).get("context"),
                "output": model.get("limit", {}).get("output"),
                "image": "image" in modalities,
                "image_known": bool(modalities),
                "reasoning": bool(model.get("reasoning")),
                "reasoning_variants": ([str(value) for value in variants]
                                       if isinstance(variants, dict) else []),
            })
    from .capabilities import capability_store
    return capability_store.merge_models(result)


def opencode_available() -> bool:
    try:
        result = subprocess.run(["opencode.cmd", "--version"], capture_output=True,
                                text=True, timeout=10, shell=False)
        return result.returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False
