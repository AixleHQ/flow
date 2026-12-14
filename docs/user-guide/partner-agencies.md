# Partner agencies

A **partner agency** brings workspaces to Flow and its people work inside them: it sets Flow up
for its clients, builds their workflows and helps them run. An agency is not a workspace. It
runs nothing and is billed for nothing; a workspace it brought is still the client's own,
billed to the client as any other.

Agencies exist only where we host Flow. The design, with the reasons behind each rule, is
[docs/design/agency-partners.md](../design/agency-partners.md).

---

## For the agency's people

### The agency console

The console is at `/agency/<slug>`, in the same shell as a workspace: the agency's round square
at the top of the workspace rail opens it, and so does its **<agency> console** item in the user
menu. Inside, the sidebar lists the sections below and **Needs attention**, which there covers
the agency's clients only. Someone on an agency's staff who belongs to no workspace yet lands
there after signing in.

| Section | What it holds |
| --- | --- |
| **Dashboard** | The admin dashboard, over the agency's clients only and for the days each was the agency's client: worker hours, busy hours, peak workers, queue wait and session outcomes per client and period, and the model cost of the sessions the agency's own people ran there |
| **Clients** | The workspaces the agency works with, the proposals and requests it sent and where each stands. A client's page shows who of the agency works there, with which role, and the hand-over list |
| **Staff** | The agency's people: their role in the agency, which clients they work in, and their role there |
| **Templates** | The agency's own templates: only its people see them, and an agency admin installs or updates them in clients |

The console never shows a client's workflows, sessions, files or secrets. You reach those inside
the client, where you are a member.

### Who works in which client

An agency **admin** decides, for each person on the staff:

- **which clients**: a list, or **all clients**, which includes every client attached later;
- **the role in them**: Viewer, Employee or Admin, the same in all of them. Never Owner: a
  client's owners are always its own people.

The person is in each of those clients at once, with that role: no invitation, no onboarding.
They leave every client the moment they leave the agency, and one client the moment the agency
releases it. A person who is already a member of a client keeps their own membership there.

Inside a client they work as any member with that role does. What sets them apart is their
agent logins: one set, the agency's, serves every client (see [Agency agent logins](#agency-agent-logins)).
The rest keeps the client in charge of its own account. Whatever their role, the agency's people
never:

- change the client's billing or its number of workers;
- invite, change or remove the client's own people;
- change how the client signs in: sign-in methods, SSO connections, directory sync, domain
  verification;
- answer a request from another agency.

### Bringing a workspace

An agency admin brings a client from **Clients**:

- **Propose a new workspace**: the client's address and the workspace's name. The client gets a
  link and creates the workspace themselves, accepting the Terms for their company; it starts as
  the agency's client, on the usual trial. The link works for 14 days.
- **Ask an existing workspace**: the address of one of its admins. Its admins get the request in
  their Inbox and on **Settings → Partner**. The answer on the console is the same whoever the
  address belongs to.

A workspace already paying us joins the agency once we approve it. A workspace leaves an agency
when the agency releases it from the client's page, or when we end it: a client that wants out
writes to us.

### Agency agent logins

What you run in a client runs on **your agency agent logins**, connected once and used in every
client. They are there to set up and test; the client's real work is meant to run as the
client's own people.

Connect one under **Profile → Agent Runtimes** inside any of your clients: the login you make
there is kept for the agency and serves every client. The arrows there order them; a step that
pins no runtime starts on the first one that can run. A login's usage limit is shared by every
client you test in.

The cost of each session shows in the client's analytics and on the agency's dashboard.

### Handing over

A trigger you set up runs as you, as any member's does. Before you leave a client, point it at
one of the client's people. The client's page in the console, and **Settings → Partner** in the
client, list the triggers that still run as the agency's people and the client's people who have
no agent connected.

### Templates for your clients

An agency admin publishes a template that only the agency's people see from a project in a
client or in the agency's own workspaces: **Publish as template**, or their own agent's
`publish_template`, with the agency as the catalog. From **Templates** in the console they
install it in several clients at once; each install creates a project in that client, whatever
the template holds. The files the project's steps use go with it, so each client gets its
own copy. Publishing again makes a new version, and **Update** brings the clients on an older
one up to it: in the project the template was installed into, agents, skills, tools, workflows
and files of the same name take the new version and what it adds is created. What they held
before stays in their version history, so a change the client made there is one revert away.
The client's triggers, and a connector's version and sign-in, stay as they are.

---

## For the client's admins

**Settings → Partner** shows the agency that works in your workspace: since when, its people
here with their role and when they last ran something, the hand-over list, and the agencies that
worked here before. A pending request from an agency is answered there with **Accept** or
**Decline**.

The agency's people are listed in **Members**, marked as the partner's. You cannot remove them
or change their role: who works for the agency, and as what, is between the agency and us. To
have someone removed, or to end the partnership, write to us.

---

## Across many workspaces

These help anyone in many workspaces, an agency's people first.

- **Needs attention** (`/attention`): across every workspace you are in, the runs that failed in
  the last 7 days, steps waiting for an answer, runs stopped by a provider quota, agent logins
  that need a new sign-in and, for a workspace's owners, a trial ending or a workspace stopped
  for billing. Each item opens where it happened.
- **The workspace switcher** lists the workspaces you pinned, then the ones you opened last,
  groups the workspaces you reach through an agency under the agency's name, and finds one as
  you type.
- **Profile → Notifications**: mute a whole workspace, and turn on a daily email of what reached
  your Inbox unread ([Inbox & notifications](notifications.md)).
- The personal MCP server ([MCP servers](mcp.md#personal-mcp-connect-your-own-agent)) has
  `list_agency_clients`, the clients of each agency you are on the staff of, and
  `list_attention`, the Needs attention list.
