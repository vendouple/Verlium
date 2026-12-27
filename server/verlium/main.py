"""Verlium API server. Run: uvicorn verlium.main:app --host 0.0.0.0 --port 8000"""
from __future__ import annotations

import asyncio
import contextlib
import logging
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, Header

from . import compat, db, planner, worker, companion
from .config import get_settings
from .routers import activity, chat, notebooks, notes, settings, sources, studio
from .routers import planner as planner_router
from .routers import system, study
from .security import require_token

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")


def _access_path_only(record: logging.LogRecord) -> bool:
    """Uvicorn logs (client, method, target, HTTP version, status). Media URLs can include a bearer token."""
    args = record.args
    if isinstance(args, tuple) and len(args) == 5 and isinstance(args[2], str):
        record.args = (*args[:2], args[2].partition("?")[0], *args[3:])
    return True


# Suppress credential-bearing query strings on both incoming and outgoing requests.
logging.getLogger("uvicorn.access").addFilter(_access_path_only)
logging.getLogger("httpx").setLevel(logging.WARNING)


@asynccontextmanager
async def lifespan(app: FastAPI):
    await db.open_pool()
    tasks = [asyncio.create_task(worker.run_forever(get_settings().worker_concurrency)),
             asyncio.create_task(planner.feed_loop()),
             asyncio.create_task(companion.watch_sources()),
             asyncio.create_task(planner.reminder_loop()),
             asyncio.create_task(system.auto_check_loop())]
    yield
    for task in tasks:
        task.cancel()
    for task in tasks:
        with contextlib.suppress(asyncio.CancelledError):
            await task
    await db.close_pool()


COMMIT = system.current_commit()  # the code this process is running; the app watches it change after an update

# The server's own version (X.Y.Z from server/pyproject.toml), separate from the app's.
app = FastAPI(title="Verlium", version=system.VERSION, lifespan=lifespan)

for r in (activity.router, notebooks.router, sources.router, notes.router, chat.router, settings.router, studio.router,
          planner_router.router, system.router, study.router):
    app.include_router(r, prefix="/api", dependencies=[Depends(require_token), Depends(compat.require_compatible_app)])


@app.get("/health")
async def health(x_verlium_app: str = Header(default="")):
    """Open to everyone (no token, no app check), so any app can see why it can't connect."""
    row = await db.fetch_one("SELECT 1 ok FROM dual")
    return {"ok": bool(row), "service": "verlium", "version": app.version, "commit": COMMIT,
            "compat": compat.info(), "app": compat.app_status(x_verlium_app.strip())}
