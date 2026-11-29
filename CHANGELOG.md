# Changelog

## 1.2.0 (in progress on `dev`)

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
