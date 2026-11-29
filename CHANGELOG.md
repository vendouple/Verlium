# Changelog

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
