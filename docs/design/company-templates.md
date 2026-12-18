# Company templates

Built. Where the build departs from the proposal below:

- **The template page** is the existing `/templates/<namespace>/<slug>`: a company's template opens there for its
  members and is a 404 for anyone else. It carries **Publish new version** and **Withdraw**; **Install** on it goes to
  the install page of the template's company, whichever company the person was last on.
- **Who withdraws** (§5.5): the publisher, the owner of the source project, and the company's owners and admins
  (`CatalogTemplate#withdrawable_by?`).
- **Publish as template** is on a workflow's card only. `AixleBuilderController#start` accepts every kind of §5.1
  (`workflow`, `board`, `agent`, `skill`, `tool`, `mcp_server`, `asset`, `config_item`), but the board, agent, skill,
  tool, MCP server and file pages have no button yet: those are published by asking the agent.
- **`search_template_catalog`'s `source`** is `community` or `company`. Agency templates stay out of search,
  `get_template` and `install_template`, since they are installed from the console (§5.4).
- **The move** (§8) is `Templates::MoveWorkflowCatalogJob`, enqueued 15 minutes after the migration runs, so the new
  release's workers take it. It also refuses a workflow whose project the whole company cannot open (visibility
  `company_owners` or `private`): the old catalog showed it only to those who could open the project. Inbox items go
  through the usual fan-out, so a recipient who cannot open the project gets none. The Inbox kind is
  `company_template.not_moved`; its item links to the workflow.
- **Removed in this change already**: the workflows' publish and unpublish actions and routes, `Workflow#publish!`,
  `#unpublish!`, `.published` and `.published_in_company`, the Workflow Catalog's controller, policy and page, and
  `published_at` in `WorkflowResource` and `get_workflow`. The follow-up drops the two columns and the job.
- **Checked on a copy of production's published workflows**: all of them exported and moved; a re-run changed
  nothing; a second workflow of a taken name got the project's name; each moved template installed into a new
  project and into an existing one, with its chat trigger off and its secrets and sign-ins on the checklist; an
  install into another company was refused.

A company gets a template catalog of its own. It uses the same packages, exporter and installer as the Community
catalog and the agency catalog. It replaces the company's **Workflow Catalog**, and every workflow published to that
catalog moves into it when the change deploys. Any resource of a project can be packed into a template, and
templates are made in one way only: through the personal MCP, by the person's own agent or by Aixle Builder. That
covers agency templates too.

Related: [agency-partners.md](./agency-partners.md) §6.5 (agency templates, the same mechanism with another owner),
[project-visibility.md](./project-visibility.md) (who sees a project), [notifications.md](./notifications.md) (Inbox).
User-facing pages today: `app/frontend/pages/Docs/data/pages/company-workspace.md` (Workflow Catalog) and
`app/frontend/pages/Docs/data/pages/templates.md` (the Community catalog).

## 1. What there is today

Flow shares work in three ways, built on two engines.

| | Workflow Catalog | Community templates | Agency templates |
| --- | --- | --- | --- |
| What it is | `workflows.published_at` on a live workflow (`Workflow.published_in_company`) | `catalog_templates` rows mirrored from the public templates repository | `catalog_templates` rows with `agency_id` |
| Who sees it | Company members who see the source project | Everyone | The agency's staff |
| How it is made | **Publish to catalog** on Workflows | The person's agent, through `export_template` and the `publish-template` guide, opens a pull request | **Publish a project** in the agency console, whole projects only |
| What is offered | The workflow as it is right now | The package reviewed at a commit | The package published at a version |
| Copy engine | `WorkflowDuplicator` | `Templates::Planner` + `Templates::Installer` | `Templates::Planner` + `Templates::Installer` |
| What the copy carries | Agents, tools, skills, MCP servers | Everything the `Templates::Exporter` carries | Everything the `Templates::Exporter` carries, files included |
| Versions | None; copies keep no link to the source | A version per package, recorded on `template_installs` | A version per publish, recorded on `template_installs` |

The Workflow Catalog has these limits:

- **A copy takes whatever the source holds at that moment.** A half-finished edit of the source is what the next
  person copies.
- **Files, secrets, variables and triggers are left behind.** The person who copies has to find out by hand what
  is missing.
- **When the source goes, the catalog entry goes too.** Archiving the workflow or making its project private takes
  it out of the catalog.
- **There is a second copy engine.** `WorkflowDuplicator` resolves names, references and repositories differently
  from the installer, so the two drift.

## 2. Decisions

| Question | Decision |
| --- | --- |
| How an install gets a newer version | It does not. An install is an independent copy, as **Copy to project** is today. Nothing in an installed project points at a newer version; the template's page shows the version it is at. |
| Who sees a company template | Every member of the company, whatever the visibility of the source project. Publishing is the act of sharing. |
| Who publishes, and publishes new versions | Into the company's catalog: anyone who can write to the source project, as with **Publish to catalog** today. Into an agency's catalog: an agency admin who can write to the source project. Into Community: anyone, through a pull request the repository's maintainers review. |
| Who withdraws a template | Its publisher, an admin of the source project, or a company owner or admin. |
| What can be packed | Any resource of a project, alone or with others: workflows, the board, agents, skills, tools, MCP servers, files, variables (§5.1). |
| What a chosen resource brings along | Everything it uses comes too, and cannot be left out. A template always works on its own. |
| Project files | They go into the template, so each install gets its own copy. The person is told which files go, and that the whole company will see them, before anything is published. |
| How a template is made | Only through the personal MCP: the person's own agent, or Aixle Builder in the project. There is no publish form. |
| Which catalog it goes to | One tool, `publish_template`, with a required `target`: `community`, `company` or `agency`. There is no default: without a target the tool lists the ones the person can use and the agent asks. `export_template` goes (§5.3). |
| Buttons in the app | **Publish as template** on a resource, and **Publish new version** on a template, open Aixle Builder in the project with the request written for the person. |
| Agency templates | Made the same way, through the MCP. The console's **Publish a project** form goes. The console keeps the catalog, **Install**/**Update** in clients, and **Withdraw**. |
| Community templates | Still a pull request to the public repository: `publish_template` with `target: community` returns the package and the agent opens the pull request. |
| Where a new version comes from | Only from the template's own source. Publishing a different source under a taken name is refused. |
| The source is archived or deleted | The template stays. No new version can be published until the source is back. |
| Company templates page | The catalog, a template's page, **Install** and **Withdraw**. |
| Menu | Two items: **Company templates** (replaces Workflow Catalog) and **Community templates** (today's Templates). |
| Personal MCP | Search and install company templates; publish to any catalog through `publish_template` (§5.3, §5.4). |
| Moving the published workflows | Automatically, when the release deploys. A workflow the exporter refuses leaves the catalog, and its publisher gets an Inbox item saying why. |
| Agency templates in clients' catalogs | No. An agency template is not put into a client's company templates. |

## 3. Model

`catalog_templates` gains:

- `company_id` (FK to `companies`, `on_delete: :cascade`), nullable. A check constraint allows at most one of
  `agency_id` and `company_id`; a row with neither is a Community template.
- `published_by_id` (FK to `users`, `on_delete: :nullify`). Agency rows use it too.
- `source_project_id` (FK to `projects`, `on_delete: :nullify`) and `source_selection` (jsonb): the resources that
  were chosen (§5.1), so a new version re-runs the same export.

The row namespace is `company--<company slug>`. The package inside carries `company-<company slug>`, as an agency's
does (`agency--` / `agency-`): the package schema forbids `--`, and that keeps the namespace out of reach of the
public repository. Company slugs are set at creation and not edited, so the namespace does not go stale.
`(namespace, slug)` stays unique, so `TemplateInstall#catalog_template` keeps finding the row.

There is one row per template, as for agencies. Publishing a new version overwrites the package and bumps
`version`. Only the current version can be installed. Earlier versions survive only as what was installed from them.

### 3.1 Scopes that must change

Every read path of the public catalog assumes that a row without `agency_id` is public. It must become "without
`agency_id` and without `company_id`":

- **`CatalogTemplate.listed`.** This one matters most. `Templates::CatalogSync#revoke_missing` revokes every
  `listed` row the public repository no longer holds.
  - The templates sync runs hourly (`schedules.yml`, cron `20 * * * *`). The weekly syncs are the connector and
    skills catalogs.
  - It skips work only when every `listed` row is at the repository's commit (`mirrored?`). A company row never
    is, so the first run after a company template appears does a full sync and revokes it, even with nothing new
    upstream.
- **`CatalogTemplate.find_by_identifier`**, which the personal MCP tools use.
- **`Templates::CatalogSync#upsert`**, which looks rows up with `agency_id: nil`.
- **`ProductTour` and the `/admin` catalog counts**, through `listed`.

`CatalogTemplate.visible_to(user)` also admits rows whose `company_id` is one of the person's active memberships,
delegated agency rows included: an agency's people inside a client are members there.

## 4. Who sees and installs

- **Visibility.** A company template is listed to every member of its company and to nobody else. The visibility of
  the source project is not inherited. The publish preview says so (§5.3).
- **Install target.** An install goes only into the template's own company: an existing project of that company, or
  a new project in it for a project template. The planner checks this as a precondition. A person in two companies
  cannot carry one company's template into the other. The check also covers the MCP `install_template` and URLs
  built by hand.
- **Roles.** The rules for creating projects and writing to them are the same as for Community templates. A viewer
  browses the catalog but does not install.

## 5. Making a template

### 5.1 What can be packed

The person chooses any set of the project's resources. The exporter adds everything they use and refuses what it
cannot carry faithfully, as it does today (fail closed).

| Chosen | Brings along | Exporter argument |
| --- | --- | --- |
| Workflow | Its steps and sub-steps, agents, skills, tools, MCP servers, files, variables and secrets by name, its non-column triggers | `workflow_ids` |
| Boards | Every board with its name, key and columns, every column of the project, and the column triggers of the chosen workflows (§6.2) | `include_board` |
| Agent | Its skills, tools and MCP servers | `agent_ids` |
| Skill | Its files | `skill_ids` |
| Tool | Its files and the variables it requires | `tool_ids` (new) |
| MCP server | Its connector manifest, or the custom server's settings; header and env values as `config_item:` references | `mcp_server_ids` (new) |
| File | — | `asset_ids` (new) |
| Variable or secret | — | `config_item_ids` (new) |

What never goes into a template, whatever is chosen:

- secret values (secrets go by name only);
- integration credentials and OAuth sign-ins;
- repository identities (a repository is a requirement the installer asks for);
- cards, comments and runs.

Exporter changes:

- **The four new arguments.** The code that walks servers, tools, files and variables is already there; today it is
  reached only through what a workflow, agent or skill uses. Every argument's id must belong to the source project.
- **Every export packs the files it uses** (`include_assets: true`).
- **`Package::RESOURCE_SECTIONS`** gains `variables`, so a variables-only package is not "empty".
- **The derived kind.** `Package#kind` gains `tool`, `files` and `variables` after `skill`. Today a package with
  neither workflows, a board, agents nor skills comes out as `connector`, whatever it holds. `connector` is kept for
  a package that has MCP servers.
- **The publish tool (§5.3)** takes the same arguments for every target, Community included.

### 5.2 Only through the MCP

A person makes a template in one of two ways:

- **Their own agent**, connected to the personal MCP (Claude Code, Codex and the others).
- **Aixle Builder** in the project. It already serves every personal tool that takes `project_id`
  (`Tools::BuilderToolset`), so the publish tool reaches it without extra wiring. It runs as the person, through the
  same policies.

The app has no publish form. It has two buttons that start Aixle Builder with the request already written:

- **Publish as template** on a resource: a workflow's row on **Workflows** (replacing **Publish to catalog**), and
  the board, agent, skill, tool, MCP server and file pages.
- **Publish new version** on a template's page. It opens Aixle Builder in the source project. It is disabled, with
  the reason, while the source project or any chosen resource is archived or deleted.

`AixleBuilderController#start` takes the request as `publish: { kind, id }` or `new_version_of: <template id>`. It
writes the prompt itself; a link never carries prompt text, so a crafted URL cannot put words into the Builder's
prompt. The request names the resource, not the catalog: the Builder asks the person where it goes, as the tool
requires (§5.3). **Publish new version** names its template, so its catalog is known. Without a connected runtime the
button says so and links to connecting one, as the Builder does today.

### 5.3 The publish tool

One tool, `publish_template`, makes templates for all three catalogs. It replaces `export_template`. It takes:

- `project_id`;
- `target`, required and with no default: `community`, `company`, or `agency` with `agency_id`;
- `name` and `summary`;
- the chosen resources (§5.1);
- for `community`: `namespace` (one the person owns in the repository's `namespaces.yaml`) and `slug`;
- for `company` and `agency`: `template`, set to publish a new version of that template, and `confirm`, the digest
  from the preview.

**Without `target`, it publishes nothing.** It returns the targets the person can use from this project:

- `community`;
- `company` (the project's company);
- `agency`, for each agency where the person is an admin and the project belongs to one of its clients or its own
  workspaces.

The guide tells the agent to ask the person which one, never to pick.

**`target: community`** returns the package (`template.yaml` and its files) and stores nothing in Flow, as
`export_template` does today. The agent then follows the guide: turn project-specific values into
`{{inputs.*}}`, run the repository's validator, open the pull request. Aixle Builder has no access to the person's
GitHub, so in the Builder this target stops at the package; the person or their own agent opens the pull request.

**`target: company` or `agency`** works in two calls:

1. **Without `confirm`, it previews and publishes nothing.** The preview returns:
   - what goes into the package: agents, skills, tools, MCP servers, variables with their values, secrets by name,
     triggers (installed switched off), and files with their sizes;
   - the sentence the person must see: "Everyone in <company> will see this template and can install it, with the
     files listed below." An agency catalog says "the agency's staff" instead;
   - the exporter's refusals, each with what to fix;
   - a digest of the package.
2. **With `confirm` equal to the digest, it publishes.** A package that changed since the preview is refused, as the
   install page does with `confirmed_digest`.

The tool's description and the publish guide (below) tell the agent to show the person the preview before it
confirms.

Rules the tool applies:

- **Names.** The slug is made from the name and is unique within the catalog. A name taken by another source is
  refused: "A template with this name already exists in this catalog".
- **New versions.** With `template`, the resources default to the recorded `source_selection`, on
  `source_project_id`.
- **Rights.** The same rights as §2.

The `publish-template` guide (MCP prompt and skill resource) becomes the guide to this tool:

- asking for the target;
- the Community pull request, as today;
- the preview and confirmation for company and agency templates.

The prompt and the tool share a name. They live in different MCP namespaces (prompts and tools), and clients show the
prompt as a slash command. The Builder's reference files include the guide.

**Removing `export_template`.** Clients read the tool list when they connect, so a connected agent finds
`publish_template` on its own. A saved prompt or script that names `export_template` breaks. The `CHANGELOG.md` entry
says so, under **Changed**.

### 5.4 The other personal tools

- `search_template_catalog` gains `source` (`community` | `company` | `agency`, default all the person can see) and
  returns the owner of a company or agency template.
- `get_template` and `install_template` accept a company template's identifier
  (`company--<company slug>/<slug>`). The install-target rule of §4 applies. Agency templates are still installed in
  clients from the console.

### 5.5 Withdrawing

**Withdraw**, on the template's page, sets `revoked_at` and a reason. The template leaves the list and its install
page. Installs made earlier keep working: they were always independent copies. It is open to the publisher, admins
of the source project and company owners and admins. A publisher who has left the company is still shown by name.
An agency's templates are withdrawn from the console, by an agency admin, as today.

## 6. Installing

- **Company templates** (`/company/<slug>/templates`) lists the company's templates: name, kind, summary, version,
  publisher, last published. It has a search and a kind filter.
- **A template's page** shows the package contents from the preview, **Install**, **Withdraw** and **Publish new
  version**.
- **Install** opens the existing install page (`Templates/InstallPage`), with the project picker limited to the
  company's projects. It has the same plan, conflict choices (create, reuse, copy) and setup checklist as a Community
  template. Triggers arrive switched off, as in every template install.
- **The install record.** An install writes a `template_installs` row, as any template install does. Nothing uses
  that row to offer updates (§2).
- **Community templates** is today's Templates page renamed. It still lists only Community rows.
- `/company/<slug>/workflow_catalog` redirects to `/company/<slug>/templates`.

### 6.1 Agency templates of every kind

The console installs an agency template into each chosen client as a new project named after the template, whatever
its kind, as **Install** does today for whole projects. **Update** writes in place into the project the last install
went into. Installing a workflow or agent template into an existing project of a client is done inside the client,
like any template install, by a person who works there.

### 6.2 Boards in a template

Built with multiple boards per project ([multi-boards.md](./multi-boards.md)).

**The package.** `columns: [{key, name, purpose}]` lists every column of the project once, in the project's column
order, columns on no board included. `boards: [{name, key, columns: [<column key>]}]` lists the boards in creation
order; a board that holds no column is left out, with a note. While the project exports one board, the exporter
also writes the older one-board object `board: {name, columns}`. The schema (`config/templates/template.v1.json`)
takes `columns` and `boards` only together; the validator checks unique column keys and names, unique board keys
and names, `MAP`, that every board names columns of the package, that a repeated `board` says what `boards` says,
and that no column gets two column triggers. `Templates::Package#columns` and `#boards` read both forms: a package
with only `board` is one board, named as it was ("Default" when unnamed), keyed by `Boards::Key.derive` from that
name, else `DEF`. An installation older than this one refuses a package with `columns` and `boards` (its schema
takes no unknown key), so its catalog keeps the version it mirrored before.

**The plan** (`Templates::BoardPlanner`). Each template column maps to the project column of the same name
(`BoardColumn.named`), which becomes shared, or to `create`. Then, per template board:

| Project | What happens |
| --- | --- |
| New, or no board yet | Every template board is created with its name and key; nothing is asked. The first board goes in as the project's first board, the others through `Boards::Compose`. |
| Has boards | Each template board needs `action: new` (with `name` and `key`, defaulting to the template's) or `action: merge` with `target_board`, a project board key. Nothing is preselected. A taken name or key, `MAP` or a malformed key is refused with `Boards::Compose`'s words. |
| Update of an earlier install (agency **Update**) | Chosen for the caller: merge into the board of the same key, else the same name, else the only board when both have one; otherwise new. |
| Boards not writable | The board part is skipped, as before. |

A merge appends the template board's columns the target board lacks, created or shared, to its end in template
order, through `Boards::Compose#update!`. A new board goes through `Boards::Compose#create!` with source `template`,
so it records `board_created` and reaches product analytics with that source.

A column runs one workflow. When a template column trigger lands on a shared column that already runs another
workflow, the plan holds a workflow conflict, answered per column key: `project` keeps the column's workflow and
installs the template's on no column (its trigger and checklist item are left out); `template` replaces the
column's trigger with the template's, installed switched off. An update answers `project`.

The digest covers the column map and the workflow conflicts, not the answers, which are typed on the page and
checked again at install. An install with an open or refused choice raises `Installer::OpenChoices`, listing each
one. The install page asks per template board **New board** or **Merge into <board>**, with name and key fields
that check what the server checks, lists the shared columns, and asks which workflow each conflicting column keeps;
**Install** stays disabled until all is answered. `install_template` over MCP takes the same `boards` and
`workflow_choice` and, while any is open in a project with boards, returns the open choices as its error.

A whole-project template can go into an existing project too; before, it always made a new project. Adding a board
and the workflows that run on it to a project that already has boards is what the choices above are for.

## 7. What changes for people

| | Workflow Catalog | Company templates |
| --- | --- | --- |
| How one is made | **Publish to catalog**, one click | Ask Aixle Builder or your own agent; **Publish as template** starts the Builder |
| What is offered | The live workflow | The version last published |
| An edit to the source | Offered at once | Offered after **Publish new version** |
| A copy carries | Agents, tools, skills, MCP servers | The same, plus variables with values, secrets by name, triggers (off), and files |
| A name already in the target project | Renamed automatically | Chosen in the plan: create, reuse or copy |
| Source in a project hidden from the reader | Not listed | Listed |
| Source archived | Leaves the catalog | Stays |
| What can be shared | Workflows | Any resource of a project |

Publishing now needs a connected agent runtime: the Builder runs on the person's own login. A member who has none
connected is sent to connect one first.

## 8. Moving the published workflows

A migration enqueues `Templates::MoveWorkflowCatalogJob` once. Following the repository's pattern, the job is removed
one release later and the migration becomes a no-op that says what it enqueued.

For each active, non-draft workflow with `published_at` in a project scope, the job:

1. Exports it as a workflow template (§5.1, files included) into its company's catalog. It sets
   `published_by_id` = the workflow's `published_by_id`, the row's `created_at` = `published_at`,
   `source_project_id` = its project, and `source_selection` = `{ workflow_ids: [id] }`. The job calls the exporter
   directly. It does not go through the MCP tool, and nobody needs to confirm anything.
2. When the company already has a template of that name from another source, it names this one
   `<workflow name> (<project name>)`.
3. Skips a workflow that already has a template from the same source, so a re-run changes nothing.
4. When the exporter refuses, it writes a `company_template.not_moved` Inbox item to the publisher. The item names
   the workflow, links to it, gives the exporter's reasons, and offers **Publish as template** once they are fixed.
   If the publisher is no longer a member, the item goes to the company's owners and admins. Nothing else happens:
   the workflow is untouched and simply no longer offered.

After the job:

- **Earlier copies.** Copies made through **Copy to project** never recorded their source. They stay independent
  projects' workflows; nothing links them to the new templates.
- **Self-hosted installations.** They run the same migration on upgrade. `CHANGELOG.md` tells operators that
  published workflows become company templates and that refusals arrive in publishers' Inboxes.
- **Follow-up change, one release later.** It drops `workflows.published_at` and `published_by_id`, together with
  the job. This change already removes the publish/unpublish routes and actions, `Workflow.published*`,
  `WorkflowCatalogController`, its policy and its page.

## 9. Building it

- **Model and catalog.**
  - The migration for the three columns and the check constraint.
  - The §3.1 scopes and `visible_to`.
  - One publishing service for both owners, which the MCP tool and the migration job call.
  - `Agencies::TemplateCatalog` keeps installing into many clients and updating in place, which stay agency-only.
    Its `publish!` moves to the shared service.
- **Exporter and package.** §5.1: the new arguments, `RESOURCE_SECTIONS`, the derived kinds, and the
  Community validator's tests for them.
- **MCP.** `publish_template` in place of `export_template` (§5.3), the changes to the other tools (§5.4), the guide
  (`Tools::PersonalMCPGuides`). Each tool's description says what a company template is and that it stays in its
  company.
- **Web.**
  - `Web::Company::TemplatesController`: index, show, withdraw.
  - The **Publish as template** and **Publish new version** buttons, and `AixleBuilderController#start` taking
    `publish` / `new_version_of` (§5.2).
  - The install page's project picker, the sidebar's two items, the redirect.
  - The agency console without **Publish a project**.
- **Inbox.** The `company_template.not_moved` kind in `Notifications::Registry`.
- **Tests.**
  - Scope tests that `CatalogSync` leaves company rows alone.
  - The install-target refusal across companies.
  - Without `target`, the tool lists the person's targets and publishes nothing.
  - `target: community` returns the package and writes nothing.
  - Preview, then publish with a digest that matches and with one that changed.
  - Rights for publishing into each catalog, and for withdrawing.
  - A new version from a different source is refused.
  - Each new exporter argument, with an id from another project refused.
  - The Builder start writing the prompt from `publish` and ignoring any prompt text in the request.
  - The migration job: moved, renamed on collision, skipped on re-run, refused with an Inbox item.
- **Docs.**
  - `company-workspace.md`: Workflow Catalog becomes Company templates.
  - `templates.md`: Community templates, with a section on company templates and on making one.
  - `running-workflows.md` and `people-and-access.md`: who sees what.
  - `user-guide.md` / `docs/user-guide/index.md`.
  - `mcp.md` (mirror in `docs/user-guide/`): the new tool.
  - `partner-agencies.md` (mirror in `docs/user-guide/`): templates made through the MCP.
  - `changelog-product-areas.md` (mirror in `docs/product/`): the Workflow Catalog area renamed.
  - [agency-partners.md](./agency-partners.md) §6.5: where it now differs.
  - [project-visibility.md](./project-visibility.md): its Workflow Catalog row.
  - [entity-versioning.md](./entity-versioning.md): its mentions of `Workflow#publish!`.
  - A `CHANGELOG.md` entry under **Changed**.

## 10. Left out

- **Updating installs.** Templates neither update in place nor arrive as a draft (§2). An agency's in-place update
  stays agency-only.
- **A publish form in the app.** Templates are made through the MCP only (§5.2).
- **Leaving out what a chosen resource uses.** A template always brings its dependencies (§5.1).
- **Agency templates in clients' company templates.**
- **Several versions offered at once.** Only the current one can be installed.
