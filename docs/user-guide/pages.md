# Pages and reviews

A **page** is something an agent made for people to look at and use: a report, a
spec, a set of mockups, a diagram, a small app. Flow serves each page at its own
address on the **pages domain**, behind a password, and keeps every version an
agent publishes. A page is made of any of these, in any mix:

- a **canvas**: the HTML an agent published, shown at its latest version;
- a **chat**, answered by a **page agent** that changes the page as visitors ask;
- an **App** tab, showing a web app the page agent serves;
- an open **review**, where people mark places on the canvas and give a verdict.

A spec is a canvas with a review. A Q&A page is a chat and nothing else. A live
preview is an App tab.

The design, with the threat model behind each rule, is
[docs/design/interactive-pages.md](../design/interactive-pages.md).

---

## When to use a page

| Use | What the page holds | How it is made |
| --- | --- | --- |
| **Spec or plan review** | The spec as a document to read; reviewers mark sections and give a verdict | A step publishes it and calls `request_review`; the verdict moves the task on ([example 2](#example-2-publish-and-ask-for-a-review)) |
| **UI mockups, options side by side** | Two or three options in one version, each with a button that chooses it | A step draws them and turns the chat on, so the requester asks for changes and picks one ([example 3](#example-3-turn-the-chat-on-from-the-step)) |
| **Clickable prototype** | Several screens in one folder, linked with plain JavaScript | A step publishes it; people click through it and comment on any element |
| **Tech design with diagrams** | The design, with sequence and component diagrams in Mermaid or inline SVG | A step publishes it; reviewers comment on one node of a diagram ([example 5](#example-5-a-canvas-reviewers-can-point-at)) |
| **Q&A or knowledge page** | No canvas: a chat whose page agent reads the repositories and files of its setup step, or answers from its brief alone | A person makes it with **New page** and the chat on, with a setup step or without one |
| **Change explainer** | What a pull request changes and why, before and after, for readers outside the code | The implementing step publishes it next to the pull request |
| **Dashboard or report** | Figures and charts from the board, a tracker or a repository | A scheduled workflow publishes a new version of the same page each run ([example 1](#example-1-publish-a-report-and-finish)) |
| **Live review tool or preview** | An app the page agent serves: a plan-annotation tool, a branch's dev server | The page agent serves it on port 7700 and opens the **App** tab ([example 4](#example-4-a-page-agent-that-serves-an-app)) |

A page is a web page, not a file to download: attach a file to the task, or share
it with `share_asset`.

## Turning pages on

Every project has pages once the installation has a pages domain; there is nothing to
turn on in a project. Without the domain no page is served, no new page can be made,
and the page tools refuse with that reason.

Pages run JavaScript, so they are never
served from the app's own domain. An operator runs the `pages` service on a
registrable domain of its own (for example `acme-pages.com` for an app at
`flow.acme.com`), with a wildcard DNS record and certificate for `*.<domain>`, and:

- sets `PAGES_DOMAIN`, `PAGES_INTERNAL_TOKEN` and `PAGES_SIGNING_KEY` to the same
  values on the app and on the service;
- sets `PAGES_APP_ORIGIN` on the service to the app's origin. Without it Flow's page
  screen shows neither the canvas nor the App tab;
- on Kubernetes, runs the service in the `K8S_NAMESPACE` namespace (the app's own,
  not the namespaces agent pods run in) with the label `app: pages`. Without it the
  App tab cannot reach a page agent.

The app's variables, with their defaults, the Kubernetes detail and where the
service's own variables are listed, are in
[Configuration](../reference/configuration.md#interactive-pages). In development
`docker compose --profile pages up -d pages` serves `*.pages.localhost:4006` with
the app's defaults.

## Who can do what

| What | Who |
| --- | --- |
| See **Pages**; open a page's screen, its versions, chat and reviews | Every member of the project, viewers included |
| **New page**; write in the chat and **Comment**; **Start**, **Wake** and **Suspend** the page agent; open the **App** tab in Flow; submit a review in Flow, or **Accept this verdict** on a visitor's feedback; **Open the review again** | Members who can write in the project: employees and admins on it, not viewers |
| **Settings**: title, brief, setup step and **Suspend after**; the chat switch; **Show to everyone in the company**; **Open with a password**, the password and **Copy link with password**; when the page expires; **Reset conversation**, **Disable** and **Turn back on** | Members who can write in the project, on every page of it, not only the pages they made |
| See **Pages** in the company's sidebar and read the pages shared there | Every member of the company, viewers included, but not people from a partner agency |
| Open the page from its link; write in its chat; comment; use the App tab; submit a review | Anyone with the password, unless **Open with a password** is off. On the page they are visitors: they give a name, shown as unverified |
| Take a page down | A platform admin |

Members open a page in Flow without its password. Viewers see its settings
without being able to change them.

## How a page is made

### By a step

A step makes a page with `page_create`. With a `folder`, that folder of the
workspace becomes the canvas's version 1: one `index.html` at its top and
everything it loads (CSS, JavaScript, images, fonts), with no network calls.
Without a folder the page has no canvas: it is a chat, or the app its page agent
serves. `page_create` returns the page's id and address, never its password: a
person hands the password out. It also returns the page's screen in Flow
(`flow_url`) and, in a workflow step, the task's and the run's (`task_url`,
`run_url`), for links a member opens.

The page expires after 30 days unless the agent passes `expires_at`: a day, a time or
`never` ([Expiry and retention](#expiry-and-retention)). Say in the step's
instructions how long the page is needed.

To list the page under **Pages** for the whole company
([Pages shared with the company](#pages-shared-with-the-company)), say so in the step's
instructions: the agent passes `shared_with_company: true` to `page_create`, or to
`page_publish` for a page it already has. `false` on `page_publish` stops the sharing;
without the parameter a new page is not shared and an existing one stays as it is. A
page's own agent cannot change this, because visitors talk to it.

Attach `page_create` to the step like any tool. It brings `page_publish` with it
(`page_publish` cannot be attached on its own), and the `flow-canvas` skill, which
tells the agent how to lay a page out, how to give reviewers anchors, and what a
page may not do. After `page_create` the page is in
`/workspace/pages/<id>/content/`; the agent changes the files there and calls
`page_publish` for the next version. Publishing the same files as the latest
version makes no new one.

A step can also turn the page's chat on with `page_chat_enable` and open a review
with `request_review`. Each is attached on its own. An interactive session given
`request_review` also gets `review_complete`, so its person can close the review.

### By hand

**Pages** in the project's sidebar → **New page** opens a form:

- **Title** (required);
- **Brief**: what the page is for and who its visitors are. The page agent reads it;
- **Setup step**, optional: the workflow step the page agent takes its agent,
  instructions, tools and skills from. The step itself does not run. Without one the
  agent has only the brief and the page ([No setup step](#no-setup-step));
- **Turn chat on**. The agent runs as you;
- **Expires on**, the last day the page is served, 30 days from now unless you pick
  another, or **Never expires**.

**Create page** opens the page's screen. A page made by hand has no canvas yet:
ask its agent to draw one in the chat, press **Start** for an agent that serves an
app, or give the page to a step as a page to edit.

### Through the personal MCP

The personal MCP makes and changes pages as you, with the same rights as the
Pages section:

- `create_page`: a title, a brief, the canvas as `html` (one self-contained HTML
  file) or `upload_id` (a folder), the chat switch, an optional setup step and when the
  page expires (`expires_at`: a day, a time or `never`). The
  page is yours, as one made with **New page** is;
- `create_page_upload`: a URL to PUT a folder to, packed as a gzipped tar
  (`tar -czf page.tgz -C <folder> .`), for `create_page` or `publish_page_version`;
- `publish_page_version`: the next version of a page's canvas, from `html` or an upload;
- `update_page`: title, brief, setup step, chat, **Suspend after**, turning the page
  off or back on, a new password, whether it opens with a password
  (`password_access`), when it expires (`expires_at`), and sharing it with the
  company (`shared_with_company`);
- `get_page` and `list_pages`: a page, and a project's pages.

`create_page`, `publish_page_version`, `update_page` and `get_page` return the page
with its password and its link with password, as **Page settings** shows them; both
are empty on a page that opens in Flow only. The
Aixle Builder is not given these tools.

### Pages as inputs

A workflow and a step can take existing pages as inputs, in the builder's
**Pages** list: add a page, then set it to **Read** or **Edit** (`page_ids` /
`edit_page_ids`, `base_page_ids` / `base_edit_page_ids` over the API and MCP;
`list_pages` lists a project's pages). A session gets, for each page:

- `/workspace/pages/<id>/content/`: the latest version, read-only unless it may edit;
- `/workspace/pages/<id>/page.md`: the page's address, its latest version, whether
  its chat is on and whether a review is open;
- `/workspace/pages/<id>/reviews/`: the feedback of its last three reviews, each
  reviewer's feedback naming the page version they had open.

Pages the run made, and pages its task made in earlier runs, are editable
without being listed: the run that answers a review finds the page and the
feedback without any setting. A step's list shows them as **Pages this run
makes**, below the pages the step gets from **Base Resources**. A new session
picks pages, and their access, in its form.

## The Pages section

**Pages** has three tabs, and the number beside it in the sidebar counts the pages
that wait for a review:

- **Needs review**: pages with an open [review](#reviews), the task each one holds,
  what visitors said, and whether you have reviewed it. The section opens here while
  there is one.
- **All pages**: every page, with its chat status, who its agent **Runs as**, its
  latest version, when it expires, and its state: **Live**, **Paused**, **Expired**,
  **Disabled** or **Taken down**.
- **Reviewed**: closed reviews with their verdicts.

A page's screen shows:

- the page itself: its canvas, framed from its own address, with a version picker
  and, when the version has [documents](#documents), a picker for them, and its
  **App** tab while its page agent serves an app. A page without a canvas opens on
  its app, or on its chat;
- the **Discussion** beside it: one list, oldest first, of messages, questions with
  their answers, the feedback of every review, and new versions. While a review is
  open, what the agent asks you to look at is on top;
- in the header, whether the page needs a review and how the last one ended, who the agent runs as and that it holds a worker while it runs,
  and **Suspend**, **Start** or **Wake**, **Copy link with password** and **Settings**.

The pages made for a task are listed on the task, beside its assets.

### Page settings

**Settings** opens **Page settings**:

- **Page**: **Title**, **Brief**, **Setup step** (with a link that opens it in the
  workflow editor) and **Suspend after (minutes)**, from 15 to 1,380; empty means 23
  hours. **Save** keeps them.
- **Company**: **Show to everyone in the company**, which lists the page under
  **Pages** for the whole company (see below).
- **Chat**: the switch, **Chat is on** or **Chat is off**, with or without a setup
  step, on any runtime. Turning it on makes you the person the page agent runs as. **Watch session #…** opens the agent's session.
- **What visitors can reach**: the tools, skills, connectors, repositories,
  secrets and variables, assets and pages of the setup step, or only the page's own
  tools and the page without one. Everyone with the
  password can get anything these can read, and can make the agent use anything
  that writes.
- **Password**: **Show password** shows the password and the **Link with
  password**, each with **Copy**. **Regenerate** makes a new one; **Set a password**
  sets your own, 12 characters at least. **Open with a password** turned off makes
  the page open in Flow only (see below).
- **Lifetime**: **Expires on**, a day of your choice, or **Never expires**, each saved
  as you change it; **Reset conversation** (the agent
  starts a clean conversation; the transcript is archived and visitors no longer
  see it), and **Disable**, or **Turn back on** for a disabled or paused page.

> **warning** The link with password carries the password in its `#key=` part.
> Whoever has the link is in, without typing anything, and the link stays wherever
> it was pasted: a chat, an email, a browser's history. Send it only where you would
> send the password. **Regenerate** shuts out every link and every browser that has
> the old password, at once.

## Pages that open in Flow only

A page is open to anyone who has its password, whatever its project's members are.
To keep one to people you know, turn **Open with a password** off in **Page
settings**. Anyone who can change the page's settings can turn it off or on.

- The password, every link with it and every browser that used it lose access for
  good. Turning the switch back on gives the page a new password.
- The page's address then shows **Open in Flow** instead of the password field. After
  signing in, a person who can open the project gets the page's screen. That is the
  project's members, and the company's admins or owners where the project's
  visibility lets them in.
- With **Show to everyone in the company** on, the company's own members can read it
  too. Turn both off for a page only the project may see.
- **Copy link** on the page's screen copies its address in Flow, to send to the team.
- A tab already open keeps the page until its signed address expires, up to 4 hours
  after it was opened. Its chat stops at once, and its app at the next request.

## Pages shared with the company

**Show to everyone in the company**, in **Page settings**, lists the page under
**Pages** in the company's sidebar, for every member of the company, whatever
projects they are on. Anyone who can change the page's settings turns it on or off, and
so can a workflow step that makes or publishes the page ([By a step](#by-a-step)).

- Clicking a page in that list opens it in a new tab on the pages domain. Flow
  checks that you are a member of the company and sends you to a signed address of
  the page's latest version, so you need no password. You read the page there; its
  chat, reviews and settings stay with the project's members.
- People from a partner agency do not see the list, whatever their role in the
  company.
- A shared page that cannot be opened, because it is disabled, expired, taken down,
  not published yet or in a project with pages turned off, stays in the list
  greyed out, without a link; hovering it shows why.
- A page leaves the list when sharing is turned off, and when its project is
  archived, deleted or moved to another company. Moving a project turns sharing off
  for its pages: the people of the new company are not asked.
- A tab already open keeps the page until its signed address expires, 4 hours after
  it was opened, also after sharing is turned off.

## Chat and the page agent

With the chat on, a visitor writes on the page and a **page agent** answers in
the chat. It redraws the page when a message asks for a change or its step's
instructions say so, not to answer a question. Everyone with the password sees one
shared conversation, and the agent remembers what earlier visitors said.

- **A person** turns the chat on: **Turn chat on** in **New page**, the chat
  switch in **Page settings**, or `update_page` through the personal MCP, with a
  setup step or without one.
- **A step** given the `page_chat_enable` tool turns the chat on for a page its run
  made, or one it may edit. The page agent takes that step as its setup. The page's
  owner is told by email and the task's activity says so. The builder warns when a
  workflow started by an email or a webhook gives a step this tool: text from outside
  could ask it to open a chat and post the link.

Chat runs on steps of every runtime.

### What the page agent is

The page agent is an interactive agent session. It takes its runtime, agent,
instructions, tools, skills, connectors, repositories, secrets and files from the
setup step, read again at every start. It never gets `request_review` or
`page_chat_enable`; it always has `page_reply` and `review_complete`. Give the setup
step only what anyone with the password may use.

#### No setup step

A page with no setup step gets a bare page agent. It runs on the first runtime in
its owner's order that can start, with the runtime's default model, and its only
instructions are the brief. It has no skills, connectors, repositories, secrets or
files, and no tools but the page's own: `page_reply`, `page_publish` for its page
and `review_complete`. It keeps the `flow-canvas` skill every page agent has, so it
can still draw the canvas. Pick a setup step when the agent needs more.

Its instructions are the setup step's instructions, under a frame that says it now
answers a page. A step that turns its own page's chat on is therefore read twice:
once as the step, once as the page agent. Write its instructions for both
([example 3](#example-3-turn-the-chat-on-from-the-step)).

A page made from a board task belongs to that task. Its page agent starts with the
task's title, description, column, priority, tags and assignee, the way a workflow
step does. The board tools its setup step has reach that task and no other:
`board_get_task` and `board_get_comments` read it, `board_add_comment` comments on
it, and `board_move_task` moves it to another column, which starts that column's
workflow as a step's move does. Anyone who can write in the chat can ask for any of
these: give the setup step `board_move_task` only if every visitor may move the task
and start those workflows. A setup step without these tools leaves the agent with the
task's text only.

### Who it runs as

The page agent runs as the page's owner, shown as **Runs as** on the page and in
the list: the person who turned the chat on, or the run's owner when a step turned
it on. It uses the owner's agent credential and counts against the owner's agent
limits. While its session runs it holds one of the company's workers, like any
session; suspended, it holds none.

### When it runs

- **Starts** on the first message, or with **Start**, on the page or in Flow.
- **Suspends** once **Suspend after** has passed since the session started or last
  woke, or after 23 hours when that is empty, or when a member presses **Suspend**.
  Suspended, it holds no worker and the page stays readable. Nobody is notified.
- **Wakes** on the next message, or with **Wake**.
- Each time it starts or wakes, its first prompt says so, and it does what its
  step says to do then, such as serving its app again. A suspension stops its
  server; the App tab stays open and shows the app as asleep until it serves again.
- **Stops** for good when the chat is turned off, or the page is disabled, expires
  or is taken down. **Reset conversation** stops it too; the next message starts a
  clean conversation.
- A page whose agent fails twice in a row is **Paused** and its owner told by email.
  **Turn back on** in **Page settings** starts the count again.
- A page whose agent cannot start until someone changes a setting is **Paused** at
  once, with the reason on its screen in Flow: its owner has no login for the
  runtime the setup step needs, a connector the step uses is not connected, or the
  page has no owner. Nobody is emailed. Fix the cause, then **Turn back on** on the
  page's screen or in **Page settings**; the messages that waited go to the agent.
  Visitors see the chat as paused, without the reason.

### Messages and comments

Visitors' messages reach the agent as files, never typed into its terminal, and
the page's own instructions win over what a message asks. A message the agent
leaves unanswered for 20 minutes stops holding the others back.

**Comment** on the canvas turns on comment mode: click an element or select text,
pick **Question**, **Change**, **Keep** or **Remove**, and write a note. Places people
have commented on carry a mark on the page.

- **A question goes to the agent at once.** Its button is **Ask agent**. The answer
  comes under your question in the discussion. **Reply** asks further, and
  **Make it a change** turns the answer into a note.
- **Everything else waits.** Those comments stand above the composer, where you can
  edit or remove them, and go with your next message, all at once, so the agent
  redraws once for the whole round. **Send now** on a comment sends that one alone.
  While a [review](#reviews) is open they wait for the review instead.

Comments are kept in your browser until you send them. The line above the composer
says what the agent is doing: starting, working, asleep. The agent's own buttons on
the canvas (a choice, a slider) still send at once.

A message in the chat works the same with a review open: a change you ask the agent
for there is made right away, as a new version. If you have notes you have not sent,
the page does not swap under you: it says **Version 3 is ready**, and you choose
**Show version 3** or **Stay on 2**. Your notes stay either way.

### How the agent answers

The page agent answers with `page_reply`: once for a prompt with one message, and
once for each message when several waited:

| Parameter | What it does |
| --- | --- |
| `text` | The reply, in Markdown, shown in the chat to everyone with the password. Up to 32 KB |
| `reply_to` | The number of the message this answers, so the answer stands under it. Left out, the reply answers everything the agent was given |
| `canvas: true` | Publishes `/workspace/pages/<id>/content/` as the next version with the reply. The same files as the latest version make no new one |
| `app: true` / `app: false` | Opens or closes the **App** tab on the app served on port 7700 |
| `reload_app: true` | Reloads the App tab for everyone who has it open, and opens it where it is closed. For after a server restart only: a reload loses what people were doing in the app |

`app` or `reload_app` without `text` changes the tab without a word in the chat.

### The App tab

A page agent can show a web app it serves, such as a review tool's UI or a
preview of what it builds, in the page's **App** tab. It serves the app on port
7700 of its container, bound to `0.0.0.0` and run in the background, and opens the
tab with `page_reply` and `app: true`. The tab closes when the session ends; a
fresh session closes it, a woken one keeps it.

The tab is on the page, for anyone with the password, and on its screen in Flow,
for members who can write in the project. Opening it moves the keyboard into the
app, so its own shortcuts work at once. When the agent restarts its app, for a new
round of a plan review, it reloads the tab for everyone with `reload_app: true`;
**Reload app** does the same for one person.

The app runs inside the page agent's container, with the setup step's access:
whatever it shows, everyone with the password sees. A setup step that runs on a
runner of your own gets no App tab: the pages service cannot reach a runner's
machine, and the tab shows the app as asleep.

## The canvas

A canvas is one folder with `index.html` at its top, published whole as each
version. Visitors see the latest and can go back to any earlier one.

- **No network.** The canvas may not fetch, open a WebSocket, frame another page
  or submit a form. Scripts, styles, fonts and images come from the folder or are
  inline: no CDN, no web fonts from a font service. A script library such as
  Mermaid works when its file is copied into the folder.
- **No secrets.** Everything in the folder is shown to whoever has the password.
- **Links to a view.** The page passes the query and fragment of its address on to
  the canvas, so a canvas that reads `location.search` or `location.hash` opens on
  the view a link asks for: a dashboard linked as `/?from=2026-12-01&to=2026-12-07`
  after the page's address opens on that week. A link with password puts its
  `#key=` after the query (`/?workflow=1348#key=…`) and carries no fragment of its
  own; the canvas never sees the password. The page's screen in Flow passes its
  query on too, all but `v`, which picks the version there. A filter changed on the
  canvas does not change the address, so a copied address opens the view the link
  asked for. Anyone can write a link: the canvas checks each value and puts it in
  as text.
- **Anchors.** Give every block people may comment on a stable `data-flow-id`:
  sections, cards, table rows, options. Keep the same id for the same thing across
  versions, so a note on version 3 still finds its place in version 4. A note made
  without an id points at a CSS selector and the quoted text instead.
- **Diagram nodes.** A note on a node of an SVG diagram points at the node's
  group: its `data-flow-id`, or else the `id` of the nearest `<g>`. Mermaid gives
  each node's group an id that contains the id you wrote, so write meaningful ids
  (`pay[Payment]`, not `A[Payment]`). The nearest `data-flow-id` wins over the
  node: leave it off the diagram's container.

### The canvas toolkit

Flow adds a small script to every HTML file it serves on the canvas. It gives the
page comment mode with no work from the author, and three calls for the page's own
controls:

| Call | Sends to the chat |
| --- | --- |
| `flow.send(text)` | `text`, as the visitor's message |
| `flow.choose(option)` | the option the visitor chose |
| `flow.set(name, value)` | a control's value: a slider, a toggle |

Each message is marked as sent from the canvas and reaches the page agent like any
other. They need the chat on. Call them on a visitor's click or change, never on
load or in a loop: each call is a message.

### Links to other sites

A link on the canvas to Flow opens in a new tab. A link to any other site first
shows its whole address and asks; **Open in a new tab** opens it. This works the
same on the page itself and on its screen in Flow.

### Documents

When the work is a file (a report in Word, a sheet, a PDF, a chart), the agent puts
it in the version's `documents/` folder, beside `index.html`. Flow shows every
`.docx`, `.pdf`, `.xlsx`, `.xls`, `.csv` and image there as its readers will get
it, in its own viewer on the page's canvas address:

- on the page's screen in Flow, a picker beside the version lists the page and each document, with the number of notes you have left on it;
- on the page itself, for visitors with the password, the same picker appears
  beside the version when the version has documents;
- a link from the page to a document (`<a href="documents/report.docx">`) opens it
  in the viewer.

A PDF or an image shows exactly as the file is. A Word file or a sheet shows close
to Word and Excel, not identically: a page break can fall a paragraph earlier or
later, and a formula saved without its result shows as the formula, so an agent
should write a sheet's values. Tracked changes in a Word file show marked: inserted
text underlined, deleted text struck through.

Reviewers mark a paragraph, a table cell or a place on a PDF page as they mark the
page. The agent reads where each note points: the file, its page or cell, and the
quoted words with the words around them. Change a file and publish it under the
same name, so a note on one version finds its file in the next.

An agent can also mark notes for reviewers on the page (what to check, where a
figure comes from). Flow and the page itself show them by default; turn
**Annotations** off to see the page as its readers will. They are a view, not a
secret: anyone with the password can read them in the page's source.

The agent adds documents, notes for reviewers and links to Flow only when its
step's instructions or the person ask for them: the `flow-canvas` skill tells it
so. The **Show** list holds every document of the version; in Flow, type in it to
find one by name. Word files are drawn in the browser, so a complex layout can
differ a little from Word's.

## Reviews

A step opens a review of a page with `request_review`: `page_id`, an optional
`note` for reviewers, and `on_pass` / `on_fail` for an automatic step whose run has
a board task. The page needs a published version, a page has at most one open
review, and a page agent cannot open one. Nothing waits in the session: the tool
returns the page's address at once.

While the review is open, anyone the page is shared with reviews it:

- they mark places on the canvas, an element, a text selection or a node of a
  diagram, as **Change**, **Keep** or **Remove**, each with a note;
- they ask the page agent about a place with **Question**, and read the answer
  without leaving the review;
- they may give a verdict, **Looks good** or **Needs changes**, add an overall
  note, and submit. Feedback without a verdict is notes only: it closes nothing.

The notes wait in the reviewer's browser until they submit, and go together in
one submission: a reload or a closed tab does not lose them.

Each submission records the page version its reviewer had open, since a page can
get a new version while its review is open. The discussion shows it beside each
feedback.

**A verdict on an older version** does not close the review by itself. When a newer
version is out, whoever gives the verdict is told so first, and either opens the
newer version or confirms the verdict for the one they reviewed. The same goes for
a visitor's verdict a member accepts: it stays about the version the visitor had
open. Notes without a verdict, and a visitor's verdict that waits for a member, are
taken as they are.

- In Flow and on the page, **Submit review** and **Accept this verdict** ask:
  **Show version 2** or **Submit for version 1** (**Accept for version 1**).
- Through MCP, `submit_review` takes `page_version`. Once the page has a newer
  version than the review opened on, a verdict without it is refused, and one on an
  older version needs `confirm_older_version: true`. Notes without `page_version`
  count for the latest version.
- In the page's chat, a verdict is about the version its writer had open. The agent
  asks them before it closes the review on an older one.

**Where to review.** A review has no screen of its own: it is the page, waiting for
an answer. In Flow, open it from **Pages** → **Needs review**, from the Inbox or from
the task. On the page itself, visitors review with **Your name**. Through the personal
MCP: `list_my_reviews`, `list_project_reviews` and `submit_review`. A member in Flow
is named from their account; a reviewer on the page is a visitor, unverified, whoever
they are.

**Reviewing a page.**

1. Click any place on the page and comment. **Comment** is on while a review is open;
   turn it off to click through the page. In comment mode Ctrl- or Cmd-click follows a
   link.
2. Questions go to the agent at once, and you can go on while it answers. When the
   page's chat is off, Flow asks first: **Turn chat on and ask** makes you the person
   the page agent runs as, and **Add to review** keeps the question as a note. On the
   page itself, with the chat off, a question is always a note.
3. Your other notes gather under **Your review**. **Finish review** lists them to
   check, edit or remove, with **Looks good**, **Needs changes** and an overall note.
   Each verdict says what it will do. **Submit review** sends it all together.

**Finish without notes** skips the comments when there is nothing to add. After the
review closes, the top of the discussion says who closed it, where the task is and
whether the agent is at work on the next version, with **Watch the run**. Who asked,
the run and the step are behind the **Review details** button.

### What the feedback and the verdict do

| Who opened the review | Where the feedback goes | What closes it | What happens then |
| --- | --- | --- | --- |
| An interactive session | To the session as it comes: files in `/workspace/pages/<id>/reviews/`, grouped by label, each note with where it points, and a prompt | The first verdict anyone gives, on the page, in Flow or over MCP; the session's person, in their own words; or someone in the page's chat | The session gets the last feedback too, told that a verdict closed the review |
| An automatic step in a run with a board task | Beside the page, for the next run of the task | The first verdict a project member gives in Flow or over MCP, or a visitor's verdict a member accepts; or someone in the page's chat | The task's **review gate** ends: the task moves to `on_pass` or `on_fail`, or its column's workflow runs again |
| An automatic step in a run without a task (a schedule, a webhook) | Kept on the review; every session that has the page as an input reads it | The first verdict a project member gives in Flow or over MCP, or a visitor's verdict a member accepts; or someone in the page's chat | Nothing runs. The verdict's hint says the review holds no task |

On a review an automatic step opened, a verdict given on the page itself is
feedback until a member accepts it, even a member's: they are a visitor there, and
the page tells its reviewers that the team closes the review. On one an interactive
session opened, the page says that the verdict closes it. The person who asked for the review is told of each verdict in
the Inbox. In Flow, **Accept this verdict** on that feedback closes the review with its verdict, recorded as the accepting member's and naming
whose verdict it was. A review an interactive session opened has no such button: any
verdict closes it.

**Did it reach the session?** On a review an interactive session opened, each
feedback in the discussion says how far it got: **Reached the session** with
the time, **Waiting to reach the session** while the session starts, wakes or is
being restored, or **Not delivered** once that session has ended. Flow types its
prompt into the session's terminal only when the agent is between turns, its input
box is empty and nobody has typed there in the last 30 seconds, so the prompt never
cuts into the agent's work or joins words someone left half typed. Feedback waits
while you type in that terminal, and until you send or clear what you typed. Flow keeps trying
feedback and chat messages that have not reached their session yet: a suspended
session is woken for them, and a delivery that gave up is tried again within
five minutes. When the session that asked ends for good (its person finished the
step, it failed, its run moved on without it, or its suspension ran past the
restore window), Flow closes its open review, and the page says it closed when the
session ended. Its feedback is not lost: every later session that has the
page as an input finds it in `reviews/`.

**Closing from the chat.** Anyone writing in the page's chat can tell its page
agent the review is done, with or without a verdict, whoever opened the review.
The agent closes it with `review_complete`, naming their message, and the review
is recorded as closed by them: a member by their account, a visitor by the name
they gave, marked unverified. A review that holds a task then ends its gate as a
member's verdict would. Text in review feedback closes nothing.

**The review gate.** While the gate waits, the card shows **Review** and its
column's workflow does not fire. The gate has no time limit and never goes stale.
When it ends:

- **Looks good** passes it, **Needs changes** fails it;
- with `on_pass` / `on_fail` set, the task moves to that column and its workflow
  starts;
- with no column for that outcome, the task stays and its column's workflow runs
  again. The new run finds the page as a page to edit, and the verdict and the
  notes in its `reviews/` folder;
- closed from the chat without a verdict, it counts as not passed but names no
  column: the column's workflow runs again.

The task's sidebar shows the route under **Waiting for review**; **Finish
review** on the page says what each verdict will do. A person can remove the gate from the task (the ×
on its row): the task then goes on as the other gates decide, or its column's
workflow runs again. The whole set of rules, for a task with several gates, is in
[Where the task goes next](triggers-and-gates.md#where-the-task-goes-next).

### Notifications and reopening

The [Inbox](notifications.md) tells people about reviews. A review an automatic
step opened asks the task's assignee (or its team) and the person whose run it is,
even from a muted project, and turns grey with the verdict once the review closes.
Feedback on any review reaches the person whose session or run opened it,
visitors' feedback included; repeats collapse into one item.

**Open the review again** on the page opens a new review of the latest
version, with the same note and route; for an automatic step's review it puts a
new gate on the task. One an interactive session opened reopens only while that
session runs or can be restored; once it has ended, the next review comes from a
new session.

---

## Examples

Each example names the tools to attach and gives step instructions you can paste
into the step and adapt.

### Example 1: publish a report and finish

**A new page each time.** Attach `page_create` and the board tools the step reads
with.

```markdown
Write the delivery report for this week as a page.

1. Read the board with `board_list_tasks`: what reached Done in the last 7 days,
   what is blocked and why, what has waited more than 14 days.
2. Build the report in `/workspace/report/`: an `index.html` with its CSS beside it.
   Nothing may load from the network. Give each section and each table row a
   `data-flow-id`.
3. Publish it with `page_create`: title "Delivery report, week of <date>",
   folder `/workspace/report`, brief "Weekly delivery report for the team leads".
4. If the run has a board task, comment on it with the page's address
   (`board_add_comment`). Never write a password anywhere: a person shares it.
5. Call `finish_session`.
```

Then the project's owner or a company admin opens the page, presses **Copy link
with password**, and sends the link.

**The same page each time** (a dashboard). Make the page once, from a first run or
with **New page**. Add it to the workflow's **Pages** as **Edit**, start the workflow
from a schedule, and attach the board tools; `page_publish` comes with the page to
edit.

```markdown
Refresh the delivery dashboard.

1. Your context lists one page you can edit. Its current version is in
   `/workspace/pages/<id>/content/`.
2. Read the board with `board_list_tasks` and work out this week's figures.
3. Change the figures and charts in `content/index.html`. Keep every
   `data-flow-id` the page already has.
4. Publish it with `page_publish`. If nothing changed, no new version is made.
5. Call `finish_session`.
```

The page's address and password stay the same, so a link sent once keeps working.

### Example 2: publish and ask for a review

A **Write spec** workflow, bound to the board's **Spec** column in **Auto** mode.
Attach `page_create`, `request_review`, `board_get_task` and `board_get_comments`.
The step must run automatically: in an interactive session the review gets no gate
and the route is ignored.

```markdown
Write the specification for this task as a page and ask for a review.

1. Read the task with `board_get_task` and its comments with `board_get_comments`.
2. If `/workspace/pages/` holds a page this task made, this is a new round: read its
   `content/` and every file in its `reviews/`. Change what reviewers marked Change or
   Remove, answer what they marked Questions in the spec itself, keep what they marked
   Keep, and publish with `page_publish`.
3. Otherwise write the spec in `/workspace/spec/` (`index.html`, no network; a
   `data-flow-id` on every section) and publish it with `page_create`,
   title "Spec: <task title>".
4. Open a review with `request_review`: note "Check the scope, the API and the edge
   cases", on_pass "Design".
5. Call `finish_session`. Do not wait for the review.
```

The card shows **Review**, and the Inbox asks the task's assignee to review the
page. **Looks good** from a member moves the task to **Design**,
whose workflow starts. **Needs changes** names no column, so the **Spec** workflow
runs again, finds the feedback (step 2), publishes the next version and opens a new
review. `on_fail: "Spec"` would do the same, since the task is already there.

### Example 3: turn the chat on from the step

Mockups the requester refines by talking to the page. Attach `page_create`,
`page_chat_enable`, `board_get_task` and `board_add_comment`. The page agent takes
this same step as its setup, so the instructions cover both roles.

```markdown
Draw the options for the screen this task describes, and open the page for a
conversation.

1. Read the task with `board_get_task`.
2. Draw two or three options side by side in `/workspace/options/index.html`, each in
   its own `<section data-flow-id="option-a">` with a heading, its trade-offs, and a
   button: `<button type="button" onclick="flow.choose('Option A: tabs')">Choose A</button>`.
3. Publish it with `page_create`, title "Options: <task title>".
4. Turn the chat on with `page_chat_enable` for that page.
5. Comment on the task with the page's address, then call `finish_session`.

## As the page's agent

When your context says you are the agent of a page, steps 1 to 5 are done: never call
`page_create`. Answer visitors in the chat. Redraw the options only when someone
asks, keeping each option's `data-flow-id`, and say what changed. When someone
chooses an option, confirm it in the chat and comment on the task with
`board_add_comment`: "Chosen: <option>, by <name>".
```

The run's owner gets an email that the chat is on, and the task's activity records
it. The page agent runs as the run's owner.

### Example 4: a page agent that serves an app

A live preview of a web app, for people who do not run it themselves. The page has
no canvas; its agent serves the app's dev server on port 7700.

1. Make a workflow that holds page agents' setups, for example **Page agents**, with
   a step **Live preview**. Give it no trigger: the step never runs on its own. Attach
   the repository, and write:

   ```markdown
   You serve a live preview of the web app in the attached repository.

   When your session starts, new or woken:
   1. In the repository, run `npm ci` if `node_modules` is missing.
   2. Start the dev server in the background, on all interfaces, port 7700:
      `nohup npm run dev -- --host 0.0.0.0 --port 7700 > /tmp/app.log 2>&1 &`
   3. Wait until `curl -sf http://127.0.0.1:7700/` answers, then call `page_reply`
      with `app: true` and no text.

   When a message asks for a change, make it in the repository and say in the chat
   what you changed; the dev server reloads by itself. If you had to restart the
   server, pass `reload_app: true` with your reply. Never commit or push.
   ```

2. **Pages** → **New page**: title "Checkout preview", a brief, **Setup step**
   **Live preview**, **Turn chat on**, **Create page**.
3. On the page's screen, press **Start**. The agent starts, serves the app and
   opens the **App** tab.

The App tab shows the app to everyone with the password, and anyone with the
password can ask the agent for changes in the chat. On Kubernetes the App tab needs
the operator's setup ([Turning pages on](#turning-pages-on)).

### Example 5: a canvas reviewers can point at

A tech design with a table and a Mermaid diagram. Copy `mermaid.min.js` into the
folder (from the `mermaid` npm package's `dist/`): the canvas loads nothing from
the network.

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Checkout redesign</title>
  <link rel="stylesheet" href="./style.css">
</head>
<body>
  <main>
    <section data-flow-id="summary">
      <h1>Checkout redesign</h1>
      <p>One page instead of three; guest checkout by default.</p>
    </section>

    <section data-flow-id="scope">
      <h2>Scope</h2>
      <table>
        <tr data-flow-id="scope-guest"><td>Guest checkout</td><td>In</td></tr>
        <tr data-flow-id="scope-wallets"><td>Wallet payments</td><td>Later</td></tr>
      </table>
    </section>

    <h2>Flow</h2>
    <figure>
      <pre class="mermaid">
flowchart LR
  cart[Cart] --> details[Details] --> pay[Payment] --> done[Confirmation]
  pay -- declined --> details
      </pre>
      <figcaption>A declined payment returns to the details step.</figcaption>
    </figure>
  </main>
  <script src="./mermaid.min.js"></script>
  <script>mermaid.initialize({ startOnLoad: true });</script>
</body>
</html>
```

A note on the row comes back with `data-flow-id=scope-wallets`; a note on the
**Payment** node comes back with the id Mermaid gave the node's group, which
contains `pay` (for example `flowchart-pay-2`). The figure carries no
`data-flow-id`, so that the node, not the whole diagram, is what a note points at.
In a hand-drawn SVG, put the id on the node's group: `<g data-flow-id="pay">`.

A review's feedback, as the next run reads it in `reviews/`:

```markdown
## Sam Lee (member): needs changes

### Change
- data-flow-id=scope-wallets — quote: "Wallet payments"
  We need these in the first release.

### Questions
- diagram node flowchart-pay-2 — quote: "Payment"
  What happens after three declines?
```

### Example 6: controls that talk to the agent

On a page with the chat on, the canvas toolkit turns the page's own controls into
chat messages:

```html
<section data-flow-id="option-a">
  <h2>A: tabs across the top</h2>
  <p>Fastest to scan; crowded past six sections.</p>
  <button type="button" onclick="flow.choose('Option A: tabs across the top')">Choose A</button>
</section>

<label>Density
  <input type="range" min="1" max="3" value="2" onchange="flow.set('density', this.value)">
</label>

<button type="button" onclick="flow.send('Show the same screen in dark mode')">
  Dark mode
</button>
```

A click on **Choose A** writes "Option A: tabs across the top" into the chat as the
visitor's message, marked as sent from the canvas, and the page agent answers it.
The slider uses `onchange`, so releasing it sends one message, not one per step.

### Example 7: a review loop on a board

A board with **Backlog**, **Spec**, **Design**, **Implementation**, **Code
Review** and **Done**, where **Spec** and **Design** are bound in **Auto** mode:

| Column | Its step ends with | Looks good | Needs changes |
| --- | --- | --- | --- |
| **Spec** | the spec page, `request_review` with `on_pass: "Design"` ([example 2](#example-2-publish-and-ask-for-a-review)) | moves to **Design** | **Spec** runs again with the feedback |
| **Design** | the options page of [example 3](#example-3-turn-the-chat-on-from-the-step), then `request_review` with `on_pass: "Implementation"`; on a new round it revises its page, as the spec step does | moves to **Implementation** | **Design** runs again with the feedback |

What happens to a card:

1. Card #42 enters **Spec**. The step publishes "Spec: Guest checkout", opens a
   review and finishes. The card shows **Review**; its assignee gets an Inbox item.
2. The assignee opens the review from the Inbox, selects "Wallet payments" on the
   canvas, marks it **Change**: "Needed in the first release", finishes the review with
   **Needs changes** and submits.
3. The review closes and its gate fails. No `on_fail` column, so **Spec** runs
   again. The new run reads the note in `reviews/`, publishes version 2 and opens a
   new review.
4. The assignee checks version 2 and submits **Looks good**. The card moves to
   **Design**, and the **Design** workflow starts. It reads the spec page (a page
   its task made) and draws the options.
5. The requester talks to the Design page's agent, chooses an option, and writes in
   the chat that the review is done, approved. The agent closes the review; the card
   moves to **Implementation**.

How several gates on one task decide, and a board that also routes on CI, are in
[Triggers and Gates](triggers-and-gates.md#where-the-task-goes-next).

---

## Limits

| What | Limit |
| --- | --- |
| A version | 20 MB and 500 files, with `index.html` at its top; regular files only (no symbolic links); `.git` folders are left out |
| The canvas | No network: no fetch or WebSocket, no frames, no form submissions |
| A chat message | 8 KB, comments sent with it included |
| Comments sent with one message | 50 |
| A page agent's reply | 32 KB |
| Messages waiting for the agent | 50, members' included; past that the page refuses visitors' new messages until the agent catches up. Members in Flow can still write |
| Open reviews | One per page, and only on a page with a published version |
| One review submission | 200 notes, 64 KB |
| Feedback on one review from visitors with the password | 100; members' feedback is not counted |
| Title / brief / review note | 200 / 4,000 / 4,000 characters |
| A password you set | 12 characters at least; Flow's own are 24 |
| Wrong passwords | 10 from one address, 100 or 500 in all, within 15 minutes. Past 10 the page refuses every unlock from that address. Past 100 it refuses every address that got the password wrong, so a visitor who has not can still unlock it. Past 500 it refuses every address. Each lasts until the 15 minutes end |
| Requests to the pages domain | `PAGES_RATE_PER_MIN` a minute from one address across all pages, counted apart for pages, their canvases and their App tabs (300 by default) |
| **Suspend after** | 15 to 1,380 minutes; empty means 23 hours |
| Lifetime | 30 days from creation (`PAGES_EXPIRY_DAYS`) unless you set another day or **Never expires** |

## Expiry and retention

- A page expires 30 days after it was made (the operator's `PAGES_EXPIRY_DAYS`),
  or on the day set for it: in **New page**, in **Page settings**, or by an agent
  through `expires_at`. It can be changed at any time, to a later or an earlier day,
  or to **Never expires**.
- A day picked in Flow lasts to its end in your time zone. A day an agent passes
  (`2027-03-15`) lasts to its end in UTC; a time with an offset is taken as it is.
  A moment in the past is refused: to stop serving a page now, **Disable** it.
- An expired page is not served and its agent stops; nothing is deleted, and a later
  day serves it again.
- **Disable** stops serving a page at once and stops its agent. A disabled page,
  with its versions and transcript, is deleted 30 days after it was disabled, or
  after its settings were last saved, if that was later.
- After **Reset conversation**, the archived transcript's messages are deleted once
  they are 30 days old.
- Every version is kept while the page exists.
- A platform admin can take a page down; it is then not served.

## Activity

A task's activity records each review opened, each review submitted and who
closed it, a chat turned on by a step, a move made by a gate, and, for a step that
needs a person, who completed it.
