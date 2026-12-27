# Verlium 3.0.0 handoff

The Flutter app and FastAPI server are both at 3.0.0 on `dev`. The base was `94ff0b1`. No production database migration, merge to main, release tag, installer publication or deployment was performed. Pushing dev alone does not trigger the main release workflow.

## What to try first

1. Open Study from Home and ask for a detailed explanation in any subject. Ask a short follow-up about one point. The tutor should pick up the example and match the new request. The reference conversation guided the behavior across subjects. There is no fixed lesson length or calculus template.
2. Select part of an answer and choose **Ask about this**. The separate discussion keeps the main thread intact. Study has a side pane on wider windows and a separate page on phones. Close it and check the reading position, draft and saved discussion. Notebook Chat also has its own side chats. Incognito side chats stay out of sync and local storage.
3. Try a worksheet or timed exam in **Practice**. Check the extracted question labels. Timed sessions unlock coaching after submission. Review mistakes and partial credit under **Review**. The progress estimate uses recent attempts and is not an exam prediction.
4. Choose a course under **Library**. Try sources, PDF region highlights, exports, downloads and offline quizzes. Offline reviews queue for sync. **Export backup** saves a portable text snapshot. It omits original binary files, media, provider credentials and chat attachments. Import creates a separate notebook and queues indexing.
5. **Library → Companion & school** contains optional briefing, rescheduling, quiet hours, source watching, school imports and device settings. Windows tray mode enables Ctrl+Alt+V. Android adds sharing, a widget and an optional quick capture notification.

## Rollout and checks

- Back up the target Oracle schema and blob directory. First run `python -m verlium.migrate` from `server` in a staging environment with its own database. It adds `study_records`, `notebooks.trashed_at` and `calendar_feeds.auth_enc`. Upgrade the server before distributing the client. Keep the existing encryption key for saved credentials.
- Check `/health` and configure a chat model. Use a disposable notebook to test cross-device side chats, deletion and restoration, source indexing, offline replay, snapshot import and scheduled reminders. Verify an older client can still use the existing notebook endpoints. Earlier permanent deletions are outside the new Trash feature.
- Confirm live tutor quality and provider behavior with short and long threads. Tests use simulated model replies. The research assistant uses two searches and source metadata. It does not read every full paper. Usage estimates cover up to 1,000 recent saved notebook answers where the provider returned counts.
- Test authorized school accounts separately. Yanhe timetable sync and DingTalk CalDAV are experimental. Lexue supports calendar links and a one-time Moodle token import if web services are enabled. No live school credentials were tested. Keep TLS enabled and avoid logging query strings containing calendar or file access tokens.
- Build and smoke-test Windows and Android on real devices before release. Check tray startup, capture, sharing, widget refresh and notification permissions. The Windows release build passed before the last UI changes. The Android activity and widget compiled against Android and Flutter libraries in isolation. No complete APK or signed installer was built.
- The next useful UI check is a long selected passage in the existing notebook Chat with both sidebars expanded. The Study screen has automated scroll and draft coverage. Narrow notebook layouts can still replace the main column with the side discussion. Verify the reading position after switching back.

## Local verification and code map

- From `server`, run `python -m pytest -q`. The local suite passed 108 tests.
- From `app`, run `flutter test` and `dart analyze lib test`. The local suite passed 104 tests. The optional saved-answer screenshot test needs `VERLIUM_RENDER` and was skipped.
- Conversation behavior lives in `server/verlium/conversation.py`, `rag.py` and `routers/chat.py`. Study endpoints and import/export are in `routers/study.py`, `export.py`, `school.py` and `companion.py`.
- In `app/lib`, see `widgets/study_desk.dart`, `state/study.dart`, `state/notebook_store.dart` and the new Study, Practice, Library, PDF and Companion screens. Regression coverage lives in `app/test/study_v3_test.dart` and `server/tests/test_study_v3.py`.
