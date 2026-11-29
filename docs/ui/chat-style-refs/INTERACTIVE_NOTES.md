# ChatGPT inline interactive visuals: observed reference

Captured 2026-11-28 in one new chat on chatgpt.com (signed in, **dark theme**, desktop width).
Chat: a new ChatGPT chat (link kept private).

Evidence lives in `interactive/`: screenshots `p1-*` to `p4-*` (cropped to the conversation). The captured markup and SVG files are kept locally only (git-ignored).
Values marked *computed* were read with `getComputedStyle`. Values marked *seen* come from screenshots only.

## Three rendering mechanisms

ChatGPT used three different systems across the four prompts:

| Prompt | Mechanism | DOM reachable? |
|---|---|---|
| 1 Projectile | **Native "learning block"** preset: `data-conversation-learning-type="PROJECTILE_MOTION"`, a React SVG in the main DOM | Yes, fully |
| 2 Tangent | **Sandboxed iframe** `codex-inline-visualization-*.web-sandbox.oaiusercontent.com` (custom generated HTML, `sandbox="allow-scripts allow-same-origin"`, title "Explore derivatives of y = x²") | No (cross-origin). Screenshots only |
| 3 Riemann, 4 LU | **DIL card** (`DilRenderer` / `Card-ppx8r1` with Box, Grid, Caption, Title, Math and Button components). Plots are `<img src="data:image/svg+xml,…">` re-rendered on every change | Yes |

There is also a hidden 0×0 iframe, "DIL execution sandbox" (`cdn.platform.openai.com/deployments/dil/v15/runner.html`), which presumably runs the DIL card logic.

In every case the widget appears **after a heading and a 1–2 sentence intro, and before the explanation**. None of the four answers ends with a closing offer or question. The last line is a note or takeaway.

---

## 1. Projectile motion (native learning block)

**Answer structure:** H2 "Interactive projectile motion simulator" → one paragraph (bold **launch speed** / **launch angle**) → **widget** → small right-aligned "Give feedback" link → H2 "Physics behind the simulation" → paragraph defining $v_0,\theta,g$ → 2-column table (Quantity | Formula, with display fractions for R, H, T) → H2 "Try these experiments" → 4 bullets, each with a bold lead-in ending in a colon → a final line starting with bold "**Assumptions:**".

**Card** (*computed*)
- Width 768 (full column) × 556. Radius **32px**. Border 1px `rgba(255,255,255,0.15)` (`--border-default #ffffff26`), drawn as an overlay layer. Background `#212121` (`--learning-block-visualization-surface` = `--bg-primary`).
- **No title in the card.** Header strip: 24px tall, top-right only. **Share** icon button (24×24, radius 8, icon 16px, colour `#afafaf`). After any interaction a **Reset** button also appears (aria "Reset learning block", 29×29, radius 6, 20px undo-arrow icon, `#afafaf`).
- Plot area: `padding-top 48px`, then the SVG inside 10px padding. SVG viewBox equals its rendered size (747×360).
- A **Play/Pause** button sits bottom-right of the plot: 36×36 round, 20px icon, `#ededed`, no background. aria toggles "Pause animation" ↔ "Play animation".
- Controls panel below: 1px top border `rgba(255,255,255,0.15)`, background `bg-surface-secondary/20`, padding 16px top / 12px sides / 12px bottom, 12px gap between rows.

**Caption line** (live readout, above the sliders): centred, **serif** font (`ui-serif`), 16px, colour `#ededed` at 65% opacity. Text: `Rises 8.3 m · travels 33.1 m · airborne 2.6 s`. Values have 1 decimal, trailing zeros dropped (e.g. "travels 54 m"). Units are separated by a space, and items by " · ".

**Slider row** (CSS grid, `82px | ~32px | 3ch | 1fr`, 12px column gap, 24px tall):
- Label: "Initial speed" / "Launch angle", 14px, `#ededed`, left.
- Value: an **editable text input** (`inputmode=decimal`), 11px, right-aligned, `#ededed`, in a 20px-tall chip with radius 6.
- Unit: "m/s" / "°", 12px, `#ededed` at 65%.
- Track: full-height **24px pill**, `rgba(255,255,255,0.06)`, radius 9999. **No coloured fill** (the fill span is transparent).
- Thumb: **20px white circle** with a 1px `rgba(255,255,255,0.15)` border (Radix slider).
- Ranges: speed 12–25 m/s (default 18), angle 25–65° (default 45). Step 1. aria-valuetext reads "18 meters per second".

**Drawing** (SVG, *computed*; full markup in `interactive/projectile-motion.html`)
- Grid: vertical lines `--border-default` at opacity 0.6, horizontal at 0.8, 1px, solid. Lines are only drawn inside the plot.
- Axes: x and y lines in `--text-primary #ededed`, 1.75px, opacity 0.7. **Fixed axes**: x 0–70 m, y 0–25+ m. They do not rescale when sliders change.
- Tick labels: 16px (in viewBox units), `--text-tertiary #afafaf`. x labels below the axis, y labels right-aligned left of the axis. 0 is not labelled.
- Axis titles: **bold 700, 16px, `#ededed`**, with a 2px halo stroke in the card colour (`paint-order: stroke`). "Horizontal distance (m)" is centred under the x axis. "Height (m)" sits top-left, just right of the y axis.
- Trajectory: polyline in **`#0285ff`** (`--learning-block-color-primary`), 3px, opacity 0.95, round caps and joins.
- Apex guide: vertical **dashed** line from the apex to the x axis, `--text-secondary #cdcdcd`, 1px, dash `4 5`, opacity 0.6.
- **Equal-time markers:** 9 dots along the path. Launch and landing dots are r=4, the 7 between are r=2.8. Fill `#0285ff` with a 1.2px stroke in the surface colour `#212121`. Each dot has a transparent r=8 hit circle (probably for hover).
- **Ball:** r=6, fill `--learning-block-accent #0285ff`, 1.5px `#212121` stroke.

**Animation** (*measured* by sampling the ball every 50–200 ms):
- It **plays automatically on load and loops**. There is no launch button, only Pause/Play.
- The ball moves in **real time**: the loop length equals the flight time (2.6 s at 18 m/s and 45°, 3.3 s at 23 m/s). Horizontal speed is constant (≈31 px per 200 ms), so the timing is physical.
- It **holds at the landing point for ~0.4–0.6 s**, then restarts from the launch point.
- **No trail.** The full path is always drawn, and the ball moves on top of it.
- **On a slider change**, the path, caption and markers update instantly. With a keyboard change, the ball froze where it was until the next pointer movement, then **relaunched from x = 0**. With a mouse drag it kept animating after release. My reading: the ball pauses while you adjust and relaunches afterwards.
- **Pause** freezes the ball in place, and the icon switches to Play.

---

## 2. Tangent line on y = x² (sandboxed iframe; screenshots only)

**Answer structure:** a "Worked for 7s" line, then the heading "Interactive tangent line explorer" → one sentence with inline math ("Drag the orange point along the blue parabola $y=x^2$…") → **widget** → H2 "How does it work?" → sentence → display $y=x^2$ → "Using the power rule:" → **boxed** $\frac{dy}{dx}=2x$ → display $y=2ax-a^2$ → H3-like "Try moving the point to these positions" → table (x | y=x² | Slope | Behaviour) → paragraph with bold "**Key concept:**" → final note.

**Frame:** the iframe is 778×739 with **no border and no radius**. The page background shows behind it as near-black (*seen* `#000`, iframe element bg `#303030`). The card edges are square, unlike the native blocks.

**Content** (*seen*, see `p2-*`)
- **Three stat tiles** in a row: "x-coordinate 1.50", "y-coordinate 2.25", "Slope (dy/dx) 3.00". Each has a 1px grey border, ~10px radius and black fill. The label is ~12px grey and the value ~20px bold white. **The slope value is teal/green**, matching the tangent line.
- **Plot:** square, centred (~380px), on black. Light-grey grid every 1 unit. Tick labels −6…6 on x and −2…9 on y, small and grey. Axes are lighter grey, with "x" and "y" letters at the ends.
  - Curve: **blue** (`~#3b82f6`), ~3px.
  - Tangent: **teal** (`~#14a085`), ~2px, extended across the plot.
  - Point: **orange** filled circle (~10px) with a 2px white ring and a soft orange halo. Label "(1.50, 2.25)" in orange bold beside it.
  - Orange **dashed** drop-lines from the point to both axes.
- Legend centred under the plot: blue swatch "y = x²", teal swatch "Tangent line", orange dot "Draggable point" (the label is also orange).
- Controls: bold label "Move the point" on the left and an outlined pill **"Reset"** button on the right. A full-width slider with a dark track (no fill) and a white ~20px thumb. Range labels "−3", "0", "3" sit under the slider ends and middle.
- Live formula bar: a full-width rounded (~10px) bar, slightly lighter than the background (`~#262626`), with centred text "Tangent: **y = 3.00x − 2.25**" (equation in bold). This is plain text, not KaTeX, and the values have 2 decimals. Sign formatting is inconsistent: after dragging to x = −0.99 it read "y = -1.98x − 0.98", with a hyphen on the slope but a proper minus sign before the constant.
- **Interaction:** the point is draggable directly on the curve, and the slider moves it too. Everything updates live. **No animation.**

---

## 3. Riemann sums (DIL card)

**Answer structure:** H2 "Interactive Riemann sum visualizer" → one sentence → **card** → H2 "How Riemann sums work" → sentence → "**Step 1 — Calculate each rectangle's width**" + display math → Step 2 → Step 3 (limit) → a chain of aligned display lines ending in **boxed** $=2$ → "Try these experiments" table (Rectangles | Left | Midpoint | Right for n = 2, 5, 10, 50, 100, ∞) → takeaway sentence.

**Card** (*computed*): 768 wide, padding **16px**, radius **16px**, border 1px `rgba(255,255,255,0.15)`, bg `#212121`, children in a column with **12px gap**. **No header, share or reset icons.**

Top to bottom:
1. **Centred display formula** (KaTeX): $\int_0^\pi \sin(x)\,dx$.
2. **Three stat columns** (grid 3×240px): label 14px `#cdcdcd` ("Riemann sum", "Exact area", "Absolute error"), value **20px weight 600**. The Riemann sum value is **blue `rgb(57,136,223)`**, the others `#ededed`. Values have 5 decimals ("2.01019", "2.00000", "0.01019"). No tile borders.
3. **Plot**, an `<img>` of an SVG (735×459; source in `interactive/riemann-sums-plot.svg`):
   - Grid lines are **dashed `4 4`**, currentColor at 10–12% opacity. Horizontal at 0.25 / 0.5 / 0.75 / 1, vertical at 0, π/4, π/2, 3π/4, π.
   - x ticks use **π labels** ("π/4", "3π/4"), 12px. y ticks are 10px at 70% opacity.
   - Axes in currentColor at 70% opacity, with plain "x" and "y" labels at the ends.
   - Rectangles: fill **`#4389e8` at 26% opacity**, 1px `#4389e8` stroke. A small dot (r 2.4) marks the sample point at the top of each rectangle.
   - Curve: **`#e78b32` orange**, 2.7px, round cap. Inline label "y = sin(x)" in orange, 600 weight, near the peak.
4. **Legend** (HTML, centred): an 11px rounded-2 blue square "Rectangle area" and a 16×3 orange bar "Actual curve", 14px `#cdcdcd`, 16px gap.
5. A 1px divider `rgba(255,255,255,0.15)`.
6. **Slider block:** bold 16px label "Number of rectangles (n)" on the left and the **live value "9" as 20px bold** on the right. The track is a 24px pill `rgba(255,255,255,0.06)`, with a white 20px thumb and a 1px `rgba(0,0,0,0.1)` border. Below it, end labels "1 rectangle" and "100 rectangles" (14px `#cdcdcd`).
7. **Segmented control:** bold label "Rectangle height method", then pill options **Left | Midpoint | Right** (14px weight 500). The selected option is `#ededed` on a pill barely lighter than the card. The others are `#afafaf`. Radius 9999, height 32.
8. **Live formula panel:** background **`#0e0e0e`**, radius 12, padding 12, 8px gap. A caption "Width of each rectangle" (14px `#cdcdcd`) above the centred KaTeX $\Delta x=\frac{\pi}{9}\approx 0.34907$. A caption "Current midpoint Riemann sum" (it changes to "Current left endpoint Riemann sum") above $\frac{\pi}{9}\sum_{i=1}^{9}\sin\left(\frac{(i-\frac12)\pi}{9}\right)\approx 2.01019$. **n and the result are substituted live**, and the formula body changes per method ($(i-1)$ for Left). KaTeX at 19.36px (1.21em), `#ededed`.
9. **"Reset simulation"**: a full-width outlined pill button, 36px tall, 14px weight 500.

**Interaction:** slider and segment changes re-render the plot image, values and formulas instantly. **No animation.**

---

## 4. LU decomposition stepper (DIL card)

**Answer structure:** H2 "Interactive LU decomposition" → sentence → **boxed** display $A=LU$ → two short paragraphs with bold "**L (Lower triangular):**" / "**U (Upper triangular):**" → a sentence explaining the example choice → **card** → H2 "The general method to remember" → numbered bold mini-steps, each followed by display math → "Repeat until U is upper triangular." → H2 "Final answer" with `\underbrace` A = L U → comparison table → bold "**Common mistake:**" note → a PA = LU note.

**Card:** same shell as 3 (16px padding, 16px radius, 1px `#ffffff26` border, `#212121`, 12px gap). No header icons.

1. **Status row:** left "Step 1 of 6", right "17% complete" (14px `#cdcdcd`).
2. **Segmented progress bar:** 6 segments with a 4px gap, **5px tall**, radius 9999. Done or current segments are **`rgb(67,137,223)`**. Remaining segments are `rgb(33,33,33)`, the same as the card, so they are effectively invisible. Only the filled part shows.
3. **Step title:** 20px weight 600 `#ededed`, e.g. "Start with matrix A", "Eliminate row 2, column 1".
4. **Step text:** 16px `#ededed`, 1–2 sentences.
5. **Reference tile:** 1px border, radius 12, padding 8. Caption "Original matrix (unchanged)" is centred, 14px `#cdcdcd`, above the KaTeX bmatrix $A$.
6. **Two-column grid** (8px gap). Each tile has a 1px border, radius 12 and padding 8. The title letter **"L" is teal `rgb(22,160,133)`** and **"U" is blue `rgb(67,137,223)`** (20px weight 600), with captions "Lower triangular" / "Upper triangular". The matrix is an SVG image (see `interactive/lu-step1-matrices.html`):
   - Bracket strokes 1.8px.
   - Cells 38×37, rx 5, 2px gaps, values 18px weight 500.
   - Cell fill is 9% of a role colour: **pivot `#e5a03b`** and **elimination target `#4389df`** also get a 1.6px stroke; remaining active U cells are `#4389df` at 9%; L multiplier slots are `#16a085` at 9%; neutral cells are currentColor at 9%.
   - On step 2 the new multiplier cell in L is filled **solid teal** with value 2. The row-2 result is applied in U (0 3 1).
7. **Legend:** 10px rounded-2 swatches "Pivot" (orange), "Elimination" (blue), "Multiplier" (teal), 14px `#cdcdcd`, centred.
8. **Live math panel:** `#0e0e0e`, radius 12, padding 12. It holds centred KaTeX per step and a 14px explanatory line. Step 1 shows $U=A,\qquad L=I_3$ and "The first pivot is 2, located in row 1, column 1." Step 2 shows $m_{21}=\frac{4}{2}=2$, $R_2\leftarrow R_2-2R_1$ and $(4,5,3)-2(2,1,1)=(0,3,1)$, all with numbers substituted.
9. **Nav row** (36px, spacers between the buttons):
   - **Previous**: outlined pill, chevron-left icon (18px), 14px weight 500. It is disabled on step 1, shown with `#afafaf` text.
   - **Reset**: centred, 28px tall, undo icon, fill `rgba(255,255,255,0.1)` via `::before` (looks like plain text at rest).
   - **Next**: **solid `#ededed` pill with `#0d0d0d` text** and a chevron-right icon. This is the primary button.

No animation between steps was observed (the state swaps instantly; transition timing was not measured).

---

## Common kit (dark theme values)

**Tokens** (from `.learning-block-color-scope`, *computed*):

| Token | Value |
|---|---|
| surface / card | `#212121` |
| inset panel (formula box) | `#0e0e0e` |
| border | `rgba(255,255,255,0.15)` = `#ffffff26`, 1px |
| text primary | `#ededed` |
| text secondary (labels, captions) | `#cdcdcd` |
| text tertiary (ticks, inactive, icons) | `#afafaf` |
| chart blue / primary / accent | `#0285ff` in native blocks; `#4389df`/`#4389e8` in DIL plots |
| green / teal | `#04b84c` (native token) / `#16a085` (DIL) |
| orange | `#fb6a22` (native token) / `#e78b32`, `#e5a03b` (DIL) |
| yellow | `#ffc300` |
| purple | `#924ff7` |
| red | `#fa423e` |
| accent surface | 18% accent mixed with transparent |

Native blocks map these to `--learning-block-color-primary` (blue), `secondary` (green), `third` (purple) and `fourth` (yellow).

**Shell**
- Full column width (768px).
- **Native block:** 32px radius, no title, Share and Reset icons at top-right, Play/Pause bottom-right of the plot, controls panel separated by a top border.
- **DIL card:** 16px radius, 16px padding, 12px vertical gap, no header icons.
- Inner tiles use a 12px radius and 1px border. Inset formula panels use `#0e0e0e`, radius 12, padding 12.

**Typography**
- System sans throughout. KaTeX for math at 1.21em.
- Card title 20px/600. Body 16px. Labels and captions 14px `#cdcdcd`. Stat values 20px/600.
- Slider value chips 11px. Units 12px at 65% opacity.
- The native caption line uses a **serif** font (16px, 65% opacity).

**Slider:** a 24px pill track at `rgba(255,255,255,0.06)` with **no fill colour**, and a 20px white circular thumb (1px subtle border). The label sits left (or above, bold), and the value either inline as an editable chip with a unit or as a big bold number on the right. Optional end labels go below.

**Buttons:** pills (radius 9999), 36px tall, 14px weight 500, 18px icons.
- Primary: solid `#ededed` with dark text.
- Secondary: outlined.
- Tertiary: ghost with a 10% white hover/fill.
- Segmented control: pill options, selected option brighter text on a subtle pill.

**Progress:** "Step n of N" left, "x% complete" right, with an N-segment 5px bar below (4px gaps, blue fill).

**Plots**
- Grid is faint: border colour at 0.6–0.8 opacity, or currentColor at 10–12% dashed `4 4`.
- Axes `#ededed` at 70% opacity. Ticks `#afafaf`.
- Axis titles bold with a halo stroke, or plain "x"/"y" letters at the axis ends.
- Main curve 2.7–3px, round caps. Guides dashed 1px (`4 5` / `4 4`) at ~60% opacity.
- Filled areas use the series colour at ~26% with a 1px stroke of the same colour.
- Points: filled circle with a 1.2–1.5px stroke in the surface colour (or a white ring and halo for a draggable point).
- Inline curve labels in the series colour, weight 600. A legend row under the plot (square swatch for areas, short bar for lines).

**Live values:** shown three ways, all with substituted numbers and fixed decimals:
- stat tiles (label over a big number, key value coloured),
- a one-line caption ("Rises 8.3 m · travels 33.1 m · airborne 2.6 s"),
- a KaTeX formula panel (`Δx = π/9 ≈ 0.34907`, `… ≈ 2.01019`).

**Motion:** only the projectile preset animates. It plays automatically, loops at real-time speed with a ~0.5 s hold at landing, has no trail, uses a Pause/Play toggle, and relaunches after a parameter change. The other widgets update instantly without transitions.

**Answer text pattern:** H2 title → 1–2 sentence instruction → widget → H2 explanation with display equations (often a **boxed** key result) → a table of values to try → a bold-lead "Key concept / Common mistake / Assumptions" line. There is no closing offer.
