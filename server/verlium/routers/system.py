"""Server self-update: compare the deployed commit with GitHub's main branch, and let the app ask for an update.

The repo is public, so nothing secret is involved: the server reads public GitHub data, and an update is a
`git pull` of public code. Secrets stay in server/.env on the VPS, which git ignores.

The API process runs as the unprivileged `verlium` user and can't restart itself. It only writes a request
file; a root systemd path unit (infra/verlium-update.path, installed by setup-vps.sh) sees the file and runs
infra/deploy.sh, which pulls, installs, migrates and restarts.
"""
from __future__ import annotations

import asyncio
import subprocess
import time
from pathlib import Path

import httpx
from fastapi import APIRouter, HTTPException

router = APIRouter(prefix="/system", tags=["system"])

REPO = "vendouple/Verlium"
BRANCH = "main"
ROOT = Path(__file__).resolve().parents[3]  # repo checkout (/opt/verlium on the VPS)
REQUEST_FILE = ROOT / ".update-request"
PATH_UNIT = Path("/etc/systemd/system/verlium-update.path")
_cache: dict = {"at": 0.0, "data": None}


def current_commit() -> str | None:
    try:
        r = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], capture_output=True, text=True, timeout=5)
        return r.stdout.strip() or None if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


def updatable() -> tuple[bool, str | None]:
    if not (ROOT / ".git").exists():
        return False, "This server isn't a git checkout."
    if not PATH_UNIT.exists():
        return False, "Automatic updates aren't installed on this server (run infra/setup-vps.sh)."
    return True, None


async def _github(current: str | None) -> dict:
    async with httpx.AsyncClient(timeout=15, headers={"Accept": "application/vnd.github+json",
                                                      "User-Agent": "verlium-server"}) as c:
        head = (await c.get(f"https://api.github.com/repos/{REPO}/commits/{BRANCH}")).raise_for_status().json()
        out = {"latest": head["sha"], "latest_message": head["commit"]["message"].splitlines()[0][:200],
               "latest_date": head["commit"]["committer"]["date"], "behind": 0, "server_changed": False}
        if current and current != head["sha"]:
            cmp = await c.get(f"https://api.github.com/repos/{REPO}/compare/{current}...{head['sha']}")
            if cmp.status_code == 200:
                d = cmp.json()
                out["behind"] = d.get("ahead_by", 0)
                out["server_changed"] = any(f["filename"].startswith(("server/", "infra/"))
                                            for f in d.get("files", []))
            else:  # local commit unknown to GitHub (e.g. unpushed); treat as different
                out["behind"], out["server_changed"] = 1, True
        return out


@router.get("/update")
async def update_status():
    """Deployed commit vs GitHub main. Cached for 10 minutes (GitHub allows 60 unauthenticated calls an hour)."""
    current = await asyncio.to_thread(current_commit)
    ok, note = updatable()
    if _cache["data"] is None or time.time() - _cache["at"] > 600 or _cache["data"].get("current") != current:
        try:
            data = await _github(current)
        except Exception as e:
            data = {"latest": None, "behind": 0, "server_changed": False, "error": f"Can't reach GitHub: {e}"}
        _cache.update(at=time.time(), data={**data, "current": current})
    return {**_cache["data"], "current": current, "updatable": ok, "note": note,
            "pending": REQUEST_FILE.exists()}


@router.post("/update")
async def request_update():
    ok, note = updatable()
    if not ok:
        raise HTTPException(409, note)
    REQUEST_FILE.write_text(str(int(time.time())))
    _cache["data"] = None
    return {"ok": True, "message": "Update started. The server restarts when it's done."}
