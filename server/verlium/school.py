"""Read-only school calendar adapters. Credentials never leave their fixed origin."""
from __future__ import annotations

import json
import re
from datetime import datetime, timedelta, timezone
from xml.etree import ElementTree

import httpx

from . import db, security

BEIJING = timezone(timedelta(hours=8))


def yanhe_events(data: dict, day: str) -> list[dict]:
    # A failed session can still return HTTP 200 and an empty list. Treating it
    # as a valid empty day would cancel previously imported classes.
    if (not isinstance(data, dict) or data.get("success") is False or data.get("error")
            or str(data.get("code", 0)) not in ("0", "200")):
        raise ValueError("Yanhe did not confirm a successful timetable request.")
    rows = data.get("data")
    if isinstance(rows, dict):
        rows = rows.get("list", rows.get("records", rows.get("courses")))
    if not isinstance(rows, list):
        raise ValueError("No timetable returned. Check Yanhe authorization or import an exported timetable.")

    def timestamp(value):
        if isinstance(value, (float, int)) or str(value).isdigit():
            t = int(value)
            return datetime.fromtimestamp(t / 1000 if t > 10**11 else t, timezone.utc).replace(tzinfo=None)
        text = str(value)
        dt = datetime.fromisoformat(day + "T" + text if len(text) <= 8 else text)
        return (dt if dt.tzinfo else dt.replace(tzinfo=BEIJING)).astimezone(timezone.utc).replace(tzinfo=None)

    out = []
    for r in rows:
        start = timestamp(r.get("start_time") or r.get("startTime") or r.get("start"))
        end = r.get("end_time") or r.get("endTime") or r.get("end")
        title = r.get("course_name") or r.get("courseName") or r.get("name") or r.get("title")
        if not title:
            raise ValueError("Unknown Yanhe timetable format")
        out.append({"title": str(title)[:500], "due_at": start, "end_at": timestamp(end) if end else None,
                    "notes": r.get("classroom") or r.get("room"), "all_day": False,
                    "external_uid": f"yanhe-{r.get('id') or title}@{start.isoformat()}"[:900]})
    return out


async def read(feed, start, end):
    from .planner import parse_ics
    row = await db.fetch_one("SELECT auth_enc FROM calendar_feeds WHERE id=:id", {"id": feed["id"]})
    creds = json.loads(security.decrypt(row["auth_enc"]))
    async with httpx.AsyncClient(timeout=20, follow_redirects=False) as client:
        events = []
        if feed["url"] == "school:yanhe":
            midnight = datetime.now(BEIJING).replace(hour=0, minute=0, second=0, microsecond=0)
            start = midnight.astimezone(timezone.utc).replace(tzinfo=None)
            end = start + timedelta(days=7)
            for offset in range(7):
                day = (midnight.date() + timedelta(days=offset)).isoformat()
                response = await client.get("https://aita.yanhekt.cn/courseapi/v2/course-live/get-my-course-day",
                                            params={"day": day}, headers={"Authorization": "Bearer " + creds["token"],
                                                                          "Cookie": creds["account"]})
                response.raise_for_status()
                events.extend(yanhe_events(response.json(), day))
        elif feed["url"] == "school:dingtalk":
            user = creds["account"]
            if not re.fullmatch(r"[a-zA-Z0-9_-]+", user):
                raise ValueError("Use your CalDAV account ID")
            report = f"""<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
            <d:prop><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR">
            <c:comp-filter name="VEVENT"><c:time-range start="{start:%Y%m%dT%H%M%SZ}" end="{end:%Y%m%dT%H%M%SZ}"/>
            </c:comp-filter></c:comp-filter></c:filter></c:calendar-query>"""
            response = await client.request("REPORT", f"https://calendar.dingtalk.com/dav/{user}/primary/",
                                            auth=(user, creds["token"]), content=report,
                                            headers={"Depth": "1", "Content-Type": "application/xml"})
            response.raise_for_status()
            root = ElementTree.fromstring(response.content)
            if root.tag != "{DAV:}multistatus":
                raise ValueError("Unexpected calendar response")
            for result in root.findall("{DAV:}response"):
                entry = result.find(".//{urn:ietf:params:xml:ns:caldav}calendar-data")
                if entry is None or not entry.text:
                    raise ValueError("Incomplete calendar response")
                events.extend(parse_ics(entry.text.encode(), start, end))
        else:
            raise ValueError("Unknown connection")
        return events, start, end


LEXUE = "https://lexue.bit.edu.cn"


async def moodle(client, token: str, function: str, **params):
    response = await client.post(f"{LEXUE}/webservice/rest/server.php", data={
        "wstoken": token, "wsfunction": function, "moodlewsrestformat": "json", **params})
    response.raise_for_status()
    data = response.json()
    if isinstance(data, dict) and ("exception" in data or "errorcode" in data):
        raise ValueError("This web service is unavailable.")
    return data


def resource(file: dict):
    """Return only same-origin, supported Moodle resources. Never accept download URLs from the app."""
    from urllib.parse import urlsplit
    from hashlib import sha256
    url = file.get("fileurl") or ""
    parsed = urlsplit(url)
    name = file.get("filename", "")
    if (parsed.scheme != "https" or parsed.netloc != "lexue.bit.edu.cn"
            or not parsed.path.startswith("/webservice/pluginfile.php/")
            or not name.lower().endswith((".pdf", ".txt", ".md", ".csv"))):
        return None
    return {"id": sha256(parsed.path.encode()).hexdigest(), "title": name[:500],
            "url": LEXUE + parsed.path, "bytes": file.get("filesize") or 0}


async def moodle_courses(client, token):
    info = await moodle(client, token, "core_webservice_get_site_info")
    courses = await moodle(client, token, "core_enrol_get_users_courses", userid=int(info["userid"]))
    return [{"id": int(c["id"]), "title": c["fullname"]} for c in courses]


async def moodle_files(client, token, course):
    sections = await moodle(client, token, "core_course_get_contents", courseid=course)
    files = {}
    for section in sections:
        for module in section.get("modules", []):
            for f in module.get("contents", []):
                row = resource(f)
                if row:
                    files[row["id"]] = row
    return files


async def moodle_assignments(client, token, course):
    data = await moodle(client, token, "mod_assign_get_assignments", **{"courseids[0]": course})
    result = []
    for c in data.get("courses", []):
        if int(c["id"]) != course:
            continue
        for a in c.get("assignments", []):
            due = int(a.get("duedate") or 0)
            result.append({"title": a["name"], "kind": "assignment",
                           "notes": f"{LEXUE}/mod/assign/view.php?id={int(a['cmid'])}",
                           "due_at": datetime.fromtimestamp(due, timezone.utc).isoformat() if due else None,
                           "all_day": False})
    return result


async def moodle_download(client, token, file):
    limit = 25 * 1024 * 1024
    if file["bytes"] > limit:
        raise ValueError("Large file")
    buf = bytearray()
    async with client.stream("GET", file["url"], params={"token": token}) as response:
        response.raise_for_status()
        if "html" in response.headers.get("content-type", ""):
            raise ValueError("Sign-in required")
        async for chunk in response.aiter_bytes():
            if len(buf) + len(chunk) > limit:
                raise ValueError("Large file")
            buf.extend(chunk)
    if not buf or (file["title"].lower().endswith(".pdf") and not buf.startswith(b"%PDF-")):
        raise ValueError("Invalid course file")
    return bytes(buf)
