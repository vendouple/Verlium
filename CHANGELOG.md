# Changelog

## 3.0.0

- Chat and Study adapt to the current question across subjects. Open a separate discussion about a passage, resume conversations, compare replies, bookmark answers and export a chat.
- Keep your reading position and unsent draft when switching discussion views. Continue a cut-off Study answer in place. When two devices add replies to the same notebook discussion, both exchanges survive reconnection.
- Study adds reviews, a mistake history, topic progress, adaptive problem sets, worksheet imports and timed exams with partial credit and staged explanations.
- Library adds search, source tags, linked notes, PDF highlights, offline copies, text backups, notebook Trash and usage estimates.
- Planner adds recurring copies, snoozing, optional briefings and rescheduling. Desktop and Android add quick capture. School imports depend on authorized access.
- New calendar links are encrypted on the server. School connections and calendar link setup require HTTPS for remote app servers.
- The server needs a schema upgrade before using the new features. See the [3.0.0 handoff](docs/HANDOFF-3.0.0.md) for rollout steps and verification limits.

## 2.1.0

**Ask about: a sub chat of its own**
- *Ask about this*, *Ask about this answer* and *Ask about an area* now open a **sub chat**: a separate chat
  about that answer, like a sub-agent of the main chat. It carries the conversation up to that answer, so it
  knows what you were talking about, but nothing you ask in it is added to the main chat.
- **Phones**: it opens as a new chat page. Back returns you to the main chat, where you left it.
- **Desktop**: it opens beside the chat, so you can read the answer and ask about it side by side. *Fill the
  chat column* gives it the whole column; it does that by itself when the window is narrow. Esc closes it.
- Each answer lists its sub chats under it as chips with their first question. Tap one to pick up where you
  left off. They're kept on the device for each notebook, and a sub chat you never asked anything in isn't kept.
- There's also a new *Ask about this answer* button next to Copy under each answer.

**Splash screen and app icon**
- Verlium has its own icon instead of Flutter's: an open book with a spark on the blue-to-violet gradient. On
  Android it's an adaptive icon, and it follows the theme when themed icons are on (Android 13+). On Windows
  it's the window, taskbar and file icon.
- A splash screen while the app starts: the system splash on Android, then the book opening as the app loads,
  fading into the first screen. It uses the page colour of your light or dark mode. The in-app logo is the
  same mark.

## 2.0.0

**Updates and What's new**
- A new version now opens its own *What's new* once: a popup on Windows and a drawer on phones, with the notes
  for every version since yours and the *Update and restart* (Windows) or *Download* (Android) button.
- Server updates work the same way: a popup or drawer with the changes waiting on GitHub, what's new since the
  server's version, and *Update server*. The home-screen cards stay; tapping them opens it again.
- The changelog (Settings → What's new, and *Changelog* in Server & updates) is a drawer on phones and a popup on
  desktop. The newest version is open; past versions are folded cards below it. Scrolling down to them, or
  opening one, takes the drawer or popup full screen.
- Release tags are now plain `v2.0.0` (no `-build.N`). Apps from 1.4.0 read them; 1.3.x apps need to update to
  1.4.0 first.

**Material 3 Expressive**
- A more expressive look throughout: heavier, tighter headlines; larger, rounder shapes (dialogs, sheets, cards,
  fields); buttons that morph from a pill to a rounded square while pressed; notebook cards that squish when
  pressed and spring back; the wavy 2024 progress indicators and sliders; switches with a tick and cross; and a
  fade-through page transition. Update, reminder and chat cards carry a springy scalloped icon badge.

**Chat tools: Studio from the chat**
- The chat can suggest a quiz, flashcards, a report or PDF, an infographic, slides, a mind map, a data table or
  an audio or video overview made from the notebook's sources: when you ask for one, or when it would help
  (revising for a test, a long topic). It shows a card under the answer with *Create* and *Not now*; nothing is
  made until you tap Create. The card then shows its progress and opens it when it's ready. A report is how you
  get a PDF: it exports to PDF.
- Settings → **Chat tools** → *Studio from the chat*: **Auto** (the default: it can suggest) or **Off** (it
  never suggests).

**Chat tools: to-dos and reminders**
- Mention work you have to do ("the lab report is due Friday", "remind me to review chapter 3 tomorrow") and
  the chat offers to add it to your planner, with the date and a reminder. Pick the items you want and tap
  *Add*; nothing is saved until you do.
- The chat knows what's due in your planner over the next four weeks, so it can remind you of a deadline when
  it's relevant and won't suggest something that's already there.
- Planner items have a **Remind** time (in the editor). Due reminders show at the top of the home screen with
  *Done* and *Got it*. With `VERLIUM_NTFY_URL` set on the server, they're also pushed to the ntfy app, so they
  arrive with Verlium closed.
- Settings → Chat tools → *To-do suggestions* turns this off.

**Web search: set up once, then chat**
- The web search (MCP) setup moved to Settings → Models & providers → *Web search (MCP)*, next to your other
  providers. As before it's saved on the server with the key encrypted, so every device uses it.
- *Find on the web* is now a chat: say what you want ("lecture notes on eigenvalues"), get source cards with what
  each one offers, then keep going ("only videos", "something more advanced") and each answer brings new ones
  without repeating earlier finds. Tick sources across the whole chat and add them all at the end.
- **Add sources** is full screen on phones.

**Ask about an area**
- Fixed: it failed most of the time, on phones and on desktop. The whole answer was rendered at full screen
  density to cut the box out of it, which goes past the graphics card's size limit on any long answer; now only
  the boxed area is rendered. It also waits for the screen to finish drawing first, and the picture uses the page
  colour, so in light mode the model no longer gets dark text on a black background.

**Smaller Android download**
- One APK per CPU type instead of one carrying all of them: `verlium-android.apk` for 64-bit phones (nearly all)
  and `verlium-android-armv7.apk` for older 32-bit ones; the updater picks the right one. Native libraries are
  stored compressed, the Dart code is obfuscated with its debug symbols left out, and R8 removes unused Java code
  and resources.

**Compatibility**
- Server 2.0.0 adds fields and endpoints only, so 1.3.x and 1.4.x apps keep working with it (without the chat
  cards). App 2.0.0 works with older servers too: Chat tools says the server needs updating, and there are no
  reminders.
- Run `python -m verlium.migrate` (deploy.sh does) for the new columns: `chat_messages.actions`,
  `planner_items.remind_at` and `reminded_at`.

## 1.4.0

**Answers like ChatGPT's**
- One chat that works out what you need from your message, with nothing to pick:
  - **Talk:** everyday questions, advice and opinions get a direct, natural answer.
  - **Teach:** homework, "explain", "I don't understand" or a photo get a full lesson.
  - **Guide:** "let me try", "check my work" get one step at a time, with your attempt checked.
  - **Write:** a report, script or essay draft is written in full to your requirements.
  - **Check:** "does this meet the requirements?" gets an item-by-item check.
  - If you said earlier in the chat how you want answers ("just give me what to write"), it keeps doing that.
- When teaching, Verlium explains the way ChatGPT does instead of writing a compressed version of the same
  lesson. Before each step it says what it is aiming for and shows the calculation itself, including the last
  step before each result. It defines every symbol, shows a new idea on an example before naming it, recalls
  rules you may have forgotten before using them, links to earlier work in the chat, and points out the trick,
  the common mistake and the special case.
- Notes for each subject: maths, physics, chemistry, literature, essays, language worksheets (answer tables with
  pinyin and English) and code (for beginners: the corrected code with each change pointed out, a trace of why it
  works, the expected output and the exact online-judge format).
- **Cards:** each question's given values and its final answer appear in titled boxes (green for the answer),
  like ChatGPT's, next to the diagrams, charts, interactive widgets and an end-of-lesson quiz. The working always
  stays in the text. Apps before 1.4.0 get the same answers without cards.
- A photo sent with no message is treated as "help me with this" (it used to be asked "What's in this image?",
  so it described the page instead of doing it). A new photo that continues earlier work answers only the new
  part.
- Fixed: lists of numbers in your earlier messages (a matrix row like [2, 3, 4], `name[50]`) were being deleted
  from the chat history as if they were citations, so a follow-up could lose the question's data.
- Asked for a PDF or other file, Verlium writes the full content and says that making the file isn't
  available yet (files, images and Studio from the chat are planned for 2.0.0).
- *Learning Guide* is gone from Configure chat (the server ignores it, so older apps showing it get the same
  answers); *Custom* instructions still apply.
- The last line of an answer's steps says which model answered, at what effort, how many tokens it wrote
  (and how many were thinking), and whether it was cut off.
- If the provider rejects a request setting (tools, verbosity, effort, usage reporting), only that setting is
  dropped, and only for that model. Before, rejecting tools also switched off verbosity and the default effort
  until the server restarted.
- Memories no longer record answer-style preferences you didn't state yourself.
- Measured against your own ChatGPT chats with `server/scripts/eval_answers.py` (see
  `docs/RESPONSE_QUALITY_PLAN.md`).

**Ask about this**
- Right-click anywhere on an answer, including maths, pictures and empty space, and choose **Ask about this
  answer** (the whole answer) or **Ask about an area** (draw the box). Nothing needs to be selected first.
  With text selected, **Ask about this** asks about just that.
- Clicking *Ask about this* now visibly opens the side chat: it scrolls into view under the answer instead of
  opening below the screen, and it keeps working even if the click clears the selection.
- **Select all** highlights the whole answer as one block instead of line by line.
- Phones: long-press an answer for **Ask about this answer**, **Ask about an area**, **Select all** and
  **Copy**. A long press on text still selects that word, and its menu has *Ask about this*.
- If a picture of the boxed area can't be taken, a message says so instead of nothing happening.

**Versions**
- Versions are now plain X.Y.Z everywhere: the app, the update card, the Windows installer ("Verlium 1.4.0",
  no "(build N)"), release titles and the server. Each release needs a new version; pushing the same version
  again stops the build and asks for a bump.
- The update check compares X.Y.Z first; a build number is only used to break a tie. 1.4.0 already reads plain
  `v2.0.0` release tags, ready for 2.0.0. Release tags keep their old `-build.N` ending until then, so apps on
  1.3.x can still update to 1.4.0.

## 1.3.1

**App and server versions**
- The app and the server now check that they work together. The server says which app versions it serves
  (fully, read-only, or not at all) and the app says which server versions it needs; the stricter side wins.
- Small server changes keep older apps working. Bigger ones make older apps read-only; changes they can't
  handle at all stop them until they're updated. 1.3.1 changes nothing for apps, so 1.3.0 apps still work.
- From 1.3.1 on, a mismatch shows a card on the home screen saying which side to update, with an *Update app*
  or *Update server* button. While it's read-only the app can open and read everything but not change
  anything; when it's incompatible nothing loads until the update. Apps before 1.3.1 have no card: a server
  that stops them shows up as failed requests.
- A server older than 1.3.1 doesn't report compatibility; the 1.3.1 app still works with it and notes it in the
  console.
- Each side keeps a list of version ranges (full or read-only), so it can support several versions at once or
  single out one bad build.

**Ask about this**
- The box you drag over part of an answer can be moved and resized after you draw it (drag inside it, or its
  corners and edges), then you click **Ask about this** (or press Enter). *Draw again* and Esc are next to it.
- Dragging near the top or bottom of the chat scrolls it, so the box can cover more than one screen; the mouse
  wheel scrolls while it's open too. On phones, drawing the box no longer scrolls the chat instead.
- Right-click an answer and choose **Select all** to select just that answer (not the whole chat); the
  *Ask about this* button appears next to it, so long passages don't need dragging.

## 1.3.0

**Answers**
- Verlium now reaches for visuals the way ChatGPT does: an interactive widget whenever something can vary
  (sliders, a draggable point, step-through, a quiz), a matrix, comparison or flow card for fixed structures. The
  widget kit is always available to the model instead of only when you ask for something interactive.
- Explanations follow ChatGPT's shape: a direct answer first, the visual, then how and why it works, the key
  formula boxed, one worked example and a **Key idea** line.
- The model's thinking renders as formatted text, with each step's heading on its own line.

**Chat**
- **Ask about this**: select text in an answer and click *Ask about this* (or right-click it), or use the
  box button under an answer to drag over any part of it, maths and visuals included, and ask about that part.
  On a computer the side chat opens right under the answer and leaves the chat as it was; on a phone it opens
  a new chat branched from that answer.
- A **↓** button jumps back to the newest message when you've scrolled up.
- A **prompt rail** down the side of the chat has one line per question. Hover a line to see what was asked and
  answered, click to jump there. On a phone, tap it for a list.
- After each answer the model writes a short title for what you asked and a line on what it answered. The chat's
  title, the rail and its cards use these instead of your raw prompt.
- The chat box on computers has the same two rows as on phones: the text on top; **+**, thinking effort,
  dictation and send underneath. The "N sources" count is gone.

**Sources**
- **Find on the web**: in *Add sources*, say what you want sources about. Verlium writes a few searches, runs them
  through a search MCP server (Firecrawl, Tavily or your own), lets your Vision model pick the best results, and
  you choose which to add. Set the provider and API key the first time you use it.
- Opening a source shows its guide: a summary and the **key points** (new sources get key points). The full text
  only loads when you ask for it; a citation loads just the passage around what was cited.
- **Embeddings** are visible: sources show an embedding mark (amber when they were embedded with a different
  model than the current one, whose passages meaning search then can't find). **Redo embeddings** re-embeds a
  source's passages with the current model without reading it again; *Redo all* does every flagged source.
  **Re-read source** reads it again from the start, scanned PDF pages included with your Vision model, for when a
  more accurate model is set. Both are in a source's menu and at the top of the source viewer.
- Answers show a **Matched by meaning** step (with the embeddings model) when meaning search found the passages.

**Personalisation**
- Settings → Personalisation shows a short summary of what Verlium knows about you, and the *Personalised* step
  of an answer shows it too.

## 1.2.0

**Phones**
- The notebook has one top bar: ☰ opens a drawer with new chat, incognito, Sources, Studio, the planner, your
  chats and settings. On Sources or Studio the ☰ turns into ← back to the chat.
- The chat box puts the text on its own full-width line, which grows as you type. Underneath: **+** (Camera,
  Photos or Files), the thinking-effort chip, **dictation** (mic) and send.
- Thinking effort, settings, chat options and attachments open as drawers from the bottom, not small menus.
- Notifications appear as one small pill at the top, out of the way of the chat box. Swipe up to dismiss.
- While jobs run, an activity button sits in the top bar instead of a floating "working…" pill.

**Everywhere**
- All notifications look the same (one style, coloured icon for success or error).
- Incognito chats get a dashed outline instead of banners.
- Small animations show what's happening: a book turning its pages while sources are read, a pencil while the
  answer is written, a tick while maths is checked.
- Scrolling the chat no longer jumps when interactive visuals or long answers scroll back into view.
- Maths (TeX) in interactive visuals renders, and renders again when a slider changes it.
- Home: "Open planner" is a proper button and "Recent notebooks" no longer runs into "New".
- Models & providers: a cloud icon and "Last saved …" replace the banner and description.

**Updates and versions**
- Version names: **Verlium 1.2.0** for the first release of a version, then **1.2.0.build2**, **1.2.0.build3**…
  until the version is bumped.
- Settings → **Check for updates** checks the app only. Server & updates → **Check for server updates** checks
  the server only. The app still checks itself on startup.
- The server has its own version (shown in Server & updates) and checks GitHub for updates by itself every few
  hours.

**Memory**
- Memories get embeddings. Once you have more than a handful, each chat gets the memories closest to your question
  plus the newest few, instead of only the 40 newest. Existing memories are embedded automatically.

## 1.1.0

**Sources**
- Scanned PDFs (pages that are only images) are now read on the server with your Vision model, page by page, then
  embedded and indexed as usual. Equations come out as LaTeX. Mixed PDFs only send the scanned pages.
- The Vision model is never swapped for the chat model here, so a 700-page scan runs on whatever cheap model you
  pick. If no Vision model is set, the source says so instead of failing silently.
- The Vision model has its own **reasoning effort** setting in Models & providers.

**Notebooks**
- Each notebook has a **planner button** that opens the to-do list and calendar filtered to that notebook.
- Pick any **emoji or upload a picture** as a notebook's icon (⋮ → Change icon, or click the icon at the top of a
  notebook). Pictures are stored in your database.

**Settings**
- Theme is now one dropdown (Light, Dark, Device).
- New **Server & updates** dialog: change the server without signing out, see the connection, check for and install
  app and server updates, and open this changelog.
- **What's new** in the settings menu shows this changelog.
- Models & providers notes that keys and models live on your server, so every connected device shares them.

**Look**
- Notifications follow the theme (dark in dark mode).
- The "Add note" button is blue.

## 1.0.0

- Answers laid out like ChatGPT's: headings, tables, display maths, dividers, and native matrix, compare and flow
  visuals.
- Interactive visuals in answers: sliders, plots, animations, step-throughs and quizzes.
- The chat model checks its maths with a sandboxed SymPy tool.
- Planner: Today, All tasks, Calendar, a capture inbox, "plan this", and calendar links.
- Automatic app builds for Windows and Android, in-app updates, and one-click server updates.
- Server deployed on an Oracle VPS with HTTPS; data in an Oracle Autonomous Database.
