# Connecting Azure DevOps

Azure DevOps connects per Flow project: one connection names one Azure
organization and one or more Azure projects inside it. Agents then clone, push,
open and review pull requests, and read and write Azure Boards work items — in
those projects and nowhere else.

There are two deployments, and they differ in exactly one thing: **who owns the
Microsoft Entra application** Flow authenticates as.

| | Aixle SaaS | Self-hosted |
| --- | --- | --- |
| The Entra application | Already registered. Aixle owns it and holds its key | You register your own, once |
| Its credential | Aixle's, never shared | Yours: a certificate you generate |
| One step in **your** Entra directory | Approving Aixle when you sign in (or `az ad sp create` on the token path) | The same |
| Connecting inside Flow | Identical | Identical |

Everything below the application is the same on both. If you are on SaaS, skip
to [Connecting](#connecting-sign-in-with-microsoft).

---

## Self-hosted only: register the application first

Your operator does this once for the whole deployment, not per customer or per
project. The full runbook is
[operations/azure-devops-app-registration.md](../operations/azure-devops-app-registration.md);
the short version:

1. Register a **multi-tenant** application in Entra (Azure portal → App
   registrations → New registration → *Accounts in any organizational
   directory*). Single-tenant is a dead end — other directories cannot
   instantiate it at all.
2. Give it a **certificate**, not a client secret. Upload the `.crt`; keep the
   `.key`.
3. Configure Flow:

   ```bash
   AZURE_DEVOPS_CLIENT_ID=<application (client) id>
   AZURE_DEVOPS_PRIVATE_KEY="<the whole PEM, real newlines>"
   AZURE_DEVOPS_CERT_THUMBPRINT=<SHA-1 from the portal>
   AZURE_DEVOPS_CREDENTIAL_GENERATION=v1
   ```

4. For **Sign in with Microsoft**: under **Authentication**, add the web
   redirect URI `https://<your domain>/integrations/azure_devops/oauth/callback`,
   and under **API permissions** add **Azure DevOps → user_impersonation**
   (delegated).
5. Publish the client id to whoever will connect organizations with a token. It
   is not a secret; it is how they name the application in `az ad sp create`.

Why a certificate: the application is multi-tenant, so one leaked client secret
is every connected organization at once. With a certificate the private key
never leaves your deployment — Entra holds only the public half — and rotation
means adding a new certificate beside the old one rather than a cutover with a
window where nothing works.

The **Connect → Azure DevOps** entry does not appear until this is configured.
There is no separate feature flag: availability is derived from the credential.

---

## Connecting: sign in with Microsoft

**Project → Integrations → Connect → Azure DevOps**, and keep **I administer the
organization and can sign in with Microsoft**.

1. Type the organization name — the one in `https://dev.azure.com/<organization>`.
   Flow does not list organizations: what is not listed cannot be browsed by a
   project member, and a list would reveal which organizations the deployment
   can already reach.
2. Press **Sign in with Microsoft** and sign in with an account that
   administers the organization (a member of **Project Collection
   Administrators**). Microsoft signs you in to that organization's own
   directory, and the first time asks you to approve Aixle — that approval is
   what adds Aixle's application to your directory.
3. Back in Flow, pick one or more Azure projects.
4. Review **What agents may do** — see below — and press **Connect**.

In that one request Flow proves the organization is yours, adds its identity to
it with a **Basic** access level and Contributor rights on the projects you
picked, grants itself permission to manage its own Service Hooks, and confirms
it can actually read every project you selected before recording anything. If
the application is already in the organization (another company's connection,
or an earlier attempt), it is added to the projects you picked instead. Your
sign-in is held for a few minutes between the redirect and **Connect**, never
stored, and not what the connection runs on afterwards.

If your directory lets only administrators approve applications, Microsoft says
so: ask a Cloud Application Administrator to sign in, or use the token path.

Colleagues connecting further Flow projects against the same organization do
not sign in — they choose from the Azure projects this connection approved
(**Already connected for your company? Continue without signing in**).

## Or: an administrator personal access token

For a directory where you cannot approve applications yourself. Choose **I'll
prove it with an administrator personal access token** in the dialog.

### Let the application exist in your directory

Once per Entra directory, unless someone has already signed in with Microsoft
for it. A directory administrator runs:

```bash
az ad sp create --id <client id>
```

The connect dialog shows the exact command, with this deployment's own client
id already filled in — copy it from there. It is not printed in this guide on
purpose: the id differs between the hosted deployment and every self-hosted one,
and a literal here would send half its readers to create a service principal for
somebody else's application.

This grants nothing and consents to nothing. It makes the application
*nameable* in your directory — without it, connecting fails with
`The client application {appId} is missing a service principal in the tenant`.

### Create the token

Used once, in one request. It is never stored, never logged, and is not what the
connection runs on afterwards.

In Azure DevOps: **User settings → Personal access tokens → New Token**, scoped
to the organization you are connecting. Then **Show all scopes** — the three you
need are not in the short list:

| Scope | What it is spent on |
| --- | --- |
| **Member Entitlement Management** (read & write) | Proving you administer the organization, and adding Flow's identity to it |
| **Project and team** (read) | Listing the Azure projects to choose from |
| **Security** (manage) | One permission grant, so Flow can manage its own Service Hooks |

The person creating it must be an organization administrator — scopes are a
ceiling, not a grant. A token with all three from someone outside **Project
Collection Administrators** is still refused, and says so. Paste it, press
**Verify organization**, then pick projects and connect as above.

### Why prove anything at all

An application token proves that *the application* can reach an organization.
With one multi-tenant application serving many customers, that is legitimately
true for every one of them — so it proves nothing about whether **your** company
may bind **this** organization. Organization names are short and often public,
so knowing one proves nothing either.

A Microsoft sign-in or a token closes that gap: both can call an endpoint only an
organization administrator can call, and a sign-in also has to come from the
organization's own directory. What survives is the binding it justified, not the
credential.

## Or: your own Entra app (nothing of Aixle's in your directory)

For a directory whose policy forbids third-party apps, or an organization that will
not hand a vendor an administrator token. You register an app in **your** Entra
directory and tell it to trust Flow; Flow then signs in as your app. No client
secret, certificate or personal access token is created, stored or rotated, and
you can end Aixle's access at any moment by deleting the federated credential or
the app. Within minutes (Microsoft Entra took about ten in testing) Flow can no
longer sign in; a token it already holds stays valid until it expires, about an
hour, and cannot be recalled.

Microsoft Entra checks Flow's signature itself, by fetching Flow's public keys over
HTTPS, so the option is offered wherever Entra can reach the deployment: always on
Aixle SaaS, and on a self-hosted deployment with a public HTTPS address.

This does not remove the need for an Azure DevOps administrator: Azure DevOps lets
only a **Project Collection Administrator** add any identity to an organization,
once. It removes two other things: approving a third-party app in your directory,
and giving Aixle an administrator credential.

**1. Register the app in Entra.** App registrations → New registration, *Accounts
in this organizational directory only*, no redirect URI. If your directory has
*Register applications* turned off, someone with the Application Developer role does
this. The app needs no API permissions, no admin consent, no client secret and no
certificate: what it may do in Azure DevOps is granted inside Azure DevOps, in step 3.

**2. Trust Flow.** On the app: Certificates & secrets → Federated credentials →
Add credential → scenario **Other issuer**. Copy the three values from the connect
dialog (*Your own Entra app*) and give the credential any name:

| Field | Value |
| --- | --- |
| Issuer | `https://<your Flow address>/oidc/azure-devops`, for example `https://flow.aixle.com/oidc/azure-devops` on Aixle SaaS |
| Subject identifier | `aixle:company:<your company's id>`, shown in the dialog |
| Audience | `api://AzureADTokenExchange` (the default Entra offers) |

The subject names your company, not a project or an organization, so one credential
serves every Azure DevOps organization the app is in and every Flow project of your
company. Entra matches all three exactly, case included, and accepts a mistyped
value when it is saved, refusing only the sign-in later: copy them rather than type
them.

**3. Let the app into Azure DevOps.** In the dialog enter your organization and the
app's *Application (client) ID*, choose a permission set and press **Show setup
script**. A Project Collection Administrator reads it and runs it once after
`az login`, naming the projects agents work in:

```bash
./aixle-azure-devops.sh "Project A" "Project B"
```

Running it again later with more project names adds the app to those projects too;
**Edit connection** on the connection's row then adds them to the connection
([Changing the projects a connection covers](#changing-the-projects-a-connection-covers)).

It adds the app's service principal to the organization with a **Basic** access
level (a paid license in that organization) and grants one of two permission sets
in each project:

| | Contributors (default) | Only what Aixle needs |
| --- | --- | --- |
| Access | Basic, plus the project's **Contributors** group (the Azure DevOps security group, not the Azure RBAC role) | Basic only; the permissions below are granted to the app directly |
| Repos | what Contributors holds | Read, Contribute, Create branch, Contribute to pull requests |
| Boards | what Contributors holds | View and edit work items on the project's root area path |
| Pipelines | what Contributors holds | View builds |
| Service Hooks | View and edit subscriptions (optional) | View and edit subscriptions (optional) |

Service Hooks are needed only for instant CI gates and Boards triggers. The app is
**never** made a Project or Collection administrator and is never given bypass
policies, force push, policy editing, pipelines or releases, service connections,
any organization-level permission, or any Azure subscription or resource-group role.

**4. Verify and connect.** Press **Verify access**: Flow signs in as your app, lists
the projects it can see and, once you pick some, asks Azure what the app can
**actually** do in each, not which group it belongs to. A missing Repos permission
stops the connection and is named; Boards, Pipelines and Service Hooks are reported
but do not block, because they only matter to a project that uses them. Re-running
**Test connection** later repeats that check, so a permission an administrator removes
shows up as a warning on the connection instead of as a failed tool call.

Operations run as your app's identity. Pushing a branch can start your pipelines:
your branch policies and environment approvals apply to Flow exactly as they do to
any developer.

If you recreate the app, connect again with the new client ID; the same organization
moves to the new app once it has been verified, and only the projects it can reach
stay approved.

**Already connected through Aixle's app?** Connect the organization with *Your own
Entra app*. The dialog says that it moves the organization: once your app passes the
same checks, every Flow connection on that organization runs as your app, and
projects your app cannot reach are no longer approved. Then remove Aixle's
application from the organization (Organization settings → Users) and from your
directory (Enterprise applications). There is no way back to Aixle's app for that
organization from inside Flow.

## Capabilities

The checkboxes are Flow's own operation profile, not Azure's permissions.
Unticking one stops the request being sent at all; Azure independently decides
whether the identity may perform the ones that are sent.

All of them are on by default, including **Complete pull requests**. Merging is
part of the delivery cycle an agent is here to run, and Azure's branch policies
are what actually decide whether a merge may happen — Flow never asks to bypass
one, and refuses to complete a pull request whose source branch moved after the
agent read it.

Pushing has no checkbox of its own. Git pushes with the same token it clones
with, so **Clone and push repositories** covers both, and what the identity may
push is decided by its Azure permissions — **Contribute** and **Create branch**,
which the project's Contributors group holds.

## Pull request tools

Pull requests are reached with the same `pull_request_*` tools as on GitHub,
GitLab and Bitbucket, the **Pull requests** group in the tool picker, so a
workflow written for one host runs on the others. On Azure DevOps a review is the
connection's vote (approve, reset, or waiting for the author), a comment is
addressed as `<thread>/<comment>` so a reply lands in its thread, and a merge's
checks are the pull request's branch policies. A pull request cannot be made as a
person here: the tools' `user_id` is refused, and the connection acts.

What the pull request tools have no word for stays in the **Azure DevOps** group:
reviewers (list and add), the branch policies in detail, resolving a thread,
linking a pull request to a work item, and the two build tools. Attach either
group to a workflow or a step: neither the connection nor an attached repository
grants them. Both still refuse a repository that is not attached to the session.

The connection itself is not in a workflow's **Integrations** list: a session
reaches it through its repositories, so the build tools see the connections of
the Azure repositories attached to the session.

## Azure Boards

Each Azure project a connection covers becomes a **tracker** on the project's
**Trackers** page as soon as the connection is made; the first one is the
project's primary tracker. Agents read and write work items through the task
tracker tools — the same tools every tracker uses — once those tools are
attached to a workflow or a step, and only in the Azure projects the connection
covers. A tracker can be made read-only, or detached, without touching the
connection.

A workflow can also start from Boards itself: a work item is created, moves to
a column, is assigned, or gets a comment. **Connect a board column** on the
Trackers page sets up the common case — add one column such as "Ready for AI"
to the board, and moving a work item there starts the workflow on a board task
linked to it. The `workitem.*` Service Hooks this needs are created the first
time such a trigger is enabled, through the same permission CI gates use, and
**Test connection** checks and repairs them like the CI ones.

## What a connection covers and may do

A connection's row on the Integrations page lists every Azure project it
covers, whose identity it acts as — the application (**service principal**) or
the person whose token it holds (**token**) — and what agents may do through it.
**Edit connection** on the row says what Azure granted. For Aixle's application
that is a **Basic** access level in the organization and **Contributor**
membership in each approved project, with who approved them and when. Your own
Entra app has whatever the setup script granted it, which Flow did not do and
does not record, so the dialog names the app and leaves its permissions to
**Test connection**, which checks them in each project. For a token, its owner's
own permissions apply, since Flow cannot read a token's scopes. Under each
project the dialog says whether that project's Service Hooks are in place.

An Azure repository is named after itself and its project, `api (Customer
Platform)`, in pickers, triggers, sessions and tool output. The organization is
on the connection's row.

## Changing the projects a connection covers

**Edit connection** on the connection's row lists the projects the connection
can reach, with the ones it covers ticked. Tick or untick projects, adjust
**What agents may do**, and save: the connection stays, with its repositories,
triggers and trackers.

- **Adding** a project the organization already approved needs nothing more.
- **Adding** one it has not approved, on **Aixle's application**, needs an
  administrator again, for the same reason the first one did: the approved set
  belongs to the **organization binding**, which is the company's boundary, and
  widening it is the same act as establishing it. Press **Approve more
  projects**, then **Sign in with Microsoft** or paste an administrator personal
  access token. Every project the administrator can see is listed, the ones not
  yet approved marked **Needs approval**, and the ones you tick are approved
  when you save.
- **Adding** one on **your own Entra app** needs no administrator in Flow:
  **Approve more projects** shows the setup script, your Azure DevOps
  administrator runs it again naming the new projects, and **List your app's
  projects** lists what the app can now see. The ones you tick are approved when
  you save, once Flow has checked the app's permissions in them, as when
  connecting.
- Either way, Flow checks that the connection can read each added project
  before anything changes, gives it a tracker on the **Trackers** page, and
  creates its Service Hooks. A project added back keeps the tracker it had,
  detached: **Attach again** there.
- **Removing** a project is refused while repositories of the connection are in
  it or an enabled Boards trigger listens to it; the message names them and the
  workflows that use them. Remove those first. Removing a project deletes its
  Service Hooks in Azure and detaches its tracker. What the organization approved
  stays approved, for other connections and for adding it back.
- A project the connection can no longer read is marked **Not reachable**, and
  can still be removed.
- A connection on a **personal access token** has no approved set: it offers
  every project the token can read, and adding one only checks that the token
  reads it.

## What the connection runs as

Operations act as the **application's identity**, not as the person who
connected it. Pull requests and comments are authored by it, and an employee
leaving does not revoke it.

Repositories authenticate through a credential helper that fetches a short-lived
token per git operation, so nothing is written into the checkout or the remote
URL. Ordinary `git fetch` and `git push` work with no extra step.

## Service Hooks

Flow subscribes to build and pull-request events so a CI gate on a board card
closes the moment a build finishes rather than on the next reconciliation sweep;
once a Boards trigger waits for them, to the `workitem.*` events that start it;
and once a [pull request trigger](/docs/triggers-and-gates#pull-request-events)
waits for them, to pull request comments. Votes come with the pull-request
events Flow already receives; Azure does not say in them whose vote changed, so
Flow reads it from the vote's entry in the pull request's history.

They are provisioned automatically, using the permission granted in step 3, and
owned by the application — not by the administrator who connected, so their
leaving does not stop the events. If they cannot be created, the connection
still works; gates just resolve on the five-minute recovery sweep instead, and
Boards triggers do not fire.

**Test connection** on the connection's row is the check and the repair. It
asks Azure for the state of every hook, recreates the ones that are missing,
were refused or were deleted in Azure, and says how it went: green when every
hook is in place, red with each hook that is still not delivering and why —
`permission_denied`, for example, or `probation` when Azure has throttled one
after failed deliveries.

Azure posts these inbound, so it needs a host it can reach. Flow uses the
deployment's own domain. Set `AZURE_DEVOPS_WEBHOOK_BASE_URL` only when that
domain is not reachable from Azure — a tunnel in development. A loopback or
private host provisions nothing at all, deliberately: Azure would accept such a
subscription, report it healthy, and fail every delivery in silence.

## Limits

- **Azure DevOps Services on `dev.azure.com`, Git repositories only.** Azure
  DevOps Server (on-premises), TFVC, Artifacts, Test Plans and Wiki management
  are out of scope.
- An organization backed by a **personal Microsoft account**, with no Entra
  directory behind it, cannot use a service principal at all. Those need the
  optional personal-access-token mode, which acts as the token's owner and
  carries that person's permissions.
- Submodules and Git LFS are untested.
- **Your own Entra app** needs a directory where you may register an app and an
  Azure DevOps administrator who adds it once. An organization backed by a personal
  Microsoft account cannot register one at all. A self-hosted deployment offers it
  only with a public HTTPS address Entra can reach.

## When something goes wrong

| Symptom | Cause | Fix |
| --- | --- | --- |
| `missing a service principal in the tenant` | Token path without the directory step, or it ran in the wrong directory | Sign in with Microsoft instead, or `az ad sp create --id <client id>` in *that* directory |
| *"not valid for organization"* | Wrong, expired, or foreign token. Azure answers a bad token with a redirect to a sign-in page rather than a 401 | A fresh token in that organization |
| *"cannot administer"* | A real token from someone who is not an organization administrator | A token from someone who can add users to it |
| *"cannot list its projects"* | The token has no project scope | Add **Project and team (read)** — it is behind *Show all scopes* |
| *"The Git repository … does not exist or you do not have permissions"* | Almost always a **Stakeholder** license, not a missing repository | Raise the identity to Basic |
| *"Azure did not give the application access to … of the chosen projects"* | Azure refused to add the application to a project you picked, and the message carries its reason — most often that your account cannot manage that project's members | Someone who administers the project adds the application to its **Contributors** group (Project settings → Permissions → Contributors), then connects again |
| *"cannot read the chosen projects yet"* | Azure accepted the application, and that is not always instant | Connect again in a minute; if it persists, add the application to the project's **Contributors** group as above. No project is approved until the application can actually read it |
| *"Microsoft Entra did not accept Flow's identity for this app"* (`AADSTS700213`) | No federated credential on your app matches the subject Flow sends. A mistyped subject is accepted when saved and refused only here | Copy the subject from the dialog again; it is case-sensitive |
| The same message with `AADSTS70025` | Your app has no federated credential: it was deleted, or never added | Add it again with the issuer, subject and audience the dialog shows |
| *Azure DevOps is rate limiting this connection, so no repositories could be listed* or *Azure DevOps did not answer, so the list is incomplete* under the **Repository** picker, or *Azure DevOps … so no branches could be listed* under **Source branch** | Azure DevOps was throttling or not answering when the list was asked for, and Flow does not hold the page waiting on it. Repositories read before it failed are still offered | Open the picker again in a minute |
| The same message with another `AADSTS` code | Issuer, subject or audience differs from the dialog, or the client ID belongs to another directory | Compare all three, and the client ID, with the dialog |
| *"The app cannot see N of the chosen projects"* | The app is not in the organization or not in those projects | Run the setup script, naming those projects |
| *"The app is missing permissions it needs"* | A Repos permission is not granted | Run the setup script, or grant the named permissions in Azure DevOps |
| A connection on your own app turns red after working | The federated credential or the app was deleted, or the app was removed from the organization | Restore it, or connect again |
| *"… of the chosen Azure projects is not approved for … yet"* | Saving a project the organization has not approved, without an administrator's proof | **Approve more projects** in **Edit connection**: sign in with Microsoft or paste an administrator token; with your own Entra app, run the setup script for it and list your app's projects |
| *"… is still used by repository …"* | Removing a project that repositories or enabled Boards triggers of the connection still use | Remove the named repositories, or disable those triggers, then remove the project |
| CI gates always close about ten minutes late | Service Hooks were never provisioned | **Test connection**, which is the retry path |
| A Boards trigger never fires | Its `workitem.*` Service Hooks are missing, refused or on probation | **Test connection** recreates them, or names the ones Azure still refuses |
