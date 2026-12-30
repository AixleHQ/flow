# Project visibility

Built.

A project's owner decides who besides the project's members may open it. Before
this, every company admin and owner opened every project of the company, so a
person had no place to try things out of sight, and a project could not be kept
from the company's admins.

User-facing description: [Team & Access → Who sees a project](../../app/frontend/pages/Docs/data/pages/people-and-access.md).

## 1. Levels

`projects.visibility`, a string, `null: false`, default `company_admins`. Every
project that existed before keeps its behaviour, so the column needed no data
migration.

| Value | Opens the project besides its owner and members | UI label |
|---|---|---|
| `company_admins` | company admins and owners (`CompanyMembership#admin?`) | Company admins |
| `company_owners` | company owners only | Company owners |
| `private` | nobody; the project takes no members | Only me |

The levels nest: each shuts out everyone the one before it shut out, and more.
`company_owners` and `private` are the *hiding* levels (`Project::HIDING_VISIBILITIES`).

## 2. The rule, and where it lives

One rule, stated twice, kept in step:

- `Project.for_user(user)`: the SQL form. The company-role branch is split by
  visibility: administering roles reach `company_admins` projects, owners also
  reach `company_owners` ones.
- `Project#accessible_by?(user)` and `#accessible_user_ids`: the record form,
  through `Project#opened_by_role?(membership)`.

`WorkflowTriggers::RunAs.eligible_users` held a third copy (the people a team or
a trigger's run-as may name); it now asks the same question through
`RunAs.opening_roles`.

Two helpers serve the company-wide lists:

- `Project.hidden_from(user)`: projects at a hiding level that `user` cannot
  open. A `company_admins` project an employee is not on is **not** in it:
  company Sessions and a member's page keep listing those as they always did.
  With `user` nil, every project at a hiding level.
- `Project#name_for(user)` / `Project.names_for(projects, user)`: a project hidden
  from `user` is called `Private project · <owner name>`, never by its own name.
  `names_for` loads owners only for the hidden ones.

## 3. Setting and changing it

- **Create.** `Create New Project` (`Web::Company::ProjectsController#create`) and
  the personal MCP `create_project` take `visibility`. Getting started and
  template installs create projects at the default.
- **Change.** Project **Settings → Visibility**, or the MCP's
  `update_project_settings`. Only the project's owner changes it
  (`Projects::SettingsPolicy#change_visibility?`): an admin who could change it
  could also open a project hidden from them. A non-owner's request is refused
  with a message, not silently dropped.
- **No members in a private project.** `Project` refuses `private` while
  collaborators exist, and `ProjectCollaborator` refuses a row on a private
  project. Handing a private project to someone else does not keep the previous
  owner on as a collaborator.

### Tightening takes the project away

`ProjectVisibilityChange` runs after every committed visibility change and only
acts on people the new level shuts out, so opening a project up changes nothing:

- they leave the project's teams (`ProjectTeams::Management.prune!`);
- a trigger whose run-as is one of them runs as the project's owner, recorded in
  the run-as audit trail. Saved without run-as validation: an owner with no agent
  connected gets a failing run with that reason, rather than a run started as
  someone who can no longer see the project;
- their active workflow runs in the project are cancelled, and so are their
  sessions at work there.

## 4. The owner leaves

A private project has nobody to hand it to, so it is not handed over:

- `CompanyMembership#owned_projects_have_an_heir` and `#reassign_owned_projects`
  skip private projects; a member who owns only private projects leaves without
  an heir.
- `revoke_with_handover` refuses a private project in its map, whoever sends it:
  an admin removing a member must not be able to take their sandbox.
- After the revocation commits, `PrivateProjectShelf` switches the project's
  triggers off (one at a time, so schedules leave Temporal) and cancels its active
  runs. The member's sessions are already stopped by the revocation itself.
- `Project#owner_belongs_to_company` lets a persisted private project keep an
  owner without an active membership, as long as the owner does not change.
- The project is invisible to everyone while the owner is away (`for_user` wants
  an active membership). Invited back, the owner finds it as it was, triggers
  still off. Operators reach it through impersonation only while the owner is a
  member; otherwise through the console.
- **Permanent deletion** of the user deletes their private projects
  (`Users::PermanentDeletionService#destroy_private_projects!`); the other projects
  still go to the heir.
- Handover dialogs (`ProjectHandover`, Profile → leave company) leave private
  projects out.
- `ProjectMove::Mover` refuses to give a private project a new owner: it moves
  with its owner or not at all.

A `company_owners` project goes only to someone its visibility already lets in:

- on revocation it goes to the company's most senior other owner
  (`CompanyMembership.heir_for(owners_only: true)`), never to an admin who is
  not an owner;
- `revoke_with_handover` takes a chosen heir for `company_admins` projects only.
  Whoever removes a member cannot name who takes a hidden project, and the
  dialogs do not list one, so they name no project their reader may not see;
- while the company has no other owner, the project stays with the member who
  leaves and is shelved like a private one. A later owner of the company reaches
  it through their role and can take it over;
- permanent deletion of the user, an operator's action, still has to give the
  project an owner: another company owner when there is one, otherwise the
  admin heir.

## 5. Company-wide surfaces

What a person sees of a project hidden from them:

| Surface | Shows |
|---|---|
| Projects list, sidebar, attention feed, notifications, personal MCP, API | nothing (all go through `for_user` / `accessible_by?`) |
| Company **Sessions**, a member's page, session search | nothing: `company_sessions_scope` and `TerminalSession.visible_to` drop the rows, `TerminalSession#visible_to?` refuses one |
| **Company templates** ([company-templates.md](./company-templates.md)) | a template published from a hidden project is seen by the whole company, as its publisher chose; moving the old Workflow Catalog left hidden projects' workflows out |
| **Workers** | for whoever sets workers (company admins): a row named for the owner, editable, so a sandbox cannot take every worker; for others nothing, as before. A session of it that holds or waits for a worker reads "Another project" with the name of its person, to every member; a company admin may suspend it, seeing nothing else of it |
| Company **Members**, the Projects & teams column | nothing: `MemberProjects` lists only what `for_user` gives the reader |
| Company **Analytics**, a member's usage breakdown, company and project **Settings** reservations | the row, named for the owner |
| Company **Pages** list | a page shared with the company stays listed (sharing it was the owner's choice); its project is named for the owner |
| Invitations | the invite picker lists only projects the inviter reaches and no private one; `CompanyInvitation` joins no other, whatever ids are posted |
| Agency dashboards (`Usage::CompanyBreakdown`) | the row, named for the owner, since agency staff are never company owners |
| Partner handover (`Agencies::Handover`) | nothing: the list is the company admins' and leaves hidden projects out |

## 6. What is left as it is

- **Names stay unique per company.** Creating a project under a name a hidden
  project uses is refused as taken, which tells that the name exists. Making
  names unique per visibility would break the company-scoped slug in URLs.
- **People keep their own sessions.** Someone shut out of a project still reads
  the sessions they ran there before (Profile → Usage, the personal MCP's session
  tools): it is their own work.
- **Chat.** A trigger of a hidden project that listens in a company-wide Slack or
  Teams channel is listed by `/help` in that channel and fires from it: the owner
  connected it to the channel, which is a choice to be heard there.
- **Insights export** carries the project name to the company's Insights
  connection when someone on the project switches export on.
- **Operators** (`/admin`, platform dashboard viewers) see every project as before.
