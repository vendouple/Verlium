"""Single-user scheduling preferences and automatic review sessions. All DB dates are UTC."""
from datetime import datetime, timedelta, timezone

from . import db


async def settings():
    row = await db.fetch_one("SELECT payload FROM study_records WHERE id='companion' AND kind='settings' AND deleted=0")
    return row["payload"] if row else {}


def quiet(prefs, now):
    local = now + timedelta(minutes=prefs.get("offset", 0))
    start, end = prefs.get("start", 0), prefs.get("end", 0)
    return start <= local.hour < end if start <= end else local.hour >= start or local.hour < end


def slot(now, minutes, busy, deadline, offset):
    delta = timedelta(minutes=offset)
    local = now + delta
    start = local.replace(hour=9, minute=0, second=0, microsecond=0) - delta
    length = timedelta(minutes=minutes)
    for day in range(14):
        cursor = start + timedelta(days=day)
        close = cursor + timedelta(hours=12)
        while cursor + length <= min(close, deadline):
            if cursor >= now and all(cursor >= b or cursor + length <= a for a, b in busy):
                return cursor
            cursor += timedelta(minutes=30)
    return None


async def tick(prefs, now):
    if not prefs:
        return
    offset = prefs.get("offset", 0)
    local = now + timedelta(minutes=offset)
    if prefs.get("reschedule"):
        tasks = await db.fetch_all("SELECT a.id,a.effort_min,b.due_at deadline FROM planner_items a "
                                   "JOIN planner_items b ON a.parent_id=b.id WHERE a.origin='plan' AND a.status='open' "
                                   "AND a.deleted=0 AND b.deleted=0 AND b.status='open' AND NVL(a.end_at,a.due_at+1)<:t "
                                   "AND b.due_at>:t ORDER BY b.due_at", {"t": now})
        if tasks:
            rows = await db.fetch_all("SELECT due_at,end_at,effort_min FROM planner_items WHERE deleted=0 "
                                      "AND status='open' AND all_day=0 AND due_at<:until "
                                      "AND NVL(end_at,due_at+1)>:t", {"t": now, "until": now+timedelta(days=15)})
            busy = [(r["due_at"], r["end_at"] or r["due_at"] + timedelta(minutes=r["effort_min"] or 60)) for r in rows]
            for item in tasks:
                minutes = max(15, item["effort_min"] or 45)
                start = slot(now, minutes, busy, item["deadline"], offset)
                if start:
                    finish = start + timedelta(minutes=minutes)
                    await db.execute("UPDATE planner_items SET due_at=:d,end_at=:e,all_day=0,remind_at=:r,"
                                     "reminded_at=NULL WHERE id=:i AND status='open' AND due_at<:t",
                                     {"d": start, "e": finish, "r": start-timedelta(minutes=10), "i": item["id"], "t": now})
                    busy.append((start, finish))
    if prefs.get("nudges"):
        await db.execute("UPDATE planner_items SET remind_at=due_at-NUMTODSINTERVAL(GREATEST(NVL(effort_min,30)*2,60),"
                         "'MINUTE') WHERE deleted=0 AND status='open' AND kind IN ('assignment','task','exam') "
                         "AND due_at>:t AND remind_at IS NULL AND reminded_at IS NULL", {"t": now})
    if prefs.get("brief") and 7 <= local.hour < 12:
        key = "brief-" + local.date().isoformat()
        if not await db.fetch_one("SELECT id FROM planner_items WHERE id=:i", {"i": key}):
            upcoming = await db.fetch_all("SELECT title FROM planner_items WHERE deleted=0 AND status='open' "
                                          "AND due_at<:t AND kind IN ('task','assignment','exam','class') "
                                          "ORDER BY due_at FETCH FIRST 4 ROWS ONLY", {"t": now+timedelta(hours=24)})
            if upcoming:
                await db.execute("INSERT INTO planner_items (id,kind,title,remind_at,due_at,origin) "
                                 "VALUES (:i,'event',:title,:t,:t,'brief')",
                                 {"i": key, "title": "Today · " + " · ".join(r["title"][:70] for r in upcoming), "t": now})


async def available(limit):
    prefs = await settings()
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    if quiet(prefs, now):
        return 0
    if prefs.get("cap"):
        delta = timedelta(minutes=prefs.get("offset", 0))
        midnight = (now+delta).replace(hour=0, minute=0, second=0, microsecond=0)-delta
        sent = await db.fetch_one("SELECT COUNT(*) n FROM planner_items WHERE reminded_at>=:t", {"t": midnight})
        return min(limit, max(0, prefs["cap"]-sent["n"]))
    return limit


async def watch_sources():
    """Check selected web sources daily. Keep the indexed copy until the student approves a refresh."""
    import asyncio
    import logging
    from . import extract
    await asyncio.sleep(90)
    while True:
        try:
            if (await settings()).get("watch"):
                rows = await db.fetch_all("SELECT s.id,s.title,s.url,s.notebook_id FROM sources s "
                                          "JOIN notebooks n ON n.id=s.notebook_id WHERE n.deleted=0 AND s.deleted=0 "
                                          "AND s.kind='url' AND s.selected=1 AND s.status='ready'")
                for row in rows:
                    try:
                        previous = await db.fetch_one("SELECT content FROM sources WHERE id=:i", {"i": row["id"]})
                        current = await extract.from_url(row["url"])
                        if current.text.strip() and previous["content"].strip() != current.text.strip():
                            key = "update:" + row["id"]
                            if not await db.fetch_one("SELECT id FROM study_records WHERE id=:k", {"k": key}):
                                await db.execute("INSERT INTO study_records (id,kind,notebook_id,parent_id,payload) "
                                                 "VALUES (:k,'update',:nb,:p,:data)",
                                                 {"k": key, "nb": row["notebook_id"], "p": row["id"],
                                                  "data": {"title": row["title"], "text": "Web source changed"}})
                    except Exception:
                        logging.info("Could not refresh source %s", row["id"])
                    await asyncio.sleep(1)
        except Exception:
            logging.exception("Source update check failed")
        await asyncio.sleep(24 * 3600)
