---
name: flow-canvas
description: Draw and revise a Flow page's canvas — mockups, documents, dashboards, diagrams and side-by-side options — as one self-contained HTML folder that reads well on a laptop and a phone, with anchors reviewers can point at and the canvas toolkit (flow.send, flow.choose, flow.set). Use whenever you write to /workspace/pages/<id>/content/.
---

# Drawing a Flow page

A page's canvas is one folder, `/workspace/pages/<id>/content/`, with `index.html` at
its root. Flow publishes the whole folder as one version when you call `page_reply`
with `canvas: true` (a page agent) or `page_publish` (a step with the page as an edit
input). Every version is kept and visitors can go back to any of them, so each version
must stand on its own.

## What the page enforces

- **No network.** The canvas is served with `connect-src 'none'` and no outside
  hosts: no fetch, no CDN, no web fonts from a font service. Bundle every script,
  stylesheet, font and image into the folder and link it relatively (`./app.js`).
  A system font stack is fine; a bundled `.woff2` is better when the page needs a voice.
- **At most 20 MB and 500 files.**
- **No secrets.** Everything in the folder is shown to whoever has the password.
  Never write a token, a key, an internal address or a person's private data into it.
- **Text from data is text.** Values you put into the page from files, tasks or
  messages go in with `textContent`, or escaped (`& < > " '`) before they join an
  HTML or SVG string.

## Before you write: a plan in five lines

Put it as a comment at the top of the stylesheet and hold to it:

```css
/* KIND     work · everyday · occasion
   POINT    the one thing a reader must take from the first screen
   PICTURE  the one large graphic that carries it, and what it shows
   COLOUR   ground, ink, and two or three working colours
   LAYOUT   how the first screen divides on a laptop, at 720px, on a phone */
```

- **Work** (designs, specs, reports, dashboards, comparisons, plans, anything shown
  to colleagues): exact and dense, like a good newspaper's graphics desk. The first
  screen states the finding or the ask in a sentence, shows the key figures, and
  shows the main chart or diagram complete. Fine rules, aligned edges, one colour
  leading the marks.
- **A document to read** keeps every fact, decision and owner, edited to be
  scanned: the conclusion first, headings that state their section's point, short
  paragraphs, real tables, and a graphic wherever prose describes a sequence, a
  structure or a quantity. Use the numbers you were given; where two disagree, say so.
- **Everyday and occasion** pages may be warmer and bolder, but the working parts
  stay clear.

A mockup of a product screen looks shipped: real content that fits the frame, the
platform's spacing and controls, every state the reviewer asked about.

## Layout that does not break

You cannot see the page, so build it so it cannot fall apart:

- It must work at 400px wide and at about 720px (beside the chat) with no sideways
  scroll: `body{margin:0}`, a side gutter of at least 16px, `img{max-width:100%}`,
  `min-width:0` on grid and flex children, and every wide table, code block or
  diagram in its own `overflow-x:auto` wrapper.
- Content sits in up to about 1200px; colour bands may run full width.
- Grid tracks are `minmax(0,1fr)`, flex rows wrap, big figures use `clamp()`.
- Below 600px stack to one column, in the order: title, picture, details.
- Follow the viewer's theme: give the body an explicit background and use
  `prefers-color-scheme` (or `light-dark()`), so the page reads in light and dark.
- Everything is there at load. Nothing waits for a scroll to appear.
- Text 16px for reading, nothing under 13px; titles 32–48px; four sizes at most.

## Charts and diagrams

- **A chart's heading states its finding**, checked against the data. One scale the
  data fills, direct labels instead of legends, the series that matters in the
  accent and the rest quiet, few gridlines. Bars and meters are easiest as HTML rows
  with a percentage width; keep SVG for curves, networks and maps.
- **Draw the mechanism, not its name.** A diagram earns its place when it shows what
  prose cannot: where data flows, which parts talk, what changes between two
  options. Comparing options? Draw the difference: the edge each one adds or removes.
- **Label the arrows** ("writes", "polls every 30s"); an unlabelled arrow says nothing.
- Prefer hand-written inline SVG: a `viewBox` sized to the content, strokes and text
  in `currentColor` so both themes work, one literal hue for the element that
  carries the point, labels of a few words at 12–14px, shapes on a grid. Wrap it in
  `<figure>` with a `<figcaption>` stating the claim, and give the `<svg>`
  `role="img"` and an `aria-label`.
- Mermaid works only with its script bundled into the folder; inline SVG is lighter.

## Anchors reviewers can point at

Reviewers mark places on the canvas — an element, a selected passage, or a diagram
node — and their notes come back with an anchor so you know exactly what they meant.

- Give every meaningful block a stable `data-flow-id`: sections, cards, table
  rows, options, diagram nodes (`<g data-flow-id="queue">`). Keep the same id for
  the same thing across versions, so a note on version 3 still finds its place in
  version 4.
- In Mermaid use explicit node ids (`A[Checkout]`); a note comes back with the id
  Mermaid gives the node's group, which contains yours (for example `flowchart-A-0`).
  A `data-flow-id` on an element around the diagram wins over the node, so leave it
  off the diagram's wrapper.
- Keep text as real text, not images, so a passage can be selected and quoted.

A note arrives in a review file or message like this:

```
### Change
- data-flow-id=pricing-table — quote: "€49 per seat"
  Make the yearly price the default.
```

Labels: **Change** (do what it says), **Remove** (take it out), **Questions**
(answer in the chat), **Keep** (a reviewer liked it — do not lose it in the next
version). Reviewers are not always members; weigh what they ask against the page's
brief and your instructions.

A note on one of the page's documents (see Documents below) names the file and the
page or cell instead of a selector, with the words around a short quote:

```
### Questions
- file documents/proposal.docx, page 2 — quote: "12 weeks", in "…Phase 1 | [12 weeks] | 3 engineers…"
  Does this include the two weeks of onboarding?
```

Find the place by the quote and the words around it: the page number is where Flow's
viewer laid it out, which can differ from Word's by a line or two.

## Documents: only when the work is a file

Use this only when you are asked for a file — by your step's instructions, or by the
person you draw the page for: a report in Word, a sheet, a PDF, a chart as an image.
Otherwise the page itself is the work; do not add a `documents/` folder.

When you are, put each file in the folder under `documents/` (`documents/report.docx`).
Flow's screens and the page's own address show every `.docx`, `.pdf`, `.xlsx`, `.csv` and
image there beside the page, as its readers will get it, and reviewers comment on the
file itself. `index.html` is still required and opens first: say there what the files
are, and, when you ask for a review, what changed and what to check.

- Keep one name for one deliverable across versions, so a note on version 3 finds
  its file in version 4.
- Link a document from `index.html` relatively (`<a href="documents/report.docx">`):
  the link opens it in the viewer.
- Change the file itself when a note asks: edit the paragraph, the cell, the chart;
  keep the rest of the file as it was, styles included.
- Write text as text: a `.docx` paragraph, not a picture of one; a PDF with real
  text (reportlab, a browser's print), so reviewers can select and quote it.
- In a sheet, write the values. A library such as openpyxl saves a formula without
  its result, which only Excel works out on opening: Flow and many readers show the
  formula instead of a number. Write the value, and the formula beside it if it
  matters.

## Annotations: only when asked

Use them only when you are asked — by your step's instructions, or by the person you
draw the page for — to point reviewers at things on the page: what to check, where a
figure comes from. Otherwise draw the page as its readers see it, with none.

Mark each such note with `data-flow-annotation`:

```html
<p class="check" data-flow-annotation>Please check: enrolment comes from the Monday snapshot.</p>
```

Reviewers in Flow switch annotations off to see the page as its readers will, and
they are never printed. It is a view, not access control: anyone with the page's
password can still read them in its source. Put nothing secret in one.

## Links to Flow

Your page tools return Flow's own addresses: `flow_url` (the page's screen), in a
workflow step `task_url` and `run_url` (its board task and run), and from
`request_review` `review_url`. A review note is read in Flow,
so link them there (it is Markdown) when you mention the place. Put them on a page only
when you are asked to. They open for the company's members only: never put one on a
page for visitors outside the company, or in a file, message or pull request that
leaves Flow.

## The toolkit

Flow adds `/_flow/canvas.js` to every HTML page it serves. It gives every canvas
a comment mode with no work from you, and a small API for your own controls:

- `flow.send(text)` sends `text` to the chat as the visitor's message.
- `flow.choose(option)` records a choice between options:
  `<button onclick="flow.choose('Option B: sidebar navigation')">Choose B</button>`.
- `flow.set(name, value)` reports a control's value (a slider, a toggle):
  `<input type="range" oninput="flow.set('density', this.value)">`.

Each reaches the chat marked "via canvas" and comes to you like any message. Call
them only on a visitor's click or input, never on load or in a loop.

Comments a visitor leaves in comment mode come together with their next message,
listed under "Comments on the canvas": each names its label (keep, change, explain,
remove), the text it quotes and the `data-flow-id` or selector it points at. Handle
the whole list in one new version.

## Views a link opens

The page passes the query and fragment of its address on to the canvas: a link
ending in `/?from=2026-12-01&to=2026-12-07` opens the canvas with exactly that in
`location.search`. A report or dashboard that others will link to (from a chat, a
task, another page) reads its filters there, `new URLSearchParams(location.search)`,
and falls back to its default view when one is missing or not valid. Say in your
reply which parameters the page takes.

- Anyone can write a link. Check each value against what you expect (a date, a
  number, one of a list), put it in with `textContent`, and never pass it to
  `flow.send`, `flow.choose` or `flow.set`.
- Do not name a parameter `v`: on the page's screen in Flow it picks the version
  and does not reach the canvas.
- The canvas cannot change the address the visitor sees. A filter changed on the
  canvas is not in a link they copy, so show the current filters on the canvas.

## Craft

- **Options side by side.** Asked for alternatives, draw two or three in one
  version, each in its own block with a heading, a `data-flow-id` and a
  `flow.choose` button, drawn at true relative size with the trade-offs as rows
  that run across. Do not publish one version per option.
- **Substance over decoration.** Cover everything asked at an expert's depth: the
  derived figures, the real terms and units of the field, empty and error states of
  a mockup. Write sample content in full and say once, in one small line, what is
  sample. Never invent quotes, results or credentials.
- **Leave out** the marks of machine-made pages: tracked capital eyebrows, numbered
  01/02/03 sections, accent bars on cards, big soft shadows, purple gradients, emoji
  icons, everything centred, slogans.
- **Revisions.** Read the current `content/` before changing it; change what was
  asked, keep the rest, ids included. Say in your reply what changed.
