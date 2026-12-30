# Agencies: partners who bring and run workspaces for their clients

**Status:** Built 2026-12-08 (#1049): phases 1–3 of §10, where we host (`Deployment.saas?`), with no feature flag (dropped 12-09). Phase 4 is
not built. Where the build departs from this proposal is in §13; the questions for legal are in §12.
**Audience:** Leadership deciding the partner program; engineers who will build it; operators who will run it.
**Related:** [tenant-usage-report.md](./tenant-usage-report.md) (the admin dashboard the agency's dashboard is cut
from), [../research/technical-aws-marketplace-saas-billing-2026-10-21.md](../research/technical-aws-marketplace-saas-billing-2026-10-21.md)
(how AWS bills a hosted workspace), [../product/self-serve-signup.md](../product/self-serve-signup.md) (how a workspace is
born and why a domain is claimed only by someone with an address at it),
[federated-identity.md](./federated-identity.md) (what a workspace accepts at sign-in).

This repository is public. The document carries the mechanism only: no partner names, no commission rates and no
customer data.

## 1. The request

Consultants outside the company are to sell Flow to their own clients, set it up for them and help them run it. In
return they receive a share of what those clients pay for workers. The clients keep paying us: by card through Stripe,
or through AWS Marketplace, where AWS keeps paying the seller of record as it does today. The share reaches the
partner from us, under a contract between the partner and us.

That makes a new thing in the product, the **agency**. It is not a workspace. A workspace (a `Company`) is a tenant
that runs workflows and is billed for workers. An agency is a business that sits **beside** some tenants: it brought
them and its people work inside them. An agency that also runs Flow for its own work has an ordinary workspace for
that, billed like anyone else's.

What Flow has to answer:

1. **Attribution.** Which workspace belongs to which agency, from when to when.
2. **Access.** What an agency's people can see and do, in the agency's own screens and inside its clients' workspaces —
   for an agency with fifty clients, not three.
3. **Reporting.** A dashboard of the agency's clients for the agency, and the channel split on ours.

**Money is not in Flow** (*decided* 2026-12-08). Rates, contracts, statements and payouts are handled offline; Flow
supplies the facts they are computed from (§7).

## 2. What exists today

| Need | What we have | Gap |
| --- | --- | --- |
| Usage per workspace | `company_capacity_usages` (the billing ledger) and `company_usage_hours` (worker hours, busy hours, peak, waits, outcomes per company per hour), shown on the `/admin` dashboard through `Usage::TenantReport`. | Nothing; the agency's dashboard is a cut of it. |
| Who pays | `companies.billing_provider` (`none`, `stripe`, `aws_marketplace`), `managed_by_aixle`, `billing_state`. | Nothing about who brought the workspace. |
| People | `CompanyMembership`: one row per user per company, role `owner` / `admin` / `employee` / `viewer`. Users are global; one person can be in many workspaces (switcher, one Inbox, personal MCP across them). | No group of people that acts across workspaces except operators. |
| Operators | `users.super_admin`, `/admin` only (Administrate), TOTP codes, `operator_actions` trail. | Operators are us. Nothing below them and above a workspace admin. |
| Making a workspace | Self-serve `/workspace/new` (the creator's own free domain, Terms accepted by the creator), AWS registration, `/admin` with `initial_admin_email`. | Nobody but the client or an operator can start one. |
| Agent credentials | Per user per company (`agent_credentials` unique on `user_id, company_id, agent_type`). | A consultant would connect one in every client. |

## 3. The deal

There are three ways to sell through partners:

| | A. Commission | B. Resale | C. AWS channel partner offer (CPPO) |
| --- | --- | --- | --- |
| Who the client pays | Us (Stripe or AWS) | The agency | AWS, under an offer the agency creates |
| Who pays the agency | Us, after we are paid | The client | AWS directly: the agency's markup |
| What changes in Flow's billing | Nothing | The agency becomes the payer for all its clients | A licence whose agreement came through a partner |

**A**, as asked. B and C can come later without undoing anything here. For C, AWS charges a higher listing fee, and
whether a metered SaaS listing like ours can be resold that way has to be confirmed with AWS.

## 4. Data model

### 4.1 Agency

`agencies`: `name`, `slug` (its own namespace, not a company slug), `state` (`active`, `suspended`, `terminated`),
`contact_email`, `notes`, `created_by_id` (the operator), timestamps.

An agency is created by an operator after the contract is signed. There is no "become a partner" form: a partner
program starts with a handful of contracts, not a signup funnel. `suspended` (*decided*) keeps the attachments, takes
no new clients and revokes every delegated membership (§6.2) at once; reactivating the agency puts them back, since
`Agencies::AccessSync` derives them from the agency's own records. `terminated` ends every attachment (§5.4) and every
delegated membership.

### 4.2 Agency staff

`agency_memberships`: `agency_id`, `user_id`, `role` (`admin` or `member`), `client_role` (`viewer`, `employee` or
`admin`), `all_clients` (boolean), `runtime_order`, `state` (`invited` → `active` → `revoked`), `invited_by_id`,
timestamps; unique on `(agency_id, user_id)`. `agency_client_assignments`: `agency_membership_id`, `company_id`.

- **An agency admin** manages staff, proposes and attaches workspaces, and decides for each person which clients they
  work in and with which role. **A member** sees the agency's dashboard and works in the clients they were given.
- **Which clients** (*decided*): a list chosen by the agency admin, or *all clients, including the ones the agency gets
  later* (`all_clients`), so an agency with fifty clients does not assign each new one to each consultant by hand. A
  new person starts with none.
- **Which role** (*decided*): `viewer`, `employee` or `admin` (`client_role`), set by the agency admin, one role for
  every client the person has (§6.2).

A user is the same global user everywhere: one person can be an agency's consultant, an employee of the agency's own
workspace and a member of their own company's workspace at once. Agency staff sign in at `/login` like anyone; they are
never operators and never reach `/admin`.

### 4.3 Attachment: a workspace belongs to an agency for a span of time

`agency_attachments`: `agency_id`, `company_id`, `starts_at`, `ends_at` (null while live), `source`
(`proposed_by_agency`, `requested_by_agency`, `operator`), `ended_reason`, `approved_by_id` (§5.3), timestamps.

- **At most one live attachment per workspace**: a unique index on `company_id` where `ends_at IS NULL`, and a new row
  never starting before the last one ended. Not a `companies.agency_id` column: a column answers "whose is it now" and
  loses "whose was it in March", which is what the offline commission is computed from (§7).
- **History is never rewritten.** A move to another agency ends one row and starts another at the same instant.
- **The agency's own workspaces** are never attached to it. Nothing in the data says which they are, so an operator
  records them on the agency.

## 5. How a workspace becomes an agency's

### 5.1 The agency proposes a new workspace

An agency admin fills a form in the agency console: the client's workspace name and the address of the client's first
admin. Nothing is created yet. The client admin receives a signed link — the self-serve signup's mechanism — and
opening it creates the workspace, its admin membership, the session limit and the attachment in one transaction, after
the client admin ticks the Terms for their company. Three reasons:

- **The domain.** A workspace claims its email domain uniquely, and self-serve signup refuses a domain the creator has
  no address at, because claiming it blocks the real owner. An agency creating `client.com` itself would be exactly
  that.
- **The Terms** bind the company through whoever ticks the box: the client, not its consultant.
- **A client admin from day one**, which revocation needs (§6.2).

The new workspace starts like any self-serve one (*decided*): the default trial on one worker, then a card or AWS.

### 5.2 The agency asks to be attached to an existing workspace

An agency admin names a workspace by one of its admins' addresses. The workspace's admins get a request (email and
Inbox) that says which agency asks and that its people will work in the workspace. Accepting attaches from that moment;
declining or ignoring it for 14 days drops it. The agency never learns whether an address it typed belongs to a
workspace admin: the answer is the same either way.

### 5.3 Operator approval where money is already flowing

A workspace already paying us when an agency asks for it is revenue we have without the agency. After the client
accepts, the request waits in an approval queue in `/admin`, and the attachment starts only when an operator approves
(*decided*: such workspaces may be attached, with approval).
A workspace on its trial, or proposed by the agency (§5.1), needs no approval. Nothing is retroactive: an attachment
starts when it starts.

### 5.4 Ending an attachment

- **The agency releases the client**, or **an operator ends it** (a dispute, the contract ending, the client asking
  us): the attachment ends at once, and so does every delegated membership in the workspace.
- **The agency is terminated**: every attachment ends.
- **The client moves to another agency**: through an operator, one row ends and the next starts.

The client does not end it from its own settings (*decided*): a client that wants out asks us, and an operator ends
the attachment. That keeps one rule — the client does not control the agency's access (§6.3).

## 6. Access

### 6.1 Two places

| Where | Who | What |
| --- | --- | --- |
| **Agency console**, `/agency/<slug>/…` in the main app | The agency's staff | The agency's dashboard (§8.1), staff and their clients, proposals and requests, the person's agency credentials. No workflow, session, file or secret of any client. |
| **Inside a client's workspace** | People the agency admin gave that client | What their role allows there — the same screens and rules as any member, less §6.4. |

The console is **not** in `/admin`, which is for operators only, behind TOTP. It is an Inertia area in the app's
theme.

### 6.2 Delegated memberships

Access inside a client is **an ordinary `CompanyMembership`**, with the role the agency admin gave the person and
marked as the agency's (`company_memberships.agency_id`, null for everyone else), `active` at once. Nobody creates
these rows by hand: `Agencies::AccessSync` keeps them in step with the agency — a client attached or released, a person
added, removed, given other clients or another role — so a consultant with *all clients* is in the fiftieth client the
moment it is attached, and out of all fifty the moment they leave the agency.

Rows rather than a rule computed per request: every check inside a workspace (policies, `Project#accessible_by?`,
member pickers, project teams, notifications, the switcher, the personal MCP's `list_companies`, credential choice)
already asks whether there is an active membership with a role. A second path would have to be added to each, and the
one forgotten is a data leak.

What the role means in a client, as the policies stand:

| Role | In the client |
| --- | --- |
| `viewer` | Reads the projects they are added to; starts nothing. |
| `employee` | Creates projects, which they own, and works in any project they own or are added to: workflows, agents, tools, integrations, triggers, runs. Does not see the client's other projects. |
| `admin` | Every project and the company's settings (runners, Cloud access, integrations, withdrawing company templates), less §6.4. |

What the marker changes:

- **No onboarding per client.** Onboarding is per membership today (`enforce_onboarding`); an agency row is created
  with it complete, its answers copied from the person's agency profile.
- **Revocation in bulk, and projects stay with the client.** Leaving the agency, losing a client, the attachment ending
  or the agency's termination revokes the rows. The existing revocation moves owned projects to the oldest other active
  admin; for an agency row it must be the client's own admin, never another consultant, or the projects would leave
  with the agency. §5.1 guarantees there is one.
- **A direct member keeps their direct row.** Giving a client to a person who is already a member of it is refused
  with that reason.

### 6.3 What the client controls

*Decided* 2026-12-08: **nothing about the agency's access.** The client sees the agency's people in Members, tagged
"via <agency>" with their role, and on **Settings → Partner**; it cannot remove them, change their role or switch the
agency's access off. Who works in the client, and as what, is between the agency and us.

The consequence to plan for: a consultant the client distrusts, or an account that may be compromised, stays until the
agency removes them or an operator does. **Operators can revoke any agency row** from `/admin`, and Settings → Partner
tells the client how to ask for it.

### 6.4 What the agency's people never get, whatever their role

- **Impersonation.** An operator tool only.
- **The client's billing and workers.** Opening Settings → Billing is refused, and its tab hidden. Adding a card,
  paying an invoice, cancelling, choosing AWS and changing the number of workers are refused for a membership with an
  `agency_id` (`SettingsPolicy#manage_capacity?` and the billing policies). The card and the subscription are
  the client's, and a partner paid on worker hours who can raise the worker limit is paid to raise it.
- **The client's own people and the way in.** Changing the role of, suspending or removing a member who is not the
  agency's, and the sign-in methods, identity providers, SCIM and domain verification. An agency admin who could do
  these could lock the client out of its own workspace.

### 6.5 Working across fifty clients

| Chore at fifty clients | Today | Here |
| --- | --- | --- |
| Being let in | An invitation per client | The agency admin gives a person clients, or all of them (§4.2) |
| Onboarding | Per company | None for agency rows (§6.2) |
| Signing in | Each client's accepted methods | One sign-in (below) |
| Credentials | One per runtime per client | Agency credentials, connected once (§6.6) |
| Finding a client | The company rail: one square per company | A searchable picker |
| Knowing what needs attention | Each client's runs and sessions, one by one | The Attention view (phase 3) |
| The same change in every client | Fifty hand edits | Templates installed or updated in many clients at once (phase 3) |

- **One sign-in** (*decided*: nothing special for now). Every workspace is created accepting every method the
  installation offers (`Auth::CompanyPolicySeeder`), so one sign-in with Google, Microsoft, a passkey or a password
  reaches every client, and so does the person's MCP token. A client that goes SSO-only meets the existing "nobody can
  be stranded" guard while the agency's people cannot use its SSO. *Later*, when a client needs it: the agency's own
  sign-in rules, which the client trusts for the agency's people instead of its own (a change to
  `Auth::PolicyResolver`), and the place to require a strong method from an account that opens fifty clients.
- **Finding a client.** The rail (`CompanyRail` in `AppSidebar.tsx`) is made for a person in two or three workspaces.
  Past a handful it becomes a searchable picker: pinned and recent first, the agency's clients grouped under the agency.
  Links into a client carry it in the path (`/company/<slug>/…`), so a link from the console opens the right workspace
  directly.
- **Attention across clients** (phase 3): failed runs, steps waiting for a person, sessions stopped by a provider quota,
  expired connections, a trial ending, a workspace blocked for billing — across every client the person is in, each
  linking into the client. It is a query over the person's own memberships, so it shows only what they could see
  there. The Inbox is already one per person; at fifty clients it needs a per-client mute and a digest.
- **The same change in fifty clients** (phase 3): an agency template catalog that only its clients see, and *install or
  update in these clients* from the console.
- **The MCP server** already spans every company a person is in; `list_agency_clients` and `list_attention` would make
  it agency-aware.

### 6.6 Agency credentials

*Decided* 2026-12-08: what an agency's person runs in a client runs on that person's **agency credentials**. They are
there to **set up and test**; the client's real work is meant to run as the client's own people.

- **Where they live.** `agent_credentials` gains `agency_id`: a row belongs to a company or to an agency, never both
  (`company_id` nullable, a check that exactly one is set), unique on `(user_id, agency_id, agent_type)`. The person
  connects them under *My agents* in the console with the same flows as in a workspace: an API key or a login. A login
  session carries the agency instead of a company (`terminal_sessions.agency_id`).
- **One row, referenced, never copied into each client.** A login's refresh token rotates: the copy that refreshed
  first would invalidate every other one.
- **One lookup.** About ten places pick a credential by `(user_id, company_id)`: `CompanyMembership#credentials_scope`,
  `Agents::RuntimeOrder`, `SessionService`, `SessionCompany`, `AgentCredentialsService`, `WorkflowTriggers::RunAs`,
  `ProjectTeams::Picker`, `ProjectMove::Preflight`, `CloudAuth::CredentialLookup` and the agent session strategy. They
  move to one scope that answers from the membership: the company's rows for a direct member, the agency's for an agency
  row. A place left behind finds nothing and the session does not start; it never reaches another company's credential.
- **The runtime order** comes from the agency membership, the same in every client.
- **Quota is shared.** One account serves every client's tests; when it hits its provider's limit, the person is paused
  everywhere at once and the runtime order falls back as today.
- **Cost stays with the client's sessions** (`terminal_sessions.company_id`), so it shows per client in the client's
  analytics and on the agency's dashboard. The model vendor bills the agency.
- **The client is told**, when it accepts the agency, that the agency's people run agents on the agency's model
  accounts.
- **Triggers behave as today** (*decided*: no separate behaviour). An off-board trigger runs as whoever created it
  (`WorkflowTriggers::RunAs`), a column run as the person the card puts on it, so what a consultant sets up runs as the
  consultant until they point it at the client's people. Handing over is the consultant's job. A **hand-over list** on
  the console's client page and on Settings → Partner, display only, shows what still runs as the agency's people and
  which of the client's people have no agent connected — what stops starting the day the consultant leaves.
- **Tests take the client's workers**, like any session: on a trial, its one worker.

## 7. Money, outside Flow

*Decided* 2026-12-08: contracts, rates, statements and payouts are handled offline. Flow keeps no terms and computes no
commission. What it supplies:

- **Who brought whom, when**: the attachments of §4.3 with their dates, on each agency's and each company's page in
  `/admin`.
- **Usage per client per day**: the dashboard (§8), filtered by agency.
- **What was paid** stays where it is: Stripe for card payers (one customer and one subscription per company), AWS's
  reports for Marketplace payers.

Notes for whoever computes the share, collected while designing this:

- Trials and managed workspaces (`managed_by_aixle`) pay nothing, so they earn nothing.
- Stripe bills whole packs of 60 worker-minutes, rounded down; a share from the ledger's exact minutes × the price
  will not match the invoice. Use invoice amounts.
- AWS deducts its listing fee before paying us, and pays only after its buyer has paid.
- A refund or chargeback after a share was paid needs a way back.
- An attachment can start or end in the middle of a billing period.
- A client that bought through the agency's own AWS channel partner offer has already paid the agency its markup.

## 8. Screens

### 8.1 Agency console

- **Dashboard** (*decided*: like ours, only the agency's clients): `/admin`'s dashboard — tiles, the companies table,
  periods and comparison, a company's breakdown — over the companies attached to the agency, for the time they were
  attached. The days between two attachments are left out, and a client's breakdown for a range with none of its days
  is refused with `invalid_date_range`. Account status (trial, paying, blocked) stays; what is ours alone (managed, the
  billing class reasons, the platform-wide tiles) goes. The model cost of the agency's own sessions per client is added
  (§6.6). Built from
  `Usage::TenantReport`'s day rows and the dashboard's React island (`app/frontend/shared/components/TenantDashboard/`), which has
  no Mantine and no Administrate dependency, scoped to the agency.
- **Clients**: proposals and requests and their state (§5.1, §5.2); each client opens in one click; the client page
  with who of the agency works there, in which role, and the hand-over list (§6.6).
- **Staff** (agency admins): invite, agency role, which clients (chosen, or all including future ones), the role in
  them.
- **My agents**: dropped in the build: the person's agency credentials are connected, ordered and removed on their
  profile inside any client (§13).

Entry: an "Agency" item in the user menu for anyone with an active agency membership. A member with no workspace of
their own lands in the console instead of the "No workspace to open yet" screen.

### 8.2 Inside a client's workspace

- **Settings → Partner** (admins), read-only: the agency, since when, its people here with their role and last
  activity, that they test on the agency's model accounts, the hand-over list, and how to ask us to remove someone.
  A pending request with accept or decline (§5.2).
- **Members**: agency rows tagged "via <agency>" with their role; not editable, not removable.
- **Billing**: unchanged.

### 8.3 Operators (`/admin`)

- **Agencies**: create, edit, suspend, terminate; staff; the agency's own workspaces.
- **Attachments**: per agency and on the company page; attach, move, end with a reason; the approval queue (§5.3).
- **Agency rows**: revoke any one of them (§6.3).
- **Dashboard**: a **Channel** column (Direct or the agency's name) and filter beside the account columns, and the
  tiles split by channel.

### 8.4 Email and Inbox

Client admins: a request to attach; an attachment started or ended; the agency's people added or removed, one message
per change. Agency staff: invitation to the agency; a client given to them; a proposal confirmed or expired.

## 9. Pitfalls

1. **Domain squatting** by an agency creating a workspace on the client's domain. §5.1: the client confirms with an
   address at the domain.
2. **The Terms accepted by the wrong party.** §5.1: the client's admin ticks them.
3. **A workspace with no admin of its own**, or projects leaving with the agency. §5.1, §6.2.
4. **Commission on customers we already had.** §5.3: operator approval; nothing retroactive.
5. **A partner paid on worker hours who can raise the worker limit.** §6.4.
6. **An agency admin locking the client out.** §6.4.
7. **A consultant the client cannot remove.** §6.3: operators can, and the client is told how to ask.
8. **An attachment that disappears from history.** §4.3: time ranges, not a column.
9. **A second authorization path**, forgotten in one policy. §6.2: ordinary membership rows.
10. **Fifty invitations, onboardings, credentials, rail squares and Inbox streams.** §6.5, §6.6.
11. **A credential copied per client** breaking at the first token refresh. §6.6: one row, referenced.
12. **One account opening every client** with a password alone. Not covered in the first version (§6.5).
13. **A client's real work running as a consultant** until it stops the day they leave. Accepted: the consultant
    switches run-as at hand-over; the hand-over list shows what is left (§6.6).
14. **Trial farming**: an agency proposing workspaces to run free trials for its own work. The Channel filter shows it;
    a cap on an agency's workspaces on trial if it happens.
15. **Self-hosted and AWS container installations** meter nothing for us. The program is hosted-only
    (`Deployment.saas?`). Proposed behind a feature flag; built without one (§13).

## 10. Phases

**Phase 1 — pilot, run by operators.** `agencies`, `agency_memberships` (staff recorded, no console yet),
`agency_attachments`, the `/admin` screens of §8.3 and the Channel column. Consultants get into clients by ordinary
invitations from the clients' admins, as external members do today. Enough to sign the first agencies and give finance
the dates.

**Phase 2 — the agency console and access at scale.** The agency's dashboard (§8.1), proposals and requests (§5.1,
§5.2), staff with clients and role and the memberships `Agencies::AccessSync` keeps (§4.2, §6.2), no onboarding for
agency rows, the refusals of §6.4, agency credentials and the one credential lookup with the hand-over list (§6.6),
Settings → Partner, the searchable picker, notifications. Phase 1's invited consultants are converted to agency rows
by an operator.

**Phase 3 — working across clients.** The Attention view and its MCP tools, per-client mute and the Inbox digest, the
agency template catalog with install and update in many clients.

**Phase 4 — as the program asks.** The agency's own sign-in rules, referral links at signup, AWS channel partner offers,
resale, white label.

## 11. Decisions

All taken on 2026-12-08.

| Question | Decision |
| --- | --- |
| The deal | Commission (§3, A). Rates, statements and payouts outside Flow (§7). |
| Which clients a person works in | Chosen by the agency admin: a list, or all including future ones (§4.2). |
| Their role in those clients | `viewer`, `employee` or `admin`, set by the agency admin, one for all their clients (§4.2, §6.2). |
| What the client controls | Nothing about the agency's access; it sees it. Operators can revoke any agency row (§6.3). |
| A client that wants out | Asks us; an operator ends the attachment (§5.4). |
| Workspaces already paying us | May be attached, after an operator approves (§5.3). |
| Trial of an agency-proposed workspace | The default trial, as for everyone (§5.1). |
| Suspending an agency | Its people lose access to every client at once; reactivating restores it (§4.1). |
| Sign-in | Nothing special in the first version; the agency's own rules later (§6.5). |
| Model accounts | Agency credentials, for setting up and testing (§6.6). |
| Triggers set up by a consultant | No separate behaviour; the consultant hands them over (§6.6). |
| Agency dashboard | Like the admin dashboard, over the agency's clients only (§8.1). |
| Partner branding | Later, with white label (§10, phase 4). |

## 12. For legal to assess

Listed so they are not lost; this document takes no position on them.

- The partner agreement, and how the agency accepts it in the product.
- Showing a client's usage and billing status to its agency, and on what consent.
- The agency's role towards client data its people reach inside a workspace, and a client that cannot remove a
  partner's people from its own workspace (§6.3).
- Agency-proposed workspaces: the client's admin accepting the Terms after the agency set the workspace up.
- Agency credentials (§6.6): a client's code and data reaching a model vendor under the agency's account, and whether
  a vendor's terms allow a subscription login (rather than an API key) to serve many clients' work.
- Paying a commission on revenue collected through AWS Marketplace outside AWS's own channel programs.

## 13. As built

Built on 2026-12-08 in #1049, phases 1 to 3 together. The user-facing description is
[../user-guide/partner-agencies.md](../user-guide/partner-agencies.md). Where the build departs from the sections above:

- **No feature flag** (§9 item 15, dropped 12-09). `Agencies.enabled?` is `Deployment.saas?` alone: the program is on
  wherever we host, and nowhere else. The browser gets the same answer as `settings.agencies`.
- **Agency logins are made inside a client, not in the console** (§6.6). There is no `terminal_sessions.agency_id`: a
  login session already runs in a company, and the credential's owner is taken from the person's membership there
  (`AgentCredential.owner_for`), so a login made from the person's profile inside any client is stored for the agency.
  The console has no page for them (dropped 12-09): connecting, ordering and removing are all on that profile, and
  `/agency/<slug>/agents/connect` only sends the person there, in their first client — Needs attention links a
  broken agency login to it. An API key is added the same way.
- **An agency credential is usable only while the person's row in that client is active.** A revoked agency row keeps
  its `agency_id`, so `AgentCredential.usable_by` and `usable_in` check the row's state; a direct member's credentials
  are picked as before.
- **The client's own people are the client's admins' alone, inviting included** (§6.4). An agency admin inside a
  client cannot invite anyone there either: `MembersPolicy#create?` asks for an admin who is not the agency's.
- **Answering another agency's request** is refused to an agency's people, whatever their role (§5.2).
- **No conversion of phase 1's invited consultants** (§10). The phases shipped together. A person given a client they
  are already a direct member of keeps the direct row; when that row is revoked, the agency's access takes its place
  (`CompanyMembership#restore_agency_access`).
- **A person on an agency's staff with no workspace signs in to the console** (§8.1), by password, a redirect provider
  or a magic link, instead of being refused for having no workspace.
- **An unanswered request names no workspace on the console** (§5.2). Asking an address that administers no
  workspace still stores a request, with no company, that reaches nobody and expires; the console lists each address
  once until a client admin answers, and withdrawing it withdraws it from every workspace it reached. Otherwise the
  list would tell the agency who administers what.
- **Needs attention lists no steps waiting for a person** (§6.5). The item read the step state
  `waiting_input`, which nothing ever set, so it never showed; it was removed with that state.
- **Templates** (§6.5). An agency template is a `catalog_templates` row with `agency_id`, seen by the agency's staff
  only (not by the clients' own people, who never install one themselves), under the namespace `agency--<slug>`; the
  package inside carries `agency-<slug>`, since the package schema forbids `--`. Publishing again bumps the version.
  An agency admin publishes over the MCP only, with `publish_template` and the agency as its target, from a project
  in a client or in the agency's own workspaces; the console has no publish form
  ([company-templates.md](./company-templates.md) §5). Publishing exports with `include_assets`: the project assets its steps use go into the package and each client
  gets its own copy (decided 12-09: an agency template is meant to be shared across its clients). **Update** writes
  every changed row through `Versions.save!` and a file as a new `AssetVersion`, so what the client had is in its
  version history and revertible; there is no preview of the changes before it.
  Installing creates a project in each client that has none; in a client on an older version it updates the project
  the last install went into (`Templates::Installer` with `replace: true`): agents, skills, tools, custom MCP servers
  and assets of the same name take the new content as a new version of each, a workflow of the same name gets the
  new steps through the builder's whole-workflow Save (a step whose name is unchanged keeps its row), and what is new
  is created. The client's triggers, a workflow's repositories, and a connector's version and sign-in are left as
  they are. Publishing, withdrawing, installing and updating are the agency admins'; the rest of the staff see the
  catalog.
- **The console is in the app's shell** (§8.1). The agency is a round square at the top of the workspace rail, shown
  to anyone on its staff even in a single workspace, and on the console the sidebar holds its sections and **Needs
  attention** in place of a workspace's; a workspace's trial banner is not shown there. The user-menu item stays.
  The console's **Needs attention** (`/agency/<slug>/attention`) is the §6.5 feed over the agency's clients only, so
  its people stay in the console; `/attention` still covers every workspace. Neither lists a client's billing to the
  agency's people (§6.4).
- **The agency's own sessions** (§8.1) are those its people ran in a client while their row there carried the
  agency's id (a revoked row keeps it), summed per client per day of the attachment from `usage_statistics`. The
  dashboard is the admin's React island moved to
  `app/frontend/shared/components/TenantDashboard/` and rendered in the console without the account type, billing
  method and channel columns or their notes.
- **Pinned and recent workspaces** (§6.5) are two columns on the person's own row, `company_memberships.pinned_at`
  and `last_opened_at`, the latter written at most every ten minutes when the workspace is opened.
- **A client that wants out** (§5.4) finds our support address on **Settings → Partner**.
- **Notifications** (§8.4) are four Inbox kinds for a client's own admins (`agency.request_received`,
  `agency.attachment_started`, `agency.attachment_ended`, `agency.people_changed`) and five emails (`AgencyMailer`:
  the staff invitation, clients given, a proposal, a request to a client's admins, the answer to the agency admin who
  asked). A proposal or request that expires after 14 days is dropped by an hourly Temporal schedule and nobody is
  mailed.
- **Mute and digest** (§6.5): a per-person, per-workspace mute (`notification_company_mutes`) and a daily digest email
  (`users.inbox_digest`), sent at 07:00 UTC by a Temporal schedule.

