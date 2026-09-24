"""Model capability evidence, kept separate from transient probe errors.

Vision input capability is declared by the provider profile or verified by the
synthetic image probe.  Image output is a separate configuration entirely.
"""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from threading import RLock
from typing import Any

from .config import ROOT

CAPABILITY_PATH = ROOT / "capabilities.local.json"
FRESHNESS = timedelta(days=30)

VISION_VALUES = {"supported", "unsupported", "untested"}


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


class CapabilityStore:
    def __init__(self, path: Path = CAPABILITY_PATH) -> None:
        self.path = path
        self._lock = RLock()

    def _read(self) -> dict[str, Any]:
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
            return data if isinstance(data, dict) else {}
        except (OSError, json.JSONDecodeError):
            return {}

    def _write(self, data: dict[str, Any]) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temp = self.path.with_suffix(".tmp")
        temp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        temp.replace(self.path)

    def record_probe(self, model: str, kind: str, value: str,
                     error: str = "") -> dict[str, Any]:
        """Record positive/negative probe evidence; a transient error is separate."""
        model = str(model or "").strip()
        if not model:
            raise ValueError("Choose a model before probing its capabilities")
        if kind not in {"vision_input", "image_output"}:
            raise ValueError("Unknown capability")
        if value not in VISION_VALUES:
            raise ValueError("Capability evidence must be supported, unsupported, or untested")
        with self._lock:
            data = self._read()
            models = data.setdefault("models", {})
            record = models.setdefault(model, {})
            if value == "untested":
                record.pop(kind, None)
                record.pop(f"{kind}_verified_at", None)
                record.pop(f"{kind}_error", None)
            else:
                record[kind] = value
                record[f"{kind}_verified_at"] = _now()
                record[f"{kind}_error"] = str(error or "")[:500]
            record["updated_at"] = _now()
            self._write(data)
            return record

    def record_probe_error(self, model: str, kind: str, error: str) -> dict[str, Any]:
        """A timeout/provider/instruction failure is not evidence of unsupported."""
        with self._lock:
            data = self._read()
            record = data.setdefault("models", {}).setdefault(str(model), {})
            record[f"{kind}_error"] = str(error or "")[:500]
            record["probe_error_at"] = _now()
            record["updated_at"] = _now()
            self._write(data)
            return record

    def capabilities(self, model: str) -> dict[str, Any]:
        with self._lock:
            return dict(self._read().get("models", {}).get(str(model), {}))

    @staticmethod
    def _fresh(value: Any) -> bool:
        if not value:
            return False
        try:
            return datetime.now(timezone.utc) - datetime.fromisoformat(str(value)) <= FRESHNESS
        except ValueError:
            return False

    def state(self, model: str, kind: str, declared: bool | None) -> dict[str, Any]:
        """Resolve declared metadata, fresh probe evidence, and stale evidence.

        Precedence: fresh successful probe > declared supported > fresh negative
        probe > declared unsupported > untested.  Transient probe errors never
        change the state.
        """
        record = self.capabilities(model)
        probe = record.get(kind)
        verified_at = record.get(f"{kind}_verified_at", "")
        probe_error = record.get(f"{kind}_error", "")
        fresh = self._fresh(verified_at)
        if probe == "supported" and fresh:
            status, source = "supported", "probed"
        elif declared:
            status, source = "supported", "declared"
        elif probe == "unsupported" and fresh:
            status, source = "unsupported", "probed"
        elif declared is False:
            status, source = "unsupported", "declared"
        else:
            status, source = "untested", ""
        return {"status": status, "source": source, "verified_at": verified_at,
                "fresh": fresh, "probe_error": probe_error, "stale_evidence": bool(probe and not fresh)}

    def merge_models(self, models: list[dict[str, Any]]) -> list[dict[str, Any]]:
        merged = []
        for model in models:
            declared = model.get("image") if model.get("image_known") else None
            state = self.state(model["id"], "vision_input", declared)
            record = {"declared_supported": "supported", "declared_unsupported": "unsupported",
                      "probed_supported": "supported", "probed_unsupported": "unsupported"}
            item = dict(model)
            item["vision_input"] = state["status"]
            item["vision_source"] = state["source"]
            item["vision_verified_at"] = state["verified_at"]
            item["vision_probe_error"] = state["probe_error"]
            item["vision_evidence_fresh"] = state["fresh"]
            item["image_output"] = "untested"
            item["capability_source"] = record.get(f"{state['source']}_{state['status']}", "")
            item["image_known"] = state["status"] != "untested"
            item["image"] = state["status"] == "supported"
            merged.append(item)
        return merged


capability_store = CapabilityStore()
