# Verlium: agent handoff

Read this first, then `README.md` for running the project. Verlium is a FastAPI + Oracle server (`server/`)
and a Flutter app for Windows and Android (`app/`). The user is a university student at Beijing Institute
of Technology.

## The goal

Turn Verlium from a NotebookLM clone into a study companion that keeps the user's courses, assignments and
reminders in one app, so they don't have to track everything in their head. It stays a native app on
Windows and Android.

## The plan

### 1. Planner (to-do list and calendar)

- One to-do list and calendar across all courses, with each item tagged by course.
- A capture inbox: paste text, drop a PDF or screenshot, or share from another app. The AI pulls out tasks
  and dates, and the user confirms before anything is saved.
- Big assignments can be broken into subtasks spread across the days before the deadline.
- The academic calendar comes in from the school's PDF or a calendar link.
- Exam dates get a countdown and a revision schedule.

### 2. Chat actions

- The AI can add a task, a calendar event, a source or a note from inside the chat.
- Every change appears as a card the user can Accept, Edit or Dismiss.
- It also offers things on its own, for example "the midterm is on the 28th — add it?". Declined offers
  don't come back.

### 3. Background companion

- On Windows the app sits in the system tray, can start with Windows, sends notifications and has a
  quick-capture hotkey.
- Android gets push notifications and a "share to Verlium" entry.
- The server schedules the reminders, so they fire even with the app closed.
- Planned reminders: a morning brief, deadline nudges timed by how much work is left, and weak-area reviews.
- Quiet hours and a daily cap keep it from getting annoying.

### 4. Chat for problem sets

- **Side threads**: select part of an answer, ask about it in a panel beside the chat, and the main chat
  doesn't move.
- **Problem set mode**: new concepts come first, then one card per question. Each question is generated
  separately, so none get cut short. Solutions start hidden, and the user reveals a hint, then the next
  step, then the full solution.

### 5. Mistake log

Where the user got stuck is saved and turned into flashcards and spaced reviews.

### 6. Multiple subjects

- Each course is its own notebook, and the planner covers all of them.
- The AI can look things up in another course's notebook, for example Algebra while working in Calculus.
- A home chat sees every course, for questions like "what's due this week?".

### 7. Later

- A formula sheet per course, exam mode with past papers, and a "what's new versus high school" primer.
- Sync from the school's apps.

## Build order

1. Planner: tasks, calendar, capture inbox
2. Chat actions with approval cards
3. Tray, notifications, morning brief
4. Side threads and problem set mode
5. Mistake log and weak-area reviews
6. Cross-course lookup and home chat
7. Course extras, then the Yanhe/Lexue and DingTalk calendar connectors

## Decisions made

- **Go-ahead**: given. Start with step 1, the planner.
- **Phases**: phase 1 is the VPS/thin-client split plus the planner. Phase 2 is the chat redesign as a
  learning assistant, with answers laid out like ChatGPT's: see `docs/CHAT_STYLE_PLAN.md`. The app shell
  keeps its Google look on Windows and Android.
- **School app addresses** (confirmed by the user): `https://aita.yanhekt.cn/` (new Yanhe Ketang),
  `https://www.yanhekt.cn/` (old Yanhe Ketang) and `lexue.bit.edu.cn` (old Lexue, Moodle).
- **Android notifications**: keep the default, ntfy self-hosted on the VPS. It keeps everything on the
  user's own server and needs the ntfy app installed on the phone; Firebase is not used.

## Deployment: the backend runs on a VPS, not on the user's device

The user has a VPS in place. Treat this as the architecture for all new work.

**Server (`server/`)**
- Runs 24/7 on the VPS behind Caddy (HTTPS, `infra/Caddyfile`) as a systemd service
  (`infra/verlium.service`, uvicorn on 127.0.0.1:8000).
- The database is Oracle Autonomous DB. Its network allow-list must include the VPS's public IP
  (`docs/SETUP.md` step 1).
- On an Oracle Always Free VM, `infra/keepalive.sh` runs from cron so the VM isn't reclaimed.
- The VPS is an Oracle Cloud Always Free AMD micro VM: Ubuntu, 1 GB RAM, 1 OCPU, `ubuntu@140.245.117.48`.
  No domain yet, so HTTPS uses `140-245-117-48.sslip.io`. `infra/setup-vps.sh` sets it up (swap, ffmpeg,
  Caddy, `verlium` user, Python 3.12 venv via uv, systemd with a memory cap, firewall, keep-alive);
  `docs/SETUP.md` §4 has the steps. Keep `VERLIUM_WORKER_CONCURRENCY=1` and anything memory-hungry off
  this box.
- Not done yet: the script has not been run on the VPS. Ask the user which SSH key to use before
  connecting (see the agent memory note on the key).

**Apps (`app/`)**
- Windows and Android are thin clients. They store only the server URL and API token (Connect screen) and
  never run the backend. Everything below must work with the app closed or offline.

**What this means for the roadmap**
- Background work lives on the VPS: calendar feed sync (`planner.feed_loop()`), reminder scheduling, the
  morning brief and job processing (`worker.py`). Never on a device.
- Notifications are pushed from the VPS to devices through ntfy, which can run on the same VPS behind
  Caddy. The Windows tray app can also keep a connection open, but the server stays the source of truth
  for when reminders fire.
- Time zones: the VPS clock is UTC and not the user's local time. Store times as UTC (the planner already
  does) and have the app send its local time with offset (`now`). Save the user's IANA time zone in
  `app_settings`, so the server can schedule "8 am morning brief" and quiet hours without an app open.
- The capture inbox uploads files (PDFs, screenshots) from the device to the VPS. Caddy allows up to
  210 MB per request.
- School sync connectors (step 7) run from the VPS. Requests to the school's systems will come from the
  VPS's IP, which the school may block or treat as suspicious, especially if the VPS is outside China.
  Plan for the device to sign in and hand the session to the server, or for the device to fetch and
  upload. Test from the VPS before building.
- Security: the API is internet-facing and protected only by `VERLIUM_API_TOKEN`
  (`server/verlium/security.py`). Keep the token long and random, keep HTTPS, and don't add endpoints that
  skip `require_token`.

**Deploying an update**
SSH to the VPS and run `sudo /opt/verlium/infra/deploy.sh`. It pulls, installs dependencies (the planner
adds `icalendar` and `recurring-ical-events`), runs `verlium.migrate` (applies the v4 planner tables, safe
to re-run), restarts the service and checks `/health`.

## Status

Planner (step 1) is built on both sides. It has not yet run against the real database or on the VPS.

| Part | State |
| --- | --- |
| `server/verlium/schema.sql` | Done: v4 section adds `calendar_feeds` and `planner_items` with triggers |
| `server/pyproject.toml` | Done: adds `icalendar` and `recurring-ical-events` |
| `server/verlium/planner.py` | Done: date helpers, AI capture, AI "plan this", ICS parsing and sync, feed loop |
| `server/verlium/routers/planner.py` | Done: items CRUD + bulk, capture, plan, feeds (see "Planner API") |
| `server/verlium/main.py` | Done: router registered; `planner.feed_loop()` runs beside the worker |
| `server/tests/test_planner.py` | Done: dates, proposals, ICS with RRULE and all-day events (27 server tests pass) |
| `app/lib/state/planner_store.dart`, `screens/planner_screen.dart`, `widgets/planner_*.dart` | Done: Today / All tasks / Calendar tabs, course filter, editor, capture inbox with review, "Plan this", calendar links, home "Due soon" strip and Planner button. Phone layout: FABs and full-screen dialogs; desktop: header buttons and side-by-side calendar |
| `app/test/planner_test.dart` | Done: renders at phone and desktop sizes (22 app tests pass) |
| VPS | Deployed 2026-11-29: `https://140-245-117-48.sslip.io` (Caddy + Let's Encrypt), `/opt/verlium`, uploaded files in `/opt/verlium/server/data`, the free Autonomous DB `verlium` (Singapore) via the wallet. OCI security list opens TCP 80/443. The VM also runs the user's FRP server and game ports; leave those alone |
| Server self-update | `GET/POST /api/system/update` + `infra/verlium-update.path`/`.service`: the app prompts, the VPS pulls from GitHub and restarts |
| App builds | `.github/workflows/build-apps.yml` publishes APK + Windows installer as a release on each app change; `tests.yml` runs both test suites |
| App updates | `app/lib/state/updates.dart`: checks the latest release; Windows installs silently, Android opens the APK |
| 2.0.0: chat actions | Started: `server/verlium/chat_actions.py` gives the chat `suggest_studio` (Auto: offers a Studio output as a card the user creates; Off: never suggests) and `suggest_tasks` (proposes planner items with reminders; the user adds them). Actions are stored in `chat_messages.actions` and streamed as SSE `action`; the app's cards are `widgets/chat_action_cards.dart`, the setting is Settings → Chat tools (`/api/settings/chat-tools`). Still to do from step 2: adding sources and notes from the chat, a per-tool "always allow", and a structured-block fallback for models without tool calling |
| 2.0.0: reminders | `planner_items.remind_at`; `planner.reminder_loop()` pushes due ones to `VERLIUM_NTFY_URL` when set; the app shows the rest on the home screen (`GET /planner/reminders`, `POST /planner/items/{id}/reminded`) |
| Phase 2: chat style | Done in code (see `docs/CHAT_STYLE_PLAN.md` "Status"): prompt, text layout, native `matrix`/`compare`/`flow` visuals, the widget kit, the `check_maths` tool. Not yet tried against a real model |

Not done for the planner: an end-to-end run against Oracle, Android "share to Verlium" into the capture
inbox (step 3), and reminders (step 3).

### `planner.py` conventions

- Times are stored as naive UTC in plain `TIMESTAMP` columns.
- In the API, an all-day item's date is `"YYYY-MM-DD"`; any other time is ISO ending in `Z`. `parse_when()`
  and `fmt_when()` convert between the two. `row_out()` turns a DB row into the API shape.
- The client sends its local time with offset as `now` (e.g. `2026-11-28T14:03:00+08:00`). The model
  returns local `date` + `time`; `normalize_proposal()` converts that to UTC using the offset.
- `due_at` is the deadline for tasks, and the start for events and exams. `end_at` is the end of an event
  or the last day of a holiday or term.
- Courses are notebooks: `notebook_id` on an item is its course.
- `extract_items()` and `plan_item()` return proposals only. Nothing is saved until the user confirms.
- `material_text()` accepts pasted text plus one PDF, image or text file. Images are transcribed by the
  chat model, or by the Vision role when the chat model can't see images.
- `sync_feed()` upserts by `(feed_id, external_uid)`, keeps the user's edits to other fields, and
  soft-deletes events that vanished inside the synced window (30 days back, 365 ahead).

## Planner API (`/api/planner`, all need the bearer token)

- `GET /items?from=&to=&notebook_id=&include_done=&parent_id=`
- `POST /items`, `POST /items/bulk` (`{items: [...]}`), `PATCH /items/{id}` (status done sets `done_at`),
  `DELETE /items/{id}` (soft-deletes subtasks too)
- `POST /capture`: multipart `text`, `now`, optional `file` (PDF, image, text) -> `{items}` proposals
- `POST /items/{id}/plan` with `{now}` -> `{items}` proposed subtasks (with `parent_id`)
- `GET` / `POST /feeds`, `POST /feeds/{id}/sync`, `DELETE /feeds/{id}?keep_items=`

## Next steps

1. Try the planner end to end on the VPS: capture from a real brief, a
   syllabus PDF and a screenshot; add the Lexue calendar export link if the site offers it.
2. Step 2, chat actions, then step 3 (tray, ntfy notifications, Android share into capture).
3. Phase 2 follow-ups in `docs/CHAT_STYLE_PLAN.md` "Still to do": ask Verlium the three reference questions
   on the VPS and compare with ChatGPT, then tune the prompt.

## Implementation notes for later steps

- **Chat actions (2)**: tool calling now exists for `check_maths` (`mathcheck.py`, the tool rounds in
  `routers/chat.py`); add the planner tools the same way. Before that, the chat had no tool calling (`server/verlium/routers/chat.py`, `rag.py`). Add
  tools for adding a task or event, adding a source, saving a note and reading the planner. Reading needs
  no approval; every change does, with a per-tool "always allow" setting. Models without tool calling fall
  back to a structured block the app renders as the same card, the way charts already work.
- **Side threads (4)**: extend the existing thread and branch code in `routers/chat.py` (`branch_thread`)
  with a parent thread and an anchor (message id + quoted text) instead of copying the whole chat. The
  side thread's context is the quoted passage, its problem and its own history. Desktop: a right-hand
  panel; Android: a bottom sheet.
- **Problem set mode (4)**: a planner call splits the request into concepts and questions; each question is
  generated by its own job through `worker.py`. Add "check my work" (typed or photographed attempt → first
  wrong line) and an outline rail.
- **Mistake log (5)**: save hints revealed and wrong steps; feed the existing Studio flashcard and quiz
  generators and the weak-area reminders.

## School apps: what research found (for step 7)

| App | Automatic sync? |
| --- | --- |
| Yanhe Ketang / Lexue | Probably. Homework, submission status and class times are reachable through endpoints the school never published, using the user's own login. It could break whenever the site updates. |
| DingTalk | Calendar only, through its built-in CalDAV sync. Messages and class-group homework would need an admin. |
| ClassIn | No. Its API is for institutions only, so use the capture inbox instead (share or screenshot). |

Details:

- **Yanhe Ketang**: no official API. A community reference (github.com/1whoarei1/yanhe-api-reference,
  checked 2026-11-06) documents both versions:
  - New, `https://aita.yanhekt.cn/`: course list `GET /vlabpassportapi/v1/account-profile/course`; the
    day's classes `GET /courseapi/v2/course-live/get-my-course-day?day=YYYY-MM-DD` (start, end, room);
    lecture times `GET /courseapi/v3/portal-home-setting/get-sub-info`. Auth: Bearer token plus session
    cookie.
  - Old, `https://www.yanhekt.cn/` (API on `cbiz.yanhekt.cn`): course list `GET /v2/course/private/list`;
    live list `GET /v2/live/list?user_relationship_type=1` with scheduled start, end and location. Auth:
    a separate Bearer token plus an `Xclient` header.
  - No homework or announcements on Yanhe itself; homework is on Lexue.
- **Lexue, `lexue.bit.edu.cn`** (the user's homework is here): this is the old Lexue, a Moodle site.
  - The community reference covers it only lightly: logged-in session cookie, AJAX via
    `POST /lib/ajax/service.php` (needs `sesskey`), e.g. `core_course_get_enrolled_courses_by_timeline_classification`.
  - Homework endpoints are only documented for the new Lexue (`zy-eclass.bit.edu.cn`), so they don't apply.
  - Moodle normally has better options to check first, because standard Moodle provides them (verify on
    this site; the school may have disabled them):
    1. **Calendar export**: Calendar → Export calendar → "Get calendar URL" gives an ICS link with
       assignment due dates. If it works, it plugs straight into the planner's calendar feeds with no
       custom connector.
    2. Moodle's own AJAX functions for upcoming deadlines, such as
       `core_calendar_get_action_events_by_timesort`, using the user's session.
  - Login is the school's unified SSO, which is not documented. Reuse a session from an embedded browser
    on the device. Read-only. The user should check school rules before relying on automated access.
- **DingTalk**: calendar via built-in CalDAV. In the desktop app, Calendar settings → CalDAV sync →
  generate a username and password; the server is `calendar.dingtalk.com`; no admin needed. Messages,
  todos and class-group homework need an org admin to approve the official CLI or API, so use the capture
  inbox instead (Android share).
- **ClassIn**: the API is institution-only (SID and secret from the admin backend). No student access and
  no calendar export.

## Environment notes

- The repo's own README covers server setup. It needs Python 3.11+, an Oracle Autonomous DB and an
  OpenAI-compatible provider.
- Existing server tests: `cd server && python -m pytest -q` (20 passing before this work).
- The app needs a Flutter SDK with Dart ≥ 3.13 (Flutter 3.47.9 or later).
