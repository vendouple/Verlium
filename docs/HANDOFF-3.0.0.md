# Verlium 3.0.0 handoff

The Flutter app and FastAPI server are both at 3.0.0 on `dev`. The base was `94ff0b1`. The changes after `2f32e84` cover the handoff checks below. No production migration, merge to `main`, tag, publication or deployment was performed. A push to `dev` runs [Tests](https://github.com/vendouple/Verlium/actions/workflows/tests.yml?query=branch%3Adev) without running the release workflow.

## What to try first

1. Open Study from Home and ask for a detailed explanation in any subject. Ask a short follow-up about one point. The tutor should pick up the example and match the new request. The reference conversation guided the behavior across subjects. There is no fixed lesson length or calculus template.
2. Select part of an answer and choose **Ask about this**. The separate discussion keeps the main thread intact. Study has a side pane on wider windows and a separate page on phones. Close it and check the reading position, draft and saved discussion. Notebook Chat also has its own side chats. Incognito side chats stay out of sync and local storage.
3. Try a worksheet or timed exam in **Practice**. Check the extracted question labels. Timed sessions unlock coaching after submission. Review mistakes and partial credit under **Review**. The progress estimate uses recent attempts and is not an exam prediction.
4. Choose a course under **Library**. Try sources, PDF region highlights, exports, downloads and offline quizzes. Offline reviews queue for sync. **Export backup** saves a portable text snapshot. It omits original binary files, media, provider credentials and chat attachments. Import creates a separate notebook and queues indexing.
5. **Library → Companion & school** contains optional briefing, rescheduling, quiet hours, source watching, school imports and device settings. Windows tray mode enables Ctrl+Alt+V. Android adds sharing, a widget and an optional quick capture notification.

## What the automated checks cover

| Area | Checks |
| --- | --- |
| Notebook Chat | Select a long passage across paragraphs with both sidebars open at 1,280 and 1,600 logical pixels. Expand, resize and close the discussion. Check the reading position, both drafts and the cursor. Test touch selection and Back at 390 pixels. Continue the same discussion on two devices, reconnect and verify that each sent message appears once. Drafts stay on the device. |
| Study | Resume a 53-question lesson, retain the opening example and latest context, and continue an interrupted answer in place without sending the next draft. Exercise a simulated OpenAI-compatible stream with output limits, delayed cleanup and dropped connections. |
| Practice and Review | Keep timed coaching locked until submission, retry failed grading and report saves, preserve question labels and replay offline attempts on reconnect. Pending reviews and notebook discussions are scoped to the server URL. |
| Library | Restore linked notes, tags, discussions and bookmarks into a separate copy. Citations keep their numbers and open only sources in the copy. Reject incomplete Practice reports and unreadable lessons before import. Download a quiz, miss a question offline, retry it and sync both results once. Trash hides notebook contents and pauses queued jobs until restoration. Earlier deletions stay deleted. |
| PDF highlights | Drag in both directions, including at 2× zoom. Retry a lost save response and an unreadable preview. Check all four exported corners on rotated and cropped pages. Reject incomplete downloads before opening the file picker. |
| Oracle | Use a disposable Oracle Free database. Create a 2.1 schema with sample data, apply the upgrade twice, check health and authentication, make requests with 2.1 and 3.0 headers, and exercise indexing, backups, Trash, offline replay, PDF upload and export, calendars and reminders. |
| Native apps | Build Windows and wait for a responsive window. Verify temporary signatures and manifests on ARM64 and ARMv7 release APKs. On an Android 14 emulator, run a debug test entry point with the real activity and capture dialog. Check cold and warm shares, a PNG shared by URI, the Quick capture notification, widget data and sign-out cleanup. |

## Before rollout

- Back up the target Oracle schema and blob directory. First run `python -m verlium.migrate` from `server` in a staging environment with its own database. It adds `study_records`, `notebooks.trashed_at` and `calendar_feeds.auth_enc`. Upgrade the server before distributing the client. Preserve `VERLIUM_SECRET_KEY` for saved credentials and new calendar links.
- Check `/health` and configure a chat model. Use a disposable notebook to test cross-device side chats, deletion and restoration, source indexing, offline replay, snapshot import and scheduled reminders. Verify an older client can still use the existing notebook endpoints. Earlier permanent deletions are outside the new Trash feature.
- Confirm live tutor quality and provider behavior with short and long threads. Tests use simulated model replies. The research assistant uses two searches and source metadata. It does not read every full paper. Usage estimates cover up to 1,000 recent saved notebook answers where the provider returned counts.
- Test authorized school accounts separately. Yanhe timetable sync and DingTalk CalDAV are experimental. Lexue supports calendar links and a one-time Moodle token import if web services are enabled. School tests use synthetic credentials. Use HTTPS for the app server and private calendars. The app allows HTTP on loopback for development. Suppress query strings in reverse proxy logs as well as app logs.
- Calendar URLs can contain private tokens in the path or query. New links are encrypted. Existing 2.x URLs remain readable in their original storage format. The feed list omits URLs and hides legacy error details. Removing a feed clears its saved link and credentials. Removing a feed in the app also removes its imported events.
- Verify a release-signed upgrade on a physical Android phone, including a pinned widget, file sharing, permission prompts and notification taps. On a Windows desktop, check the installer, startup, close to tray, Ctrl+Alt+V, a conflicting shortcut and recovery after restarting Explorer. The development workflow publishes no installers.

## Local verification and code map

- From `server`, run `python -m pip install -e ".[dev]"` followed by `python -m pytest -q`. The local suite passed 145 tests with user warnings treated as errors.
- The separate `python -m pytest -q integration` rehearsal requires an empty, disposable `VERLIUM_CI` schema with Oracle Text access on local `FREEPDB1`. See the `oracle` job in [tests.yml](../.github/workflows/tests.yml) for `VERLIUM_TEST_ORACLE_PORT` and `VERLIUM_TEST_ORACLE_PASSWORD`. Keep this separate from staging and production.
- From `app`, run `flutter pub get`, `dart analyze lib test tool` and `flutter test`. The standard run has 145 tests plus one optional screenshot. To exercise it, point `VERLIUM_RENDER` at a saved Markdown answer and run `flutter test test/render_answer_test.dart --update-goldens`. Inspect the result under `test/shots/`. The local run used a synthetic geometry lesson.
- Conversation behavior lives in `server/verlium/conversation.py`, `rag.py` and `routers/chat.py`. Study endpoints and import/export are in `routers/study.py`, `export.py`, `school.py` and `companion.py`.
- In `app/lib`, see `widgets/study_desk.dart`, `state/study.dart`, `state/notebook_store.dart`, `state/companion.dart` and the Study, Practice, Library, PDF and Companion screens. Start with [notebook follow-ups](../app/test/notebook_followup_test.dart), [lesson continuation](../app/test/lesson_flow_test.dart), [provider streaming](../server/tests/test_tutor_transport.py) and the [Oracle rehearsal](../server/integration/test_oracle_rollout.py).
