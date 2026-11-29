# Mobile UI survey (for 1.2.0)

Captured 2026-11-29 from the 1.1.0 code, Flutter web build at 390×844 (iPhone 14 size), dark theme.
The phone layout is chosen by width only (`notebook_screen.dart`: ≤1050 px → tabs), so this matches what
Android shows, apart from native touch details.

| # | Screen | What's wrong on a phone |
|---|--------|-------------------------|
| 01 | Home | "Recent notebooks" title runs into the "New notebook" button. The empty "Due soon" card takes up a lot of the first screen. |
| 02 | Chat, empty | Composer is one row: attach · text · `Auto` effort pill · "0 sources" · send. The text gets about 110 px, so the hint wraps onto 3 lines. Under the app bar there are 3 more bars (tabs, chat bar, disclaimer), so about 190 px of chrome before any content. |
| 03 | Effort popup | A desktop-style anchored menu with a slider; tick labels are 10 px and the targets are small. It also covers the composer. Should be a bottom drawer. |
| 04 | Incognito | Two banners (top card + footer line replacing the disclaimer) plus the header title change. Wanted: drop both banners and show a dotted border instead. |
| 05 | Typing | Typed text wraps every 2–3 words because the inline controls eat the width. |
| 06 | Responding | "Thinking…" with a bare spinner; the step text is cut off. No sense of *what* it's doing. Good spot for the activity animations (book page turning = reading sources, pencil = writing). |
| 07 | Answer | Fine overall. The action row (Save to note / copy) is small for thumbs. |
| 08 | Sources tab | A desktop panel card inside a tab: double padding, "Sources" title repeated under the tab of the same name. The processing spinner is a 4 px dot. |
| 09 | Studio tab | Same repeated title. The 2-column tiles work. The "Add note" FAB covers the empty-state text when the list grows. |
| 10 | Settings menu | Desktop popup menu from the gear. On a phone this should be a bottom sheet or a full settings page. |
| 11 | Chat history | A small anchored popup ("Chats in this notebook"). Phone apps use a drawer, the way ChatGPT/Claude use a left drawer for history. |
| 12 | Planner | Two stacked FABs (✦ and +); a tooltip stays stuck after a tap ("Calendar links"). Tooltips show on every tap across the app. |
| 13 | Notification | A `SnackBar` ("Copied") lands **on top of the composer**. |

## Notifications: three systems today
1. `toast()` in `common.dart` → Material `SnackBar`, floating at the bottom centre (31 call sites).
2. Activity toasts in `activity_panel.dart` → slide in from the left, with a green/red/amber stripe, bottom-left, max 360 wide.
3. Activity "N working…" pill → `left: 12, bottom: 12`, right where the composer's attach button is on phones.

Proposal: one `notify(context, msg, level:)` API that renders a single style. On phones that's a compact pill
at the top (under the app bar, like iOS/Android chat apps), auto-dismiss, swipe to dismiss. On desktop it
keeps the current bottom-left position. The "working" state moves out of a floating pill into a slim
progress line under the app bar (tap → activity sheet).

## Proposed 1.2.0 scope (to confirm)
- **Composer, phones**: two rows. Row 1 is the text field across the full width (grows up to ~6 lines). Row 2 is
  `+` (sheet: Camera / Photos / Files) · effort chip (opens a drawer) · spacer · dictation mic · send.
  "N sources" moves into the effort/options drawer or the Sources tab badge.
- **Top bar, phones**: one bar only. ☰ (chat history drawer) · notebook title (tap → Sources/Studio as
  a segmented switch or bottom tabs) · new chat · ⋮. The disclaimer becomes a one-time hint, not permanent.
- **Incognito (phone and desktop)**: remove the banner and the footer text; dashed border around the chat area
  and an icon in the header.
- **Drawers**: effort, settings, chat history and attach become bottom/side sheets on phones (`showModalBottomSheet`
  with a drag handle).
- **Tooltips**: off on touch devices (long-press only).
- **Activity animations**: small looping icons for each step type: page-turning book (reading sources), pencil
  writing (drafting), magnifier (searching), gear (running a tool). Used in the thinking row and the activity sheet.
- **Memory embeddings (server)**: today `memory.py` sends the **40 most recent** memories into the prompt
  (`ORDER BY created_at DESC`), no matter what the chat is about. Plan: store an embedding for each memory
  (same Pollinations embed path the source chunks use), then pick the top-k by cosine similarity to the user's
  message, plus a few pinned/recent ones, and backfill the existing rows.
- **Dictation**: needs a speech-to-text package (e.g. `speech_to_text`) and mic permissions on Android.
  New dependency, so this needs your OK.
