# Cloud access: Google Cloud

The Google Cloud tab of [Cloud access (OIDC)](/docs/cloud-access) lets a workflow step call
Google APIs as a service account of yours without a key. Flow acts as an OpenID Connect
identity provider that a Workload Identity pool in your Google Cloud project trusts. When a
step needs Google, Flow exchanges its own signed token for the service account's access
token and hands the step that token, which lasts at most an hour. No key file exists in
Flow, in the step's container or in your project.

Cloud access connects per project, from the project's **Integrations** page. Its own page
covers what every cloud shares: the project's one issuer, the dialog, the **Cloud roles**
picker, Disconnect and Remove.

This page explains which kind of Google account a step should act as, walks through one
setup end to end, then covers what a step sees, the subjects a binding can name,
troubleshooting and limits.

---

## Which kind of role

A role is a Google account a step acts as. In Cloud access that is always a **service
account**, reached through Workload Identity Federation. A person's own mail, calendar and
meetings are not reached through a role: each person connects their own Google account
through the [Google Workspace](/docs/google-workspace) integration, and agents use it in that person's own
tasks.

| Task | Role | Why |
|---|---|---|
| BigQuery, Cloud Storage, Logging, any Google Cloud API | service account | IAM grants exactly what it may do, and no secret is stored anywhere |
| Read and edit Docs, Sheets and files shared with it; create files in a Shared drive | service account | It reaches what was shared with it and nothing else |
| Read a calendar shared with it; keep events without guests on a calendar of its own that people subscribe to | service account | As above |
| Read a person's mail, calendar and meetings | the person's own account (Google Workspace) | A service account has no mailbox and cannot see a person's calendar or meetings |
| Label, archive or send a person's mail | the person's own account, with **Mail: organise and draft** (Google Workspace) | As above |
| Invitations to people, Meet links | the person's own account, with **Calendar: edit** (Google Workspace) | Google refuses attendees and conference links from a service account |
| Add events to a person's or a team's calendar | the person's own account, with **Calendar: edit** (Google Workspace), on calendars that person may edit | Sharing to a service account is external, and the domain's calendar policy may keep it read-only |
| Create files when the company has no Shared drives, or forbids sharing outside the domain | not offered | A service account has no Drive storage, and sharing to it is external |

Use a service account whenever it can do the task: Flow stores nothing for it, so a breach
of Flow yields no standing credential; it needs no license, password or second factor; and
everything it can do is visible in Google as IAM grants and shares.

What a service account cannot do, and what Google answers when a step tries:

- **No Drive storage of its own.** It cannot create a Doc, a Sheet or a file with content
  anywhere but in a Shared drive, not even in a folder a person shared with it
  (`storageQuotaExceeded`). It reads and edits files people share with it.
- **No mailbox.** It cannot read or send mail.
- **No guests and no Meet links** on the events it creates (`forbiddenForServiceAccounts`,
  `Invalid conference type value.`).
- **Its email is outside your domain** (`…@<project>.iam.gserviceaccount.com`), so sharing
  with it is external sharing and the domain's external-sharing policy applies. A calendar
  shared with it to *Make changes to events* may stay read-only for that reason
  (`requiredAccessLevel`).

---

## What you need

- A Google Cloud project where you are Owner and hold *IAM Workload Identity Pool Admin*.
  No billing account is needed.
- A Flow instance Google can reach over HTTPS. The hosted platform qualifies. A
  self-hosted instance behind a VPN does not, because Google fetches Flow's signing keys
  from the public internet.
- A workflow whose steps need Google. The example below is a workflow that reads a
  weekly report Sheet and writes a summary into it.

## How it fits together

| Piece | Lives in | What it decides |
|---|---|---|
| Issuer | Flow, one per project, shared with AWS | Which Flow project Google is talking to |
| Workload Identity pool and its OIDC provider | Your Google Cloud project | That the project trusts this issuer |
| Service account and its `roles/iam.workloadIdentityUser` binding | Your Google Cloud project | Which workflows may act as it |
| IAM roles of the service account, and what is shared with it | Your Google Cloud project, Drive, Calendar | What it may do once a step acts as it |
| Role in Flow, with its scopes, attached to a step | Flow | Which steps Flow hands tokens to |

A step gets a token only when both sides agree: Flow attaches the role to the step, and
the service account's binding allows the step's workflow.

---

## Walkthrough

### 1. Connect Google Cloud

On the project's **Integrations** page, choose **Connect → Google Cloud**. Flow opens the
Cloud access (OIDC) dialog on the **Google Cloud** tab. If the project does not have Cloud
access yet, choose **Create issuer** there: it connects Cloud access and creates the project's
issuer. **Manage** on the **Cloud access (OIDC)** row opens the dialog again later.
Under **Trust** the tab shows the issuer URL, for example
`https://flow.example.com/oidc/9fK2…`, and the attribute mapping. Under **Set up in Google
Cloud** it writes the commands of steps 2, 3 and 5 with your values filled in: pick a role,
or **A role not added yet** and enter the project number, the service account and the pool
and provider ids you want, then **Copy commands**.

The issuer belongs to this project only. A Google Cloud project that trusts it trusts this
project, never another project or company on the same Flow. If the project also reaches AWS,
AWS trusts the same issuer.

### 2. Enable the APIs

The exchange needs two APIs; add those your steps will call.

```bash
gcloud services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  sheets.googleapis.com drive.googleapis.com --project=123456789
```

### 3. Create the pool, the provider and the service account

Create a pool for this Flow project only: IAM members name the pool, not the provider, so
a pool shared with another identity provider would let a binding written for one reach the
other.

```bash
gcloud iam workload-identity-pools create \
  projects/123456789/locations/global/workloadIdentityPools/flow-p7 \
  --display-name="Aixle Flow project 7"

gcloud iam workload-identity-pools providers create-oidc \
  projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow \
  --issuer-uri="https://flow.example.com/oidc/9fK2..." \
  --attribute-mapping="google.subject=assertion.sub,attribute.kind=assertion.flow_kind,attribute.workflow=assertion.flow_workflow"

gcloud iam service-accounts create reports-agent --display-name="Flow reports agent" --project=acme-flow
```

The pool and the provider are named by their full resource name because `gcloud` takes the
project number only there: its `--project` flag wants the project ID (`acme-flow` here) and
refuses the number for pools.

Keep the provider's default allowed audience: Flow sends exactly that. The provider's
resource name, which Flow asks for in step 5, is
`projects/<project number>/locations/global/workloadIdentityPools/flow-p7/providers/flow`.

### 4. Give the service account what it should reach

The binding of step 5 only lets a step act as the service account. What the step can do is
what you grant here, together with the role's scopes in Flow, so grant only what the steps
need. The **What the role can do** block in the dialog has the project-level command with the
role's values filled in.

- **Google Cloud:** IAM roles on the project, a dataset or a bucket, as for any service
  account.
- **Files:** share a Shared drive (where it may also create files), a folder, a Doc or a
  Sheet with its email, as for a person. For the example: share the report Sheet with
  `reports-agent@<project>.iam.gserviceaccount.com` as editor.
- **Calendars:** share a calendar with its email to let it read events. To publish events,
  let it create a calendar of its own and share that with people.

### 5. Add the role in Flow and bind it

On the dialog's **Google Cloud** tab, choose **Add role** and enter:

| Field | Meaning |
|---|---|
| Name | The name the step passes to the helper, in lowercase letters, digits and dashes, e.g. `reports` |
| Service account | Its email, e.g. `reports-agent@acme-flow.iam.gserviceaccount.com` |
| Workload Identity provider | The provider's resource name from step 3; the `//iam.googleapis.com/` form `gcloud` prints is accepted too |
| Scopes | What the token may be used for: pick Sheets, Drive, Docs, Calendar, Cloud Platform or BigQuery, or type others under **Other scopes**; `spreadsheets` and `https://www.googleapis.com/auth/spreadsheets` are the same |
| Token lifetime | 900 to 3600 seconds |

Scopes and IAM are both checked: a call needs a scope that covers it, and the service
account needs the right to it.

Under **Set up in Google Cloud**, pick the role. The binding lets every workflow of this
project and the dialog's Verify act as the service account; which steps actually get the
role is decided by attaching it in the builder (step 7). Tick **Allow draft test runs** if
test runs of unsaved drafts may use it too, and **Only specific workflows** if your Google
admin wants Google to check the workflow as well. **Copy commands** and run the bindings:

```bash
gcloud iam service-accounts add-iam-policy-binding reports-agent@acme-flow.iam.gserviceaccount.com \
  --project=acme-flow --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7/attribute.kind/workflow"

gcloud iam service-accounts add-iam-policy-binding reports-agent@acme-flow.iam.gserviceaccount.com \
  --project=acme-flow --role=roles/iam.workloadIdentityUser \
  --member="principal://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7/subject/verify:integration:3"
```

`--project` is the service account's own project, the part of its email before
`.iam.gserviceaccount.com`. Without it `gcloud` looks for the account in its default project
and answers `NOT_FOUND` when that is another one.

A new binding takes about two minutes to apply.

### 6. Verify

Press **Verify** next to the role. Flow gets a token the way a step would, with the
verify subject, asks Google which account and scopes it carries, shows them and drops the
token. When it fails, the dialog says what Google refused and the member to bind; see
[Troubleshooting](#troubleshooting). A refusal in the first two minutes after the binding
is the binding still applying.

Flow cannot list your service accounts: it holds no permission in your project. Verify is
how you know a role works before a run needs it.

### 7. Attach the role to a step

In the workflow builder, pick the role under **Cloud roles**, in its **Google Cloud** group,
on the steps that need it, or on the **Base Resources** tab to give it to every step of the
workflow. A role reaches a step only this way: **Inherit all project resources** does not
include roles, and a session started by hand never has one.

Over the personal MCP server, `list_google_roles` lists a project's roles with their ids,
and `create_workflow_step`, `update_workflow_step` and `update_workflow` attach them
(`google_role_ids`, `base_google_role_ids`).

### 8. Write the step

The agent's context lists the roles the step has and how to get a token, so the
instructions only need to say what to do:

```text
Read the "This week" tab of the report Sheet (id in the task), compare it with last
week's tab and write three bullet points into cell A1 of the "Summary" tab.
Use the Google role `reports`.
```

### 9. Run it and check

Run the workflow. The **Google Cloud** tab's **Activity** lists each time a step received a
token: when, which role and account, which workflow and step, which run and for whom.

---

## What the step sees

The step's container gets `aixle-google-token` in `/workspace/.aixle/bin/`. It prints an
access token for a role the step has:

```bash
curl -H "Authorization: Bearer $(/workspace/.aixle/bin/aixle-google-token --role reports)" \
  "https://sheets.googleapis.com/v4/spreadsheets/<id>/values/Summary!A1:D20"

/workspace/.aixle/bin/aixle-google-token --role reports > /tmp/google-token
gcloud --access-token-file=/tmp/google-token storage ls gs://acme-reports
```

`--json` prints the whole answer, `{"access_token", "expires_in", "token_type"}`, the
document the Compute Engine metadata server returns. In Python,
`google.oauth2.credentials.Credentials(token=…)` wraps the token for any client library.
Flow hands out the same token again until five minutes before it expires, then a fresh
one.

There is no key in the container. The agent can read the token, as it can read anything
in its container. What bounds it is the service account's rights, the role's scopes and
the token's lifetime, so give the account only what the step needs. A workflow that posts
its findings to a channel shares what the account can read with everyone in that channel.

The same holds for a step on a self-hosted runner: the helper asks Flow through the
runner's callback proxy, and nothing about Google is set up on the runner's machine. The
machine needs to reach Google's APIs for the calls the agent makes.

## Subjects

The token's `sub` says which run is asking, and two more claims say what kind of run it is
and which workflow, for bindings to name.

| Run | `sub` | `attribute.kind` | `attribute.workflow` |
|---|---|---|---|
| A workflow step | `workflow:<workflow id>:step:<step id>` | `workflow` | `<workflow id>` |
| A test run of a draft | `draft:workflow:<workflow id>:step:<step id>` | `draft` | `draft-<workflow id>` |
| The dialog's **Verify** | `verify:integration:<integration id>` | `verify` | `verify` |

Ids never change when something is renamed. The default binding names
`attribute.kind/workflow`, every workflow of the project, and never another project's: the
pool trusts only this project's issuer. With **Only specific workflows** it names
`attribute.workflow/12` for each one picked. A draft uses the id of the workflow it was
copied from, behind `draft-`, so unsaved changes reach the account only if a binding names
drafts too.

## Troubleshooting

| What you see | Usually means | Fix |
|---|---|---|
| Verify: "Google could not get Flow's signing key from …" | Google cannot read the issuer: the integration is disconnected, or the instance is not reachable from the internet | Reconnect; check the instance is reachable over HTTPS |
| Verify: "Google rejected Flow's token …" with "does not match the expected audience" | The provider's resource name in Flow is wrong, or the provider has custom allowed audiences | Copy the resource name again; keep the default audience |
| Verify: "Google rejected Flow's token …" with "does not match the expected one in config" | The provider was created for another issuer URL | Update the provider's issuer URI to the one Flow shows |
| Verify: "Google rejected Flow's token …" with "No value found for attribute" | The provider's attribute mapping reads a claim Flow does not send | Set the mapping Flow shows |
| Verify: "… does not let this caller act as it" | No `roles/iam.workloadIdentityUser` binding for that member, or one made in the last two minutes | Run the binding command; wait two minutes |
| Verify: "Google refused the request …" | The IAM Service Account Credentials API or the Security Token Service API is not enabled | Enable them (step 2) |
| A run: `aixle-google-token: no token for role …` | The message names the cause: the role is not attached to the step, the integration is disconnected, or one of the above | Attach the role to the step; check the integration's status |
| A run: `403 SERVICE_DISABLED` "… has not been used in project … or it is disabled" | The API the agent calls is not enabled in the service account's project | Enable it |
| A run: `403 insufficientPermissions` "Request had insufficient authentication scopes." | The role lacks the scope the call needs | Add the scope to the role |
| A run: `403 storageQuotaExceeded` | The step created a file outside a Shared drive | Create it in a Shared drive shared with the account |
| A run: `403 forbiddenForServiceAccounts`, or "Invalid conference type value." | An event with guests or a Meet link | Leave guests and Meet out; these need the person's own account with **Calendar: edit**, from Google Workspace |
| A run: `403 requiredAccessLevel` on a person's calendar | The domain lets outsiders only read calendars | Have the account create its own calendar and share that |
| A draft's test run is refused, the published workflow works | No binding names drafts | Tick **Allow draft test runs** and run the command again |

## Disconnect and remove

**Disconnect** and **Remove** act on Cloud access as a whole, so they affect the project's
AWS roles too. Disconnect keeps the issuer and the roles, and Google refuses every token from
the project until you reconnect. Remove deletes the roles, and connecting again means
pointing the provider at a new issuer and running the Verify binding again. See
[Disconnect and remove](/docs/cloud-access#disconnect-and-remove).

## Limits

- Workflow steps only. An interactive session cannot have a role.
- Tokens last 15 to 60 minutes and are fetched again as they expire.
- A template never carries roles: a service account belongs to one Google project. After
  installing a template, attach the project's own roles to its steps.

## See also

- [Cloud access (OIDC)](/docs/cloud-access)
- [Cloud access: AWS](/docs/aws)
- [Integrations](/docs/integrations)
- [Workflows](/docs/workflows)
