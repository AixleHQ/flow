# Pages and reviews

A **page** is something an agent made for people to look at and use: a report, a
plan, a diagram, a small app. Flow serves each page at its own address on the
**pages domain**, behind a password, and keeps every version an agent publishes.
A page can have a **chat**, answered by a page agent that changes the page as
visitors ask, and it can be opened for a **review**, where people mark places on
it and give a verdict.

The design, with the threat model behind each rule, is
[docs/design/interactive-pages.md](../design/interactive-pages.md).

---

## Turning pages on

Pages run JavaScript, so they are never served from the app's own domain. An
operator runs the `pages` service on a registrable domain of its own (for
example `aixle.page`), with a wildcard DNS record and certificate for
`*.<domain>`, and sets on both the app and the service:

| Variable | What it is |
| --- | --- |
| `PAGES_DOMAIN` | The pages domain. Blank means no pages at all. |
| `PAGES_INTERNAL_TOKEN` | The bearer the service presents on its calls to the app. |
| `PAGES_SIGNING_KEY` | The key of signed canvas URLs and access cookies. |

Every variable, with its default, is in [Configuration](../reference/configuration.md). In
development `docker compose --profile pages up -d pages` serves
`*.pages.localhost:4006` with the app's defaults.

Then anyone who can change the project's settings turns on **Allow pages in
this project** under **Interactive pages** in the project's **Settings**. With
it off, no page of the project is served and no new page can be made.

## How a page is made

A step makes a page with the `page_create` tool and publishes new versions with
`page_publish`: the agent writes the page's files (HTML, CSS, JavaScript,
images; no network calls) into `/workspace/pages/<id>/content/` and publishes
the folder. Publishing the same files as the latest version makes no new one.
A page need not have a canvas: `page_create` without a folder makes one that is a
chat, or the app its page agent serves. The step needs the tools attached like
any other. The `flow-canvas`
skill, which tells the agent how to lay a page out and what a page may not do,
comes with them.

A workflow and a step can also take existing pages as inputs, in the builder's
**Pages to read** and **Pages to edit** lists (`page_ids` / `edit_page_ids`,
`base_page_ids` / `base_edit_page_ids` over the API and MCP; `list_pages` lists
a project's pages). A session gets each page's latest content in
`/workspace/pages/<id>/content/`, read-only unless it may edit. Pages the run,
or its task, made are editable without being listed. A new session picks pages
in its form.

## The Pages section

**Pages** in the project's sidebar lists the project's pages. A page's screen
shows:

- the page itself: its canvas, framed from its own address, with its versions,
  and its **App** tab while its page agent serves an app. A page without a canvas
  opens on its app, or on its chat;
- its link and password. A person with the link and the password can open the
  page; members open it here without the password. Regenerate the password to
  shut everyone else out;
- what the page's visitors can reach through its agent: the tools, skills,
  connectors, repositories, secrets, files and pages of the step it takes its
  setup from;
- its chat, and the open review if there is one.

A page expires 30 days after it was made unless someone renews it. Disabling a
page stops serving it at once; a platform admin can take a page down.

The pages made for a task are listed on the task, beside its assets.

## Chat and the page agent

With the chat on, a visitor writes on the page and a **page agent** answers in
the chat. It redraws the page when a message asks for a change or its step's
instructions say so, not to answer a question. The page agent is an interactive session that
takes its runtime, tools, skills, connectors and access from a workflow step you
pick: give it only what anyone with the password may use. It starts on the first
message, or with **Start** on a page without a canvas, is suspended when the page
goes quiet, and wakes on the next message or with **Wake**. Each time it starts or
wakes, it is told so and does what its step says to do then, such as serving its
app again.
Chat runs on Claude Code steps.

- **A person** turns the chat on from the page's screen, picking the step.
- **A step** given the `page_chat_enable` tool turns the chat on for a page its
  run made. The page's owner is told by email and the task's activity says so.
  The builder warns when a workflow started by an email or a webhook gives a
  step this tool: text from outside could ask it to open a chat and post the link.

**Comment** on the canvas turns on comment mode: click an element or select text,
pick what you want (keep, change, explain, remove) and write a note. Comments
wait above the composer, where you can edit or remove them, and go with your
next message, all at once, so the agent redraws once for the whole round. They
are kept in your browser until you send them. The agent's own buttons on the
canvas (a choice, a slider) still send at once.

Visitors' messages reach the agent as files, never typed into its terminal, and
the page's own instructions win over what a message asks. A page whose agent
fails twice in a row is paused and its owner told; turning the page back on
starts again.

A page a run made from a board task belongs to that task, and its page agent
starts with the task's title, description, column and assignee, the way a
workflow step does. The board tools its step has reach that task and no other:
`board_get_task` and `board_get_comments` read it, `board_add_comment` comments
on it. A step without them leaves the agent with the task's text only.

A page agent can also show a web app it serves, such as a review tool's UI or a
preview of what it builds, in the page's **App** tab. It serves the app on port
7700 of its container and opens the tab itself; the tab closes when the session
ends. The tab is on the page and on its screen in Flow, where members who can
write in the project open it. Opening it moves the keyboard into the app, so its
own shortcuts work at once. When the agent restarts its app, for a new round of a
plan review, it reloads the tab for everyone who has it open; **Reload app** does
the same for one person.

## Reviews

A step opens a review of a page with `request_review`. While it is open:

- anyone the page is shared with marks places on it: an element, a text
  selection or a node of a diagram, each as **Keep**, **Change**, **Question** or
  **Remove**, with a note;
- they give a verdict, **Looks good** or **Needs changes**, and submit. A member
  signed in to Flow is named from their account; a visitor gives a name, shown
  as unverified.

The notes wait in the reviewer's browser until they submit, and go together in
one submission: a reload or a closed tab does not lose them.

Members review from the page, from the project's **Reviews** screen (open
reviews, with a filter for the ones you have not reviewed, and completed ones),
or through their personal MCP: `list_my_reviews`, `list_project_reviews` and
`submit_review`.

Where the feedback goes depends on who opened the review:

- **An interactive session** gets each review's feedback as it comes, grouped by
  label with where on the page each note points. Its person closes the review
  in their own words, or with `/review-complete`.
- **An automatic step** in a run made from a task puts a **review gate** on the
  task. The card shows **Review**, and the column's workflow does not fire while
  the gate waits. The first member's verdict closes the review and resolves the
  gate, which fires the column's workflow again; the new run finds the feedback
  and the verdict beside the page's content. When the step named columns in
  `on_pass` / `on_fail`, the verdict moves the task there instead
  ([Where the task goes next](triggers-and-gates.md#where-the-task-goes-next)). A visitor's verdict is feedback only. A
  review gate never goes stale; a person can clear it from the task.
- **Anyone writing in the page's chat** can tell its page agent the review is
  done, interactive or gated, with or without a verdict. The agent closes it, and
  the review is recorded as closed by them: a member by their account, a visitor
  by the name they gave, marked unverified. A gated review's task then goes where
  that verdict sends it, as after a member's; closed without a verdict, it runs
  its column's workflow again.

The [Inbox](notifications.md) tells people about reviews. A review an automatic step opened
asks the task's assignee (or its team) and the person whose run it is, even from a
muted project, and turns grey with the verdict once a member gives one. Feedback
on any review reaches the person whose session or run opened it, visitors' feedback
included; repeats collapse into one item.

A closed review can be opened again from its screen. One an interactive session
opened reopens only while that session runs or can be restored; once it has
ended, the next review comes from a new session.

## Activity

A task's activity records each review opened, each review submitted and who
closed it, a chat turned on by a step, and, for a step that needs a person, who
completed it.
