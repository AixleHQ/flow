# Templates

Ready-made setups you can install instead of building from scratch: a single
agent, skill, tool, connector, file or variable, boards, a workflow, or a
whole project with its boards, agents and workflows. They come from two catalogs:

- **Community templates** — the public catalog. Every template is reviewed by
  the Flow maintainers before it appears in it.
- **Company templates** — what people in your company published from its
  projects, for the company only. See
  [Company workspace](/docs/company-workspace#company-templates).

## Browsing

Open **Community templates** in the sidebar, or go to `/templates` on your installation.
The catalog is readable without signing in, so you can share a link to a
template with someone who has no account yet.

Every template belongs to a **publisher** (its namespace), shown on the card —
with a check mark for publishers the Flow maintainers have verified. Filter the
catalog by publisher to see one vendor's templates. Two publishers can each
have a template with the same name; a template's full name is
`publisher/template`, as in `aixle/code-reviewer-agent`.

Each template page shows what it creates, what it needs from you, and what it
does **not** bring along: cards, comments, runs, secret values, integrations and
repositories never travel in a template.

## Installing

Press **Install** on the template page (you are asked to sign in first if you
are not). Then:

- **Where it goes.** Any template can go into a project you already have, or
  into a new one that you own.
- **Settings.** A template can ask for a few values, such as a branch name or a
  language. Secrets it needs can be pasted here or added later.
- **What happens.** A table lists every resource and whether it is created, an
  existing one is used, or it conflicts. A conflict means the project already
  has something with the same name but different content: choose **Install as
  copy** (it gets a `(2)` or `_2` suffix) or **Use existing**. Warnings above
  the table name what will not work as the template expects: a platform tool
  turned off on this installation, a step that routes tasks to a column the
  project does not have, or page tools on an installation with no pages domain.
- **Boards.** A template carries every board of the project it was made from,
  each with its name, key and columns, and the columns no board holds; one made
  before templates carried several boards holds one board, which gets a key made
  from its name. A new project, or one with no board yet, gets every board as
  the template has it.
  In a project that already has boards, choose for each template board
  **New board** or **Merge into** one of yours; nothing is chosen for you, and
  **Install** waits until every board has a choice:
  - **New board** takes the template's name and key; when the project already
    uses either, type another (the key is 2–5 letters or digits).
  - **Merge into** adds the template board's columns that board lacks to its
    end, in the template's order.
  - A template column whose name the project already uses is that column, now
    shared; the page lists them. A shared column runs one workflow: when it
    already runs another one than the template's, choose which to keep. The
    other stays in the project, on no column.

  An agent installing through the [personal MCP server](/docs/mcp)
  (`install_template`) is asked the same: until it passes the answers in
  `boards` and `workflow_choice`, the tool installs nothing and lists what is
  still open.
- **Pages.** A template whose steps publish [pages](/docs/pages) (they list
  a page tool, such as `page_create`, `request_review` or `page_chat_enable`) turns **Allow pages in
  this project** on in the new project it creates. Installed into a project
  where pages are off, it leaves a checklist item instead.

Installing the same template twice with nothing changed reuses what is already
there instead of duplicating it.

## After installing: the setup checklist

The install ends on a checklist of what is left before the template runs on its
own:

- **Secrets** — paste the value; it is attached to every step that needs it.
- **Integrations** — connect GitHub, Slack or another provider; the item
  resolves by itself once it is connected.
- **Repositories** — pick one of the project's repositories to attach.
- **Sign-ins** — MCP servers that use OAuth need one sign-in from the project's
  MCP servers page.
- **Pages** — press **Turn on** to allow pages in the project. It takes someone
  who can change the project's settings; turning pages on in the project's
  **Settings** ticks the item off too.
- **Triggers** — every trigger is installed **inactive**, so nothing fires
  before the setup is done. Press **Activate** when you are ready. A trigger that
  runs unattended (schedule, Slack, webhook, email) still needs auto-run enabled on
  every step, and the checklist tells you which steps are missing it. An email
  trigger gets a new address of its own. Its sender list is not copied: a trigger
  that only listed senders comes in as **Project members**.

You can come back to the checklist at any time; items completed elsewhere are
ticked off the next time you open it.

## Publishing your own

A template is made by an agent, never by a form: **Publish as template** on a
workflow's card opens Aixle Builder with the request written, or ask your own
agent, connected to Flow's [personal MCP server](/docs/mcp). Both use the
`publish_template` tool and follow the server's `publish-template` guide
(`/flow:publish-template` in Claude Code). Choose what goes in — the whole project,
workflows, the boards, or single agents, skills, tools, MCP servers, files or
variables; everything they use comes along. The boards go together: every board
with its name, key and columns, and every column of the project once.

The agent asks which catalog the template is for, and never chooses for you:

- **Company** — everyone in the project's company sees it and can install it.
  The agent shows you a preview first: who will see it, the variables with their
  values, the secrets by name, the triggers and the files with their sizes. It
  publishes only after you confirm, and a package that changed since the preview
  is refused. Publishing the same resources again from the same project makes a
  new version; a name another project already uses is refused.
- **Agency** — for an agency admin, from a project in a client or in the agency's
  own workspaces: the agency's people install it in its clients
  ([Partner agencies](/docs/partner-agencies)). Previewed and confirmed the same way.
- **Community** — a pull request to the public
  [AixleHQ/flow-templates](https://github.com/AixleHQ/flow-templates) repository,
  under a namespace you own. A new namespace is registered in the same pull
  request, in the repository's `namespaces.yaml`; the maintainers approve it, and
  from then on only its owners can change its templates. Your agent helps you turn
  project-specific values into install settings and opens the pull request with
  your own GitHub access; Flow never stores the package or holds access to the
  repository. Aixle Builder stops at the package: open the pull request from your
  own agent.

Anything that cannot be carried safely stops the publish with a reason — for
example a literal value in an MCP header, which has to become a
[secret](/docs/secrets) first.

Some things stay with the project and the export says so in its notes: pages
attached to steps, runners, cloud roles, integrations and trackers attached to
workflows, and the team a trigger runs as (installed, it runs as the installer).
Platform tools that sessions get on their own, `page_publish` and `page_reply`,
are left out.

Steps that route a task through a gate (`on_pass` / `on_fail` of
`request_review` or `board_create_gate`, see [Triggers and gates](/docs/triggers-and-gates))
name columns in quotes, as `on_pass: "Design"`. In a template with boards
each name must be one of its columns exactly, or the catalog refuses the
template. A workflow template routes to columns of the project it is installed
into; the install warns when the project lacks one.

## For operators

- Every installation mirrors the same public repository and shows only what it
  has mirrored; installs never fetch anything live.
- The mirror syncs every hour. **Admin → Catalog syncs → Sync template catalog**
  runs it immediately.
- A template the maintainers withdraw disappears from the catalog and can no
  longer be installed. Projects that already installed it are not changed.
