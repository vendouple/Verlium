"""Which app versions this server works with (added in 1.3.1).

Every app request carries its version in the `X-Verlium-App` header (or `?app=` for media URLs that players
fetch directly). Apps before 1.3.1 send none; they count as LEGACY_APP (1.3.0).

APPS is a list of version ranges, checked in order; the first that contains the app's version decides:

- "full":       everything works;
- "read_only":  the app can read, but every change (POST/PUT/PATCH/DELETE) is refused with 426;
- no match:     incompatible, everything under /api is refused with 426 so the app shows "update the app".

"from" and "to" are inclusive and compare the first three numbers (anything after them, like an old "1.3.4.build2", is ignored);
"to": None means no upper limit. Because the first match wins, a narrow rule (one bad version) goes above a broad
one. /health reports the list so the app can explain a mismatch.

How to change it after a server change:
- small changes the old apps never notice (new endpoints, new optional fields): leave it alone;
- bigger ones where old apps could still read but would write something wrong or incomplete: make the old
  versions "read_only" (add a range for them, or change their level);
- changes old apps can't even read correctly (renamed/removed endpoints, changed response shapes): drop their
  range, so they're stopped.

The other direction (which servers an app works with) lives in the app (app/lib/state/compat.dart).
"""
from __future__ import annotations

import re

from fastapi import Header, HTTPException, Query, Request

APPS: list[dict] = [
    # 1.3.1, 1.4.0 and 2.0.0 changed no API old apps use (2.0.0 only adds fields and endpoints), so 1.3.0 apps
    # still work fully. They just get no chat action cards: the chat tools are only sent to 2.0.0 apps.
    {"from": "1.3.0", "to": None, "level": "full"},
]
LEGACY_APP = "1.3.0"

READS = {"GET", "HEAD", "OPTIONS"}


def parse(version: str | None) -> tuple[int, int, int] | None:
    """ "1.3.1" → (1, 3, 1); a pre-1.4 suffix ("1.3.1.build4") is ignored. None for anything else ("dev", missing)."""
    m = re.match(r"^\s*v?(\d+)\.(\d+)\.(\d+)", version or "")
    return (int(m[1]), int(m[2]), int(m[3])) if m else None


def in_range(version: tuple[int, int, int], rule: dict) -> bool:
    lo, hi = parse(rule.get("from")), parse(rule.get("to"))
    return (lo is None or version >= lo) and (hi is None or version <= hi)


def app_status(version: str | None, rules: list[dict] | None = None) -> str:
    """ "ok", "read_only" or "incompatible" for an app version."""
    v = parse(version or LEGACY_APP)
    if v is None:  # local "dev" builds: assume the newest
        return "ok"
    for rule in APPS if rules is None else rules:
        if in_range(v, rule):
            return "read_only" if rule.get("level") == "read_only" else "ok"
    return "incompatible"


def app_at_least(version: str | None, minimum: str) -> bool:
    """Whether the app can use something added in `minimum` (e.g. ```card answers in 1.4.0). No header means an
    app older than 1.3.1; an unparsable one ("dev") is a local build, assumed newest."""
    if not (version or "").strip():
        return False
    v = parse(version)
    return v is None or v >= parse(minimum)


def describe(rules: list[dict], level: str | None = None) -> str:
    """ "1.3.0 or newer", "1.3.0 to 1.3.4, 1.4.0 or newer" — the ranges (of one level) in words."""
    parts = []
    for r in rules:
        if level and r.get("level", "full") != level:
            continue
        lo, hi = r.get("from"), r.get("to")
        parts.append(f"{lo} or newer" if not hi else f"{lo}" if lo == hi else f"{lo} to {hi}")
    return ", ".join(parts) or "none"


def info() -> dict:
    return {"apps": APPS}


def require_compatible_app(request: Request, x_verlium_app: str = Header(default=""),
                           app: str = Query(default="")) -> None:
    version = x_verlium_app.strip() or app.strip()
    status = app_status(version)
    shown = f"Verlium {version}" if version else f"This version of Verlium ({LEGACY_APP} or older)"
    if status == "incompatible":
        raise HTTPException(426, {"code": "app_incompatible", "message":
                                  f"{shown} doesn't work with this server. Update the app "
                                  f"(this server works with {describe(APPS)})."})
    if status == "read_only" and request.method not in READS:
        raise HTTPException(426, {"code": "app_read_only", "message":
                                  f"{shown} can only read from this server. Update the app to make changes "
                                  f"(full support: {describe(APPS, 'full')})."})
