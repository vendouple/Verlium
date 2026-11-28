# Verlium: agent handoff

Read this first, then `README.md` for running the project. Verlium is a FastAPI + Oracle server (`server/`)
and a Flutter app for Windows and Android (`app/`). The user is a university student. The goal is to turn
Verlium from a NotebookLM clone into a study companion: chat built for working through problem sets, plus
one planner for every course's deadlines, with reminders.

## Deployment: the backend runs on a VPS, not on the user's device

The user has a VPS in place. Treat this as the architecture for all new work:

- **Server (`server/`)**:
  - Runs 24/7 on the VPS behind Caddy (HTTPS, `infra/Caddyfile`) as a systemd service
    (`infra/verlium.service`, uvicorn on 127.0.0.1:8000).
  - The database is Oracle Autonomous DB. Its network allow-list must include the VPS's public IP
    (`docs/SETUP.md` step 1).
  - On an Oracle Always Free VM, `infra/keepalive.sh` runs from cron so the VM isn't reclaimed.
  - The `infra/` files were written for the Oracle Cloud A1 VM the docs planned. If the VPS is something
    else, ask the user for the provider, OS and domain, then adjust paths and user names.
  - `docs/SETUP.md` §4 still calls production "a later phase, to be added". Update it to match the real
    VPS setup.
- **Apps (`app/`)**: Windows and Android are thin clients. They store only the server URL and API token
  (Connect screen) and never run the backend. Everything below must work with the app closed or offline.
- **What this means for the roadmap**:
  - Background work lives on the VPS: calendar feed sync (`planner.feed_loop()`), reminder scheduling,
    the daily brief and job processing (`worker.py`). Never on a device.
  - Notifications are pushed from the VPS to devices: ntfy (can be self-hosted on the same VPS) or
    Firebase. The Windows tray app can also keep a connection open, but the server stays the source of
    truth for when reminders fire.
  - Time zones: the VPS clock is UTC and not the user's local time. Store times as UTC (the planner
    already does) and have the app send its local time with offset (`now`). Save the user's IANA time zone
    in `app_settings`, so the server can schedule "8 am daily brief" and quiet hours without an app open.
  - The capture inbox uploads files (PDFs, screenshots) from the device to the VPS. Caddy allows up to
    210 MB per request.
  - School sync connectors (step 7) run from the VPS. Requests to school systems such as Lexue/Yanhe or
    DingTalk will come from the VPS's IP, which the school may block or treat as suspicious, especially if
    the VPS is outside China. Plan for the device to sign in and hand the session to the server, or for
    the device to fetch and upload. Test from the VPS before building.
  - Security: the API is internet-facing and protected only by `VERLIUM_API_TOKEN`
    (`server/verlium/security.py`). Keep the token long and random, keep HTTPS, and don't add endpoints
    that skip `require_token`.
- **Deploying an update**:
  1. SSH to the VPS and run `git pull` in `/opt/verlium`.
  2. In `server/`, run `.venv/bin/pip install -e .` (the planner adds `icalendar` and
     `recurring-ical-events`).
  3. Run `.venv/bin/python -m verlium.migrate`. It applies the v4 planner tables and is safe to re-run.
  4. Run `sudo systemctl restart verlium`.

## Status

Planner phase (step 1) has started on the server only. Not run against a database, not committed.

| File | State |
| --- | --- |
| `server/verlium/schema.sql` | Done: v4 section adds `calendar_feeds` and `planner_items` with triggers |
| `server/pyproject.toml` | Done: adds `icalendar` and `recurring-ical-events` |
| `server/verlium/planner.py` | Written, untested: date helpers, AI capture, AI "plan this", ICS parsing and sync, feed loop |
| `server/verlium/routers/planner.py` | Not started |
| Register router + start `planner.feed_loop()` in `server/verlium/main.py` lifespan | Not started |
| Unit tests in `server/tests/` | Not started |
| Flutter planner UI | Not started |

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

## Next steps for the planner

1. **Router** `server/verlium/routers/planner.py`, following `routers/notes.py`:
   - `GET /planner/items` with optional `from`, `to`, `notebook_id`, `include_done`
   - `POST /planner/items` and `POST /planner/items/bulk`
   - `PATCH /planner/items/{id}`; setting status to done sets `done_at`
   - `DELETE /planner/items/{id}`, which also deletes its subtasks
   - `POST /planner/capture`, multipart with `text`, `now` and an optional `file`; returns `{items}`
   - `POST /planner/items/{id}/plan` with body `{now}`; returns `{items}`
   - `GET`, `POST` and `DELETE /planner/feeds`, plus `POST /planner/feeds/{id}/sync`
2. **Wire up** the router in `main.py`, and start `planner.feed_loop()` as a task in the lifespan.
3. **Tests**: `parse_when`, `local_to_api`, `normalize_proposal`, and `parse_ics` on a small inline ICS with
   an RRULE and an all-day event. These need no DB.
4. **Flutter**:
   - `PlannerScreen` with three tabs:
     - Today: overdue, today, next 7 days, exam countdowns
     - All tasks: grouped by date, filter by course
     - Calendar: month grid and a day list
   - An item editor dialog.
   - A capture dialog: paste text, pick a file, or paste an image, then a review list with checkboxes and
     editable fields before saving.
   - A "Plan this" action that shows proposed subtasks for confirmation.
   - Calendar-feed management.
   - An entry from the home screen header, plus a "Due soon" strip on the home screen.
   - Patterns to copy: `lib/api/api.dart`, `lib/api/models.dart` (`_dt` helper), `lib/screens/memory_screen.dart`,
     theme tokens via `context.v` and `vText()`.

## Full roadmap (agreed with the user)

1. **Planner** (tasks, calendar, capture inbox): above.
2. **Chat actions**: the model can call tools (add task or event, add source, save note, read the planner).
   Every change appears as an Accept / Edit / Dismiss card. Per-tool "always allow" in settings. Declined
   offers are not repeated. Models without tool calling fall back to a structured block the app renders
   as the same card.
3. **Background companion**:
   - Windows: tray icon, start with Windows, native notifications, global quick-capture hotkey.
   - Android: push notifications (ntfy or Firebase, user hasn't chosen), "share to Verlium", optional widget.
   - Server: schedules all reminders (daily brief, deadline nudges scaled by effort, weak-area reviews),
     with quiet hours and a daily cap.
4. **Chat for problem sets**:
   - Side threads: select text in an answer, ask in a side panel anchored to it, and the main chat
     doesn't scroll. Extend the existing thread and branch code in `routers/chat.py` with a parent
     thread and anchor.
   - Problem set mode: a concepts section, then one card per question, each generated separately so it
     isn't truncated. Solutions are hidden, with progressive hint → next step → full solution, an
     outline rail, and "check my work".
5. **Mistake log** feeding flashcards, quizzes and spaced weak-area reviews.
6. **Cross-course**: the chat can search another notebook's sources; a home chat sees all courses.
7. **Later**: formula sheet, exam mode with past papers, high-school → university "bridge" primer, and sync
   connectors.

## Chat visual style (new requirement, applies to step 4 and the chat in general)

The user strongly prefers how ChatGPT presents explanations over Claude and Gemini, and wants it
replicated. Reference screenshots are in `docs/ui/chat-style-refs/` (01–05). Five more were shared but not
saved: the flow diagram, "Question 1 / Given", two "Step 1: Solve Ly = b" shots and the L-multipliers
legend card. Ask the user to add them as 06–10. From all ten screenshots of a ChatGPT answer on LU
factorization, the patterns are:

- **Document-like structure**: big section headings ("Part 1 — Revision and new concepts"), numbered
  subheadings ("3. New concept: …"), short plain sentences between blocks, and an overview table at the
  top (e.g. "Questions | What you need to do").
- **Revision before new material**: a "High-school revision" section links to prior knowledge, then each
  "New concept" is labelled as such.
- **Maths**: display equations centred on their own lines, with lots of vertical space. One step per line.
  Each intermediate result is boxed (`\boxed{y_1 = 9}`). Matrices are written out with `\underbrace`
  labels (A, x, b). A key formula is boxed as a takeaway ("Every question uses these two equations").
- **Visual cards** (the most important ask):
  - Side-by-side rounded cards comparing two concepts, e.g. Lower vs Upper triangular matrix.
  - Each card has a matrix drawn as a grid of rounded cells with brackets. Highlighted cells are tinted
    (green for L, blue for U), zero cells are grey, and a caption sits below.
  - A forward vs back substitution card pair with a coloured arrow (down green, up blue) beside the matrix
    and the variable order (y₁ → y₂ → y₃).
  - A matrix card with a colour legend: dots with labels such as "Multipliers from Gaussian elimination"
    and "Diagonal entries are set to 1".
- **Flow diagram**: a vertical stack of rounded boxes joined by ↓ arrows (Original problem → Factorize A →
  Step 1 → Step 2 → Final answer). Key steps are tinted green or blue, each with a title, an equation and
  a one-line caption.
- **Worked questions**: "Question 1" heading, a "Given:" block, then "Step 1: Solve Ly = b". The steps
  convert the matrix to equations, solve row by row with substitutions written out, and box each result.

Implementation hints:

- The app already renders LaTeX (`flutter_math_fork`), charts (`widgets/chart_view.dart`), HTML widgets
  (`widgets/html_widget_view.dart`) and rich blocks (`widgets/rich_content.dart`). The system prompt in
  `server/verlium/rag.py` (around line 120) already tells the model how to format maths and charts.
- Add new fenced block types the model can emit and the app renders natively, for example:
  - `matrix-card`: cells, per-cell tint, caption, optional arrow and legend
  - `compare`: two or more cards side by side, stacked on phones
  - `flow`: titled steps with equation, caption, tint and ↓ connectors
  - `callout`: key takeaway / boxed formula
- Teach the model, in `rag.py`, when to use each block, plus the document structure above.
- Add golden or widget tests like `app/test/visuals_render_test.dart`.

## Facts from research (for the sync connectors, step 7)

- **Yanhe Ketang / Lexue (Beijing Institute of Technology)**: no official API. A community reference
  (github.com/1whoarei1/yanhe-api-reference, checked 2026-11-06) documents the new Lexue at
  `zy-eclass.bit.edu.cn`:
  - `GET /api/my-courses`
  - `GET /api/courses/{id}/homework-activities`
  - `GET /api/course/{id}/homework/submission-status`
  - `GET /api/activities/{id}`

  Due-date field not confirmed. Class times come from `aita.yanhekt.cn`
  `GET /courseapi/v2/course-live/get-my-course-day?day=YYYY-MM-DD`. Login is the school's SSO, so reuse a
  session from an embedded browser. Read-only. The user should check school rules.

  The user wrote the first app's address as "ite.yanhe.kt.cn", which matched nothing. Ask for the exact
  address, and whether homework lives in the new or old Lexue (`lexue.bit.edu.cn`).
- **DingTalk**: calendar via built-in CalDAV. In the desktop app, Calendar settings → CalDAV sync →
  generate username and password; the server is `calendar.dingtalk.com`; no admin needed. Messages, todos
  and class-group homework need an org admin to approve the official CLI or API, so use the capture inbox
  instead (Android share).
- **ClassIn**: the API is institution-only (SID and secret from the admin backend). No student access and
  no calendar export, so use the capture inbox.

## Environment notes

- The repo's own README covers server setup. It needs Python 3.11+, an Oracle Autonomous DB and an
  OpenAI-compatible provider.
- Existing server tests: `cd server && python -m pytest -q` (20 passing before this work).
- The app needs a Flutter SDK with Dart ≥ 3.13 (Flutter 3.47.9 or later).
