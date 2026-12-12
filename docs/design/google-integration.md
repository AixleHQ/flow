# Google Workspace & Cloud: workflow steps act as a service account without keys, or as a bot user

Proposed 2026-11-27, revised 2026-12-04: acting as any Workspace user (domain-wide
delegation) dropped (decision 8), a bot user added for mail and invitations (decision 10).
Spiked 2026-12-04 against a throwaway GCP project and our own Workspace: both kinds work;
results in §13, the setup guide drafted in §15. Service account roles built 2026-12-04
(#1006), with the departures in §16; bot roles not built yet. In the same PR the service
account half became the Google Cloud tab of [Cloud access (OIDC)](./cloud-access-integration.md),
sharing the AWS issuer, and bot users move to a future, separate Google Workspace integration
(that document, decision 8), planned in §17.

The sibling of [AWS OIDC](./aws-oidc-integration.md), for Google. A workflow step asks for a
one-hour Google access token for a **role** of one of two kinds:

- a **service account** the customer owns, exchanged through Google Cloud **Workload Identity
  Federation** against Flow's OIDC issuer. No key exists on either side. It reaches what
  Google's administrators grant it (IAM roles for Google Cloud) and the files, folders and
  calendars people share with it;
- a **bot user**: a Workspace account the customer creates for Flow, connected once through
  an OAuth client the customer creates. Flow keeps its refresh token. It reaches that one
  account's mail and calendar, and what people share with it.

A service account is the default; a bot user only for what needs a user (§3.3).

This document reuses the AWS design's issuer, signing keys, `sub` grammar, vending
endpoint and session key, and says only where Google differs.

## 1. The problem

The ask: agents in workflows read and draft mail, look at and book calendars, read and
write Docs, Sheets and Drive, and reach Google Cloud (BigQuery, Cloud Storage, Logging),
for a company that runs on Google Workspace. Our own Workspace is the first user.

What Flow offers today, and why none of it is the answer:

| Option | What is wrong with it |
|---|---|
| Google's Workspace MCP servers (`gmailmcp.googleapis.com`, `calendarmcp…`, `drivemcp…`) as custom MCP servers with a manual OAuth client | One person's (or one bot's) consent per server, scopes fixed at consent, and no refresh token today: Google's metadata does not list `offline_access`, the manual client has no scopes field to add it, so the connection lapses after an hour. Reaches only what Google's MCP tools expose, and nothing in Google Cloud. |
| A service-account key JSON in a config item | A long-lived key, which Google itself discourages and many organisations block by policy (`iam.disableServiceAccountKeyCreation`). |
| A user's OAuth refresh token in a config item | Long-lived and readable by the agent, nothing refreshes it or notices when Google revokes it, and nothing says whose account it is. |

What was asked for instead is the AWS model: Flow proves *which automation* is calling,
and the customer decides in their own console what that automation may do.

## 2. Decisions

1. **Flow is the OIDC identity provider; a Workload Identity Pool trusts it** (service
   account roles). Same issuer as AWS OIDC. Nothing Flow-owned in Google takes part, so it
   works the same self-hosted.
2. **A separate, project-level integration.** Provider `google` on `Integration`, holding
   both kinds of role, so a customer sets up Google in one place. One integration for every
   cloud was considered and set aside (2026-11-27): one integration per cloud is easier to
   present and to find. The code that is not cloud-specific is shared (§7.4), the
   integration is not.
3. **The name says what it is.** These per-cloud integrations carry a plain label, and
   their page explains in one paragraph what they do (2026-11-27). This one is **Google
   Workspace & Cloud**. It was to be "Google (OIDC)" until the bot role, which is OAuth,
   joined it (2026-12-04). The AWS integration, shipped as "AWS" in v1.20.0, becomes
   **AWS (OIDC)** in the same change (decided 2026-11-27, §12).
4. **One issuer per integration, on the existing path.** `https://<host>/oidc/<issuer_key>`,
   as AWS §5.1. The issuer lookup accepts `aws_oidc` and `google`, so no new route and no new
   exemption from staging's Basic auth (aixle-infra #170 already lets `/oidc/` through).
5. **The "role" is a service account acting as itself, or a bot user** (§3). Neither acts
   as any other user (decision 8).
6. **Workflow steps only**, for the reasons in AWS §3.
7. **Rails does the whole exchange**, for both kinds. The container receives an access
   token and nothing else: Flow's token, the bot's refresh token and the OAuth client's
   secret never enter it (§6.4 says why that matters more here than for AWS).
8. **No domain-wide delegation** (dropped 2026-12-04). The proposal had a mode in which
   Rails signed a JWT with a user's address as `sub` (`iamcredentials …:signJwt`) and
   exchanged it for that user's token, with a Workspace super admin's delegation entry
   allowing the scopes. It was dropped because Google bounds a delegation entry by scopes
   and never by user ("OAuth scopes don't restrict which users the service account can
   impersonate"), so Flow alone would decide whose mail a token opens:
   - whoever compromised Flow's signing key or Rails could mint a token for **any** mailbox
     in the domain within the delegated scopes;
   - a company admin in Flow, through the list of addresses delegated roles could act as
     (the bound proposed on 2026-11-27), would hold what is a Workspace super admin's power.

   What needs a mailbox goes to a bot user instead (decision 10), which reaches one account.
9. **A role reaches a step only by an explicit pick**, as AWS §7.2:
   `inherit_all_project_resources` does not pull roles in.
10. **A bot user for what needs a user** (decided 2026-12-04). Mail, and invitations with
    attendees, need a user account. The customer creates one for Flow (`flow-bot@…`), and
    someone who can sign in as it consents once, through an OAuth client the customer
    creates in their own GCP project with the **Internal** audience: only the domain's users
    can consent, and Google requires no app verification for it, Gmail's restricted scopes
    included. Flow keeps the refresh token, encrypted, in its OAuth broker
    (docs/design/oauth-implementation.md). The check on whose account it is, is Google's
    sign-in: a project owner can connect only an account they can sign in as, so Flow keeps
    no list of allowed addresses.
11. **The integration says which kind to use, and why** (decided 2026-12-04). The table of
    §3.3 is on the integration page, next to the kind in the role form, and in the user
    guide.

## 3. What each kind of role reaches

### 3.1 Service account

Both layers are configured in Google. Flow configures neither.

| Layer | Decided by | Where | Reaches |
|---|---|---|---|
| **Google Cloud IAM** | a GCP project admin | IAM roles granted to the service account | BigQuery, Cloud Storage, Logging, Vertex AI, any GCP API |
| **Sharing** | whoever owns the resource; a Workspace admin for admin roles | Drive / Shared drive / Calendar sharing to the service account's email; admin roles assigned to the service account in the Admin console | the files, folders, Shared drives and calendars shared with it; directory reads under an assigned admin role |

Facts that shape the design:

- **No mailbox.** A service account has none, and the only way into a person's is
  domain-wide delegation, which is not offered (decision 8).
- **Its email is outside the domain** (`…@<project>.iam.gserviceaccount.com`), so sharing to
  it is external sharing and the domain's external-sharing policy applies.
- **No Drive storage of its own.** Its quota is zero, so it cannot create a Doc, a Sheet or
  a file with content anywhere but in a Shared drive, not even in a folder a person shared
  with it as editor (`storageQuotaExceeded`; only an empty file went through). It reads and
  edits files people share with it: a Sheet shared as editor takes writes.
- **It cannot invite attendees or add a Meet link.** Google refuses attendees without
  delegation (`forbiddenForServiceAccounts`) and refuses a conference request (`Invalid
  conference type value.`).
- **Writing into a person's calendar depends on the domain's policy.** In the spike a
  calendar shared with it as *Make changes to events* stayed read-only
  (`requiredAccessLevel`, while the calendar's ACL listed it as `writer`); the likely cause
  is the domain's external calendar sharing setting, which caps what outsiders get. It reads
  full event details, and it writes freely to a calendar it creates itself, which people
  can then subscribe to.

### 3.2 Bot user

A Workspace user with a license, created for Flow. A role reaches what that account
reaches, within the scopes consented: its own mailbox, calendar and Drive, and what people
share with it.

- **It needs a license that includes Gmail and Calendar.** Without one, consent and the
  refresh token still work, but the APIs refuse: `Mail service not enabled` from Gmail,
  `notACalendarUser` from Calendar. In the spike Gmail answered for the first minutes after
  the user was created and then stopped, so a first test passing proves nothing; Verify
  checks both (§8).
- **Sharing to it is internal**, so the external-sharing policy does not apply.
- **Its refresh token stops working** when the bot's password changes (Google revokes
  tokens that carry Gmail scopes; the spike saw `invalid_grant` "Token has been expired or
  revoked." at once after an admin reset the password), when the bot is suspended or
  deleted, when an admin or the bot removes the client's access, after six months unused
  (Flow's refresh sweep keeps it used), or once the account passes Google's limit of refresh
  tokens per client, when reconnecting revokes the oldest. Each one marks the role as
  needing a reconnect (§9). Reconnecting is the first connect again: sign in as the bot,
  allow.
- **Its first sign-in** shows Google's welcome page for a new managed account, to accept
  once, before the consent screen.
- **Mail sent as the team's address**: a send-as alias on the bot's Gmail, or the bot *is*
  that user. A Google Group has no mailbox the Gmail API reads; the group forwards to the
  bot instead.
- **2-step verification**: where it is enforced, someone holds the bot's second factor, or
  the bot sits in an organisational unit exempt from it. Our domain did not ask the new bot
  for one; enforcement was not tried (§13).

### 3.3 Which to use

A service account unless the task needs a user:

| Task | Role | Why |
|---|---|---|
| BigQuery, Cloud Storage, Logging, any GCP API | service account | IAM grants exactly what it may do, and no secret is stored anywhere |
| Read and edit Docs, Sheets and files shared with it; create files in a Shared drive | service account | It reaches what was shared with it and nothing else, with no secret stored |
| Read a calendar shared with it; keep events without guests on a calendar of its own that people subscribe to | service account | As above |
| Read, label and archive mail; draft replies; send | bot user | A service account has no mailbox |
| Meeting invitations to people, Meet links | bot user | Google refuses attendees and conference links from a service account |
| Add events to a person's or a team's calendar | bot user | Sharing to a service account is external, and the domain's calendar policy may keep it read-only |
| Create files when the company has no Shared drives, or forbids sharing outside the domain | bot user | A service account has no Drive storage, and sharing to it is external |

Why a service account by default: Flow stores nothing for it, so a breach of Flow yields no
standing credential; it needs no license, password, second factor or reconnecting; and
everything it can do is visible in Google as IAM grants and shares. A bot user costs a
license and a stored refresh token, needs reconnecting when its password changes, and a
step reading its mail reads untrusted input (§10). It is worth that only for a mailbox or a
user's own action.

## 4. How it works

```
 Customer's Google                                  Flow
 ─────────────────                                  ────
 GCP project                                        Google Workspace & Cloud integration (project)
   Workload Identity Pool  flow-<n>                   issuer_key, OAuth client, roles[]
     OIDC provider  issuer: https://<host>/oidc/<key>
                    mapping: google.subject = assertion.sub, attribute.kind, attribute.workflow
   Service account  reports-agent@…                 Step "Weekly report" ── role: reports
     binding: workloadIdentityUser → principalSet …/attribute.kind/workflow
   OAuth client "Aixle Flow" (Internal, web)        Step "Triage inbox" ─── role: inbox (bot)
 Workspace
   Shared drive "Reports" shared with reports-agent@…
   User flow-bot@acme.com, consented once to the OAuth client

 Run, service account role:
 agent container                Rails                                   Google
   aixle-google-token --role reports
     ──POST (session key)──────▶ check session, step, role
                                 sign JWT (iss, aud, sub, flow_* claims, 5 min)
                                 sts.googleapis.com/v1/token ─────────▶ fetches discovery + JWKS,
                                   (token exchange)                     checks signature, mapping
                                 ◀─────────────── federated token ──────
                                 iamcredentials …:generateAccessToken ─▶ checks the binding
                                 ◀──────────────────── 1h access token ──
                                 arm log redaction, record issuance
   ◀── token ──────────────────

 Run, bot role:
   aixle-google-token --role inbox
     ──POST (session key)──────▶ check session, step, role
                                 oauth2.googleapis.com/token ─────────▶ refresh_token grant:
                                                                        checks client, consent
                                 ◀──────────────────── 1h access token ──
                                 arm log redaction, record issuance
   ◀── token ──────────────────
```

Setup of a service account role:

1. A project admin connects Google Workspace & Cloud. Flow shows the issuer URL.
2. In a GCP project, the customer creates a pool and an OIDC provider for that URL, a
   service account, and its binding. The integration page generates the `gcloud` commands
   (§5.3). Creating the pool needs *IAM Workload Identity Pool Admin*: in the spike the
   project's Owner was refused `iam.workloadIdentityPools.create` until that role was
   granted, and the grant took about half a minute to apply. No billing account is needed.
3. People share with the service account's email what it should reach: a Shared drive or
   folder, a Sheet, a calendar.
4. The admin adds the role in Flow (§7.1) and presses **Verify**. A binding takes about two
   minutes to apply; until then Verify fails with `PERMISSION_DENIED`, and the page says so.
5. A workflow editor attaches the role to the workflow or to a step.

Setup of a bot role:

1. A Workspace admin creates the bot user and assigns it a license that includes Gmail and
   Calendar (§3.2).
2. Once per integration, in a GCP project: the customer sets the OAuth consent screen's
   audience to **Internal**, creates an OAuth client of type *Web application* with Flow's
   callback URL (shown on the page), and enables the APIs the bot will call (Gmail,
   Calendar…). They paste the client ID and secret into Flow (§5.4).
3. The admin adds a bot role, picks its scopes, and presses **Connect**. Someone signs in to
   Google *as the bot* and consents. The role shows the account Google returned.
4. **Verify**, and attach it to a step, as above.

Where it differs from AWS:

| | AWS OIDC | Google Workspace & Cloud |
|---|---|---|
| What trusts Flow | IAM OIDC provider (per account) | Workload Identity Pool + OIDC provider (per GCP project); for a bot, the bot's consent |
| The "role" | IAM role | service account, or bot user |
| Which workflows may use it | trust policy on `sub` | IAM binding on a `principal` / `principalSet`; a bot role, Flow's pick only |
| Custom claims in conditions | not evaluated (AWS spike) | mapped with CEL into attributes, usable in bindings |
| Exchange calls | one (`AssumeRoleWithWebIdentity`) | two (STS, then `generateAccessToken`); one refresh for a bot |
| Stored secret | none | none for a service account; a bot's refresh token and the client's secret |
| What the container gets | credential-process JSON for a profile | a bearer access token |

## 5. Token and trust

### 5.1 Issuer

As AWS §5.1: same path, same discovery document, same 404 while disconnected, same
reachability requirement. `claims_supported` lists the extra claims below.

### 5.2 Token

Signed with the instance's current key (AWS §5.4).

| Claim | Value |
|---|---|
| `iss` | the integration's issuer URL |
| `aud` | `https://iam.googleapis.com/` + the role's provider resource name (`projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`), the provider's default allowed audience |
| `sub` | as AWS §5.3: `workflow:<id>:step:<id>`, `draft:workflow:<source id>:step:<source step>`, `verify:integration:<id>` |
| `iat`, `nbf`, `exp`, `jti` | as AWS, 5-minute lifetime |
| `flow_kind` | `workflow`, `draft` or `verify` |
| `flow_workflow` | the workflow id; `draft-<source id>` for a draft test run; `verify` for Verify |
| `flow_project`, `flow_run`, `flow_session`, `flow_user` | ids, for attribution |

Every claim the mapping reads is present on every token, so a mapping never fails on a
missing claim (`No value found for attribute 'attribute.kind'.`), and every `flow_*` claim is
a JSON string, ids included: a mapping refuses a number (`The mapped attribute
'attribute.workflow' must be of type STRING.`). `google.subject` is limited to 127 bytes
(`invalid_request`, "exceeds the 127 bytes limit"); the longest `sub` fits. The provider
accepts `aud` with or without the `https:` prefix (`//iam.googleapis.com/projects/…`).

### 5.3 Pool, provider and bindings

What the integration page generates (values filled in):

```sh
gcloud iam workload-identity-pools create \
  projects/123456789/locations/global/workloadIdentityPools/flow-p7 \
  --display-name="Aixle Flow project 7"

gcloud iam workload-identity-pools providers create-oidc \
  projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow \
  --issuer-uri="https://flow.example.com/oidc/9fK2..." \
  --attribute-mapping="google.subject=assertion.sub,attribute.kind=assertion.flow_kind,attribute.workflow=assertion.flow_workflow"

gcloud iam service-accounts add-iam-policy-binding reports-agent@acme-flow.iam.gserviceaccount.com \
  --project=acme-flow --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7/attribute.kind/workflow"
```

The staging run of 2026-12-04 showed why the commands take this shape. `gcloud iam
workload-identity-pools create --project=<number>` fails with "set it to PROJECT ID instead",
so the pool and the provider are named by their full resource name, the one place the
number is accepted. A binding without `--project` resolves the service account in `gcloud`'s
default project and fails with `NOT_FOUND` when that is another project, so the binding names
the account's own project, read from its email.

- **Which workflows.** The default member is every workflow of the project
  (`attribute.kind/workflow`) plus the Verify subject
  (`principal://…/subject/verify:integration:<id>`), the same default AWS settled on
  (AWS §5.3). Draft test runs need `attribute.kind/draft` added. **Only specific
  workflows** generates `attribute.workflow/12` per workflow (and `attribute.workflow/draft-12`
  when drafts are allowed) instead.
- **A pool per integration.** IAM members name the *pool*, not the provider:
  `principalSet://…/workloadIdentityPools/<pool>/*` matches identities from every provider
  in it. A pool shared with, say, GitHub Actions would let a binding written for one reach
  the other. The page tells the customer to create a pool for this integration only.

### 5.4 Bot consent

- **The client is the customer's.** One per integration, stored as an `OauthClient` of
  source `manual` (client ID, encrypted secret), with Flow's deployment-wide callback
  (`https://<host>/oauth/callback`) as its redirect URI. A Flow-owned client shared by every
  customer was rejected: it would be an External app, and Gmail's restricted scopes would
  need Google's verification and a yearly security assessment (CASA). An Internal client
  needs neither, and the customer can delete it to cut every bot off at once.
- **Connect.** Flow sends the person to Google with `access_type=offline`,
  `prompt=consent`, the role's scopes plus `openid email`, and `hd=<domain>`. On return it
  exchanges the code, reads the account from the ID token (`email`, `hd`), and stores an
  `OauthCredential` (owner: the project) holding the refresh token. The role's account is
  what Google returned, never typed, and the page shows it before the role is saved, so
  signing in as oneself instead of the bot is seen at once.
- **Refresh.** The broker's sweep refreshes it like any other credential, which also keeps
  it from aging out. A refresh that fails with `invalid_grant` marks the credential, and the
  role with it, as needing a reconnect.

## 6. Delivering the token into the container

### 6.1 What is reused

From AWS OIDC as built: the vending env (`AIXLE_CLOUD_CREDENTIALS_URL`, `AIXLE_CLOUD_KEY`),
the per-session key check in `CloudCredentialsController`, the refusal unless the session
is an active workflow step whose resolved roles include the named one, the per
(session, role) single-flight and cache until five minutes before expiry, redaction armed
before anything is returned, and one issuance row per exchange.

### 6.2 What is new

- **Endpoint.** The same `POST /cloud/aws/credentials`, with the role in an
  `X-Aixle-Google-Role` header instead of `X-Aixle-Aws-Role`. The same path because the
  runner's callback proxy forwards that route with no path below it (AWS §6.2), so runner
  sessions need no runner release. A neutral path can come with the next runner release that wants one.
  The body is the token document the GCE metadata server returns:
  `{"access_token": "…", "expires_in": 3599, "token_type": "Bearer"}`, for either kind.
- **Helper.** `aixle-google-token --role <name>`. It prints the bare token, for `$(…)`, or
  the whole document with `--json`. One attempt, fail fast, as the AWS role mode. The
  platform writes it into the container when the session starts, rather than relying on a
  copy in the image (§6.5).
- **Context.** The session's context file lists each role: name, kind, account (the
  service account's email or the bot's address), the scopes, and how to call it.

### 6.3 How an agent uses it

There is no `~/.aws/config` to write: Google's tools take a token directly.

```sh
curl -H "Authorization: Bearer $(aixle-google-token --role reports)" \
  "https://sheets.googleapis.com/v4/spreadsheets/<id>/values/Summary!A1:D20"

aixle-google-token --role reports > /tmp/google-token
gcloud --access-token-file=/tmp/google-token storage ls gs://acme-reports

curl -H "Authorization: Bearer $(aixle-google-token --role inbox)" \
  "https://gmail.googleapis.com/gmail/v1/users/me/messages?q=is:unread"

GOOGLE_WORKSPACE_CLI_TOKEN="$(aixle-google-token --role reports)" gws drive files list ...
```

With a bot role, `users/me` is the bot. In Python,
`google.oauth2.credentials.Credentials(token=...)` wraps the token for any client library.

Left open (§13): making unmodified Application Default Credentials code work
with no token handling at all, by emulating the GCE metadata server (`GCE_METADATA_HOST`)
from inside the container. It would make every Google library and `gcloud` pick up the
role on their own, at the cost of a process running in the container. Worth it only if
agents measurably stumble without it.

### 6.4 Rejected: an `external_account` credential file in the container

Google's own way to use Workload Identity Federation is a credential configuration file
(`GOOGLE_APPLICATION_CREDENTIALS`) whose `credential_source` fetches Flow's token, with the
client library doing the exchange itself. Rejected:

- **It hands the agent Flow's token**, and with it every service account the pool's
  bindings allow, not only the role the step was given. Flow's pick would stop being a lock.
- It contradicts AWS decision 5 (the token never enters the container) for no gain.

The same goes for an `authorized_user` file holding a bot's refresh token: the agent would
hold a credential that outlives the step.

### 6.5 Sessions on a runner

A session on a self-hosted runner (docs/design/agent-runtimes/DESIGN.md) reaches the
platform only through the runner's callback proxy, and runs an image the platform does not
build at that moment. Both matter here.

- **The call gets through unchanged.** `cloud-credentials` is already on the proxy's
  allow-list (`Runners::Proxy::ROUTES`), the proxy forwards the agent's request with its
  headers, and the gateway checks `X-Session-Id` and `X-Cloud-Key` against the session that
  holds the machine. A Google role uses the same route with another header, so no runner
  release is needed, and the runner version on the customer's machine does not matter.
- **The exchange happens on the platform.** Rails calls Google, so the customer's network
  needs no route to `sts.googleapis.com`, `iamcredentials.googleapis.com` or
  `oauth2.googleapis.com`. It needs one to whatever APIs the agent then calls with the token
  (`drive.googleapis.com`, `gmail.googleapis.com`…), through the machine's `HTTPS_PROXY`
  where there is one.
- **The image may not have the helper.** A runner pulls the public image tagged `latest`,
  which moves with stable releases only (`.github/workflows/images.yml`); an operator can
  pin an older tag (`RUNNER_AGENT_IMAGE_TAG`), and a customer's `image_override` is built
  from whatever base they last rebuilt on. So the image can be older than the platform:
  staging, which runs `develop`, would launch a release image without `aixle-google-token`
  until the next release, and a customer image built before v1.20.0 has no `aixle-aws-creds`.
- **So the platform writes the helpers.** At session start, next to `~/.aws/config`, the
  session setup writes the helper script for each attached kind of role into the container
  (`runtime.write_file` with mode `0755`, which the runner's `write_file` op supports), and
  the AWS profile's `credential_process` and the context file name that path. The image's
  copy becomes unnecessary. The scripts need only `sh` and `curl`, which an image built from
  our base has (and `image_override` must be, checked at check-in). If the write fails for a
  step with roles, the step fails at setup with a message naming the role, instead of an
  SDK error later. This applies to AWS roles too, as part of the shared-code move (§7.4).
- **The token passes through the customer's machine** on its way back (relay, sidecar,
  agent). That machine already runs the agent that uses it, so this exposes nothing new,
  provided neither the runner nor the sidecar writes proxied bodies to its journal (§13).
- **Coder, and the `host` execution mode.** Of the runner types only `manual` is built
  today; Coder (runner design rows 17–18) and the `host` execution mode (row 20, Coder only)
  are not. A Coder runner in its default container mode runs the agent in Docker inside the
  workspace, so everything above holds. The `host` mode runs the CLI on the workspace's own
  machine, from the customer's template, with no image of ours around it, and changes four
  things. They belong to that task, and its cost list in the runner design names them:
  - **The helper is the runner binary.** Our base image guarantees `sh` and `curl`; a
    template guarantees nothing, but `aixle-runner` is on that machine by definition. In
    `host` mode the helpers are runner subcommands (`aixle-runner aws-creds --role`,
    `aixle-runner google-token --role`), shipped in the release that brings the mode, and
    the profile and context name them.
  - **Nothing goes into the home directory.** The workspace is a development machine that
    `reuse` keeps between sessions, and its template may have set up `~/.aws/config` or
    `gcloud` for the people who use it. The session's files go into a session directory the
    agent's environment points at (`AWS_CONFIG_FILE`), removed when the session ends.
  - **No `[default]` AWS profile, ever.** The machine may have credentials of its own: an EC2
    instance profile, the GCE metadata server's service account, variables the template
    exports. A default profile would be shadowed by them or would shadow them, either way
    silently. The context tells the agent to name the profile, and to pass the Google token
    explicitly rather than trust Application Default Credentials, which on a GCE machine
    find the machine's own account. For the same reason the metadata-server emulation
    considered in §6.3 does not apply there.
  - **The callback proxy** runs in a container with its port published on the machine
    (runner design §6.8), so the route, the headers and the session-key check are as above.
- **As built** for `manual` runners: the platform writes both helpers into
  `/workspace/.aixle/bin/` through `runtime.write_file`, beside the git credential helpers;
  the gateway test pins that both role headers reach the vending endpoint; and neither the
  runner's relay nor the sidecar logs a header or a body (the relay logs method and path,
  the sidecar only failures), so the token stays out of the machine's logs.

## 7. Data model

### 7.1 Integration and roles

- `Integration` provider `google`, one per project. `settings`: `issuer_key`, `verified_at`.
  The bot roles' OAuth client is an `OauthClient` (source `manual`) belonging to the
  integration; none until the first bot role.
- New table `google_roles`:

  | Column | Notes |
  |---|---|
  | `integration_id` | FK, cascade |
  | `name` | `[a-z0-9-]`, unique within the integration; the helper's `--role` |
  | `kind` | `service_account` or `bot` |
  | `scopes` | text array, not empty. A service account defaults to `cloud-platform`; Workspace APIs need their own (`drive`, `spreadsheets`, `calendar`, `gmail.readonly`…), which the role form offers as presets |
  | `workload_identity_provider` | service account only. `projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`. On the role, not the integration: one project may reach several GCP projects |
  | `service_account_email` | service account only, validated as `…@….iam.gserviceaccount.com` |
  | `token_lifetime_seconds` | service account only, 900–3600, default 3600. Longer needs a GCP organisation policy and is out of scope |
  | `oauth_credential_id` | bot only. FK to the `OauthCredential` holding the refresh token and its state |
  | `account_email` | bot only. The address Google returned at consent |
  | `created_by_id` | |

### 7.2 Attachment

A `google_role_id` column on `step_resource_links` and `workflow_resource_links`, with
the same rules as AWS §7.2: additive workflow + step, never from
`inherit_all_project_resources`, kept by a duplicate inside the project and dropped by one
into another, never carried by a template.

### 7.3 Audit

Table `google_credential_issuances`: `google_role_id`, `project_id`,
`terminal_session_id`, `step_run_id`, `user_id`, `role_name`, `kind`, `account_email`
(the service account's or the bot's), `scopes`, `sub` and `jti` (service account only),
`encrypted_access_token` (for the cache), `expires_at`, `created_at`. One row per exchange.
Connecting, reconnecting and removing a bot role, and changing a role's scopes, write audit
entries.

### 7.4 Shared code

`AwsOidc::Issuer`, `AwsOidc::SigningKeys`, `AwsOidc::Subject` and the signing half of
`AwsOidc::Token` are not AWS-specific. They move to a neutral namespace (`OidcIssuer::`)
along with the issuer controller, and the issuer lookup accepts `aws_oidc` and `google`.
The paths stay the same, so no AWS trust a customer has written changes. The session
setup that writes the helpers into the container (§6.5) is shared too. Google-specific
code lives in `GoogleAccess::` (`StsClient`, `ServiceAccountVendor`, `BotVendor`,
`Verifier`, errors); a bot's refresh goes through the OAuth broker.

As built: `OidcIssuer::SigningKeys` and `OidcIssuer::Token` were already shared, by the Azure
DevOps federated credential (#999). This build moved `Subject` and the issuer controller
(`OidcIssuer::IssuerController`; the route names became `oidc_issuer_*`, the paths did
not change) and the discovery document and issuer lookup into `OidcIssuer`;
`AwsOidc::Issuer.url` stays as a one-line alias. The helper writing is `CloudRoleHelpers`.
The service account path is `GoogleAccess::ServiceAccountExchange` (the two Google calls,
shared by vending and Verify) under `TokenVendor`, and `GoogleAccess::Explanation` turns an
error into what to change, for Verify and for the step alike (§16).

## 8. The integration page

Under Project Settings → Integrations, labelled **Google Workspace & Cloud**. The card and
the page header say what it does, in words like these:

> Let workflow steps use Google with nothing stored in Flow where it can be avoided. A
> service account you control reaches Google Cloud and the files and calendars people
> share with it, with no key anywhere. For mail and meeting invitations, connect a bot
> user you create for Flow.

1. **Which kind of role.** The table of §3.3, with its reasons, above the roles. The role
   form repeats one line per kind: *Service account: no key stored; reaches what you grant
   and share with it.* *Bot user: for mail and invitations; Flow stores its sign-in.*
2. **Trust** (service accounts). The issuer URL, and the generated pool and provider
   commands (§5.3).
3. **OAuth client** (bot users). The callback URL to paste, the console steps in order,
   and the client ID and secret fields. Hidden behind the first bot role.
4. **Roles.** The fields in §7.1. A service account role shows its generated binding and the
   email to share files and calendars with. A bot role shows its account, **Connect** /
   **Reconnect**, and whether it needs reconnecting.
5. **Verify** (per role). Gets a token the way a step would (for a service account, with the
   Verify subject, and `userinfo.email` added to the scopes, without which `tokeninfo` does
   not name the account), asks `https://oauth2.googleapis.com/tokeninfo`, and shows the
   scopes the token carries and the account it belongs to. For a bot it also makes one
   cheap read on each API its scopes cover (Gmail profile, a Calendar event list), which is
   what catches a bot with no license (§3.2). A service account's first Verify after its
   binding may fail for about two minutes (§4). The token is dropped.
6. **Activity.** Recent issuances: when, role, account, workflow and step, run, user.

In the workflow builder, a step's resources get a **Google roles** picker, shown only when
the project has an active Google Workspace & Cloud integration.

Roles of both kinds are managed by the project's owner or a company admin, as AWS; as built,
by anyone who can write to the project ([Cloud access](./cloud-access-integration.md) decision 10). Disconnect
and Remove behave as AWS §8; removing the integration also revokes the bots' refresh tokens
at Google.

## 9. Failures

Messages in quotes were seen in the spike (§13); the rows marked *not tried* are expected
from Google's documentation.

**The exchange**, which Rails makes and maps:

| Where | Google says | Usual cause | Shown as |
|---|---|---|---|
| STS | `invalid_grant`, cannot fetch keys (*not tried*: the spike uploaded its keys) | issuer answers 404 (disconnected) or is unreachable | `IssuerUnreachableError` |
| STS | `invalid_grant` "The audience in ID Token [<aud>] does not match the expected audience." | the role's provider resource name is wrong, or the provider has custom allowed audiences | `IdentityTokenError`, naming the expected audience |
| STS | `invalid_grant` "The issuer in ID Token <iss> does not match the expected one in config: <iss>." | the provider was created for another issuer URL | `IdentityTokenError`, naming the issuer to set |
| STS | `invalid_grant` "ID Token issued at <time> is stale to sign-in." | Rails' clock is off, or an old token was replayed | `IdentityTokenError` |
| STS | `unauthorized_client` "No value found for attribute '<attr>'." / "The mapped attribute '<attr>' must be of type STRING." | the provider's mapping reads a claim Flow does not send, or Flow sent a number (§5.2) | `IdentityTokenError`, naming the mapping Flow expects |
| STS | `unauthorized_client`, attribute condition (*not tried*) | a condition on the provider rejects the token | `IdentityTokenError` |
| IAM Credentials | `403` "Permission 'iam.serviceAccounts.getAccessToken' denied on resource (or it may not exist)." | no binding for this workflow's member on the service account, or one made in the last two minutes | `TrustError`, naming the member to bind |
| OAuth token (bot) | `invalid_grant` "Token has been expired or revoked." | the bot's password changed, it was suspended, its access was removed, or the token aged out | `ReconnectRequired`: the role is marked, the step fails naming it |
| OAuth token (bot) | `invalid_client` (*not tried*) | the client was deleted or its secret rotated | `ReconnectRequired`, pointing at the OAuth client fields |
| Consent (bot) | `org_internal` (*not tried*) | signed in with an account outside the client's organisation | shown on return from Google |
| Consent (bot) | `admin_policy_enforced` (*not tried*) | the Workspace admin's API controls block the client | shown on return, with what the admin must allow |

**Calls the agent makes** with the token. Flow does not see these; the integration page and
the user guide list them with their causes:

| API | Google says | Usual cause |
|---|---|---|
| any | `403 SERVICE_DISABLED` "<API> has not been used in project <n> before or it is disabled." | the API is not enabled in the project that owns the service account or the OAuth client |
| any | `403 insufficientPermissions` "Request had insufficient authentication scopes." | the role lacks the scope the call needs |
| Gmail (bot) | `400 failedPrecondition` "Mail service not enabled" | the bot has no Gmail license |
| Calendar (bot) | `403 notACalendarUser` "The user must be signed up for Google Calendar." | the bot has no Calendar license |
| Drive (service account) | `403 storageQuotaExceeded` "Service Accounts do not have storage quota." | creating a file outside a Shared drive |
| Calendar (service account) | `403 forbiddenForServiceAccounts` "Service accounts cannot invite attendees without Domain-Wide Delegation of Authority." | an event with attendees; use a bot role |
| Calendar (service account) | `400 invalid` "Invalid conference type value." | a Meet link; use a bot role |
| Calendar (service account) | `403 requiredAccessLevel` "You need to have writer access to this calendar." | writing to a person's calendar the domain lets outsiders only read (§3.1) |

## 10. Security

As AWS §10 for what the agent holds, the token never leaving Rails, the confused deputy
inside Flow, replay, signing-key compromise, redaction, and data exposure belonging to the
workflow. In addition:

- **What a compromise of Flow reaches.** For service accounts, what the customer granted:
  the IAM roles of the service accounts bound to the pool and what people shared with them.
  For bot users, the connected bots' accounts, through their refresh tokens and the client's
  secret, until the customer revokes them (remove the client's access, change the bot's
  password, or delete the client). Never every mailbox in the domain (decision 8).
- **Connecting a bot needs its sign-in.** Flow keeps no list of allowed addresses; Google's
  sign-in is the check. The risk left is someone connecting their own account instead of
  the bot: the role shows the account Google returned before it is saved, Activity shows it
  on every issuance, and the page recommends a dedicated bot.
- **Mail is untrusted input.** A step that reads an inbox and can also send is one prompt
  injection away from sending data out. The page recommends read-only scopes for steps a
  trigger starts, and sending through drafts (`gmail.compose`) behind a gate a person
  approves; `gmail.send` only where a step must send on its own.
- **Shared documents are untrusted input too.** A Doc or a Sheet anyone can edit can carry a
  prompt injection to a step that reads it. Share only what the step needs, read-only where
  it only reads.
- **The pool is the trust boundary** in Google, not the provider (§5.3).
- **Sharing to a service account is external sharing.** A domain that blocks external
  sharing needs an exception for it, or a bot user (§3.3), and the page says so. Our domain
  allowed sharing a Drive folder, a Sheet and a calendar to it; the calendar stayed
  read-only (§3.1).
- **Audit on Google's side.** Drive, Calendar and Gmail audit logs show actions under the
  service account's email or the bot's name. The IAM Credentials data-access audit logs
  that would show each `generateAccessToken` with the federated member are off by default
  in GCP; the page tells the customer to turn them on. Workspace's OAuth token log lists
  each bot's grants to the client.

## 11. Out of scope

- **Domain-wide delegation** (decision 8).
- **Triggers from Google** (a new mail in the bot's mailbox, a calendar change, a new file).
  Mail into a workflow already works through [email triggers](./email-triggers.md): a
  mailbox forwards to the trigger's address. Gmail push needs `users.watch` with a Pub/Sub
  topic, Calendar has `events.watch`, Drive has `changes.watch`. A design of its own. Until
  then: a Schedule trigger with a step that checks.
- Google Chat as a chat provider, a Chat app, and feeding role tokens to Google's Workspace
  MCP servers (a static header outlives a one-hour token).
- Ad-hoc sessions (decision 6) and tokens longer than one hour.
- One integration for every cloud (decision 2), and a Flow-owned OAuth client (§5.4).

## 12. Rollout

1. **Spike** (§13) against a GCP project and our own Workspace: a test service account with
   a folder, a Sheet and a calendar shared with it, and a test bot user with an Internal
   OAuth client, all removed when the spike ended. Done 2026-12-04; what it left open goes
   to the build. Its steps are the setup guide (§15).
2. **Build.** The shared-code move (§7.4) first, with AWS behaviour unchanged, then the
   `google` integration with service account roles, then bot roles. No feature flag, as AWS.
3. **Early access** on our own Workspace: meeting preparation from a shared calendar and
   Docs, a report written to a Sheet, a query against BigQuery; through a bot, an inbox
   digest with drafted replies and meeting invitations.
4. **Document and release**: a portal page and its `docs/user-guide/` copy holding the §3.3
   table and the setup guide, a changelog entry, and this document marked built. The AWS
   relabel goes with it: the integration card (`IntegrationsContent.tsx`) and dialog title
   (`AwsOidcDialog.tsx`), the portal's nav, search index and page title for `/docs/aws`, the
   heading of `aws.md` in both copies, and decision 2 of the AWS design. The provider key,
   code and URLs keep their names.

## 13. Spike results

Run 2026-12-04 on a throwaway GCP project (no billing account) and our own Workspace, with
no Flow in the loop: the Workload Identity provider took a throwaway key as an uploaded JWKS
(`--jwk-json-path`), a script signed tokens shaped as §5.2, and a loopback script played
Flow's OAuth callback for the bot.

| Question | Result |
|---|---|
| Exchange: STS, then `generateAccessToken` | Works, with `aud` in either form (§5.2). |
| Do `flow_kind` / `flow_workflow` map into attributes; do `principalSet` members by attribute value work? | Yes. `attribute.kind/workflow`, the Verify subject `principal://…/subject/verify:integration:<id>` and `attribute.workflow/draft-12` each let their token through; `draft-13` was refused. Attributes must be strings (§5.2). |
| How soon does a new binding apply? | About two minutes; `PERMISSION_DENIED` until then (§4, §9). |
| Messages for a bad token | Seen for a wrong audience, a wrong issuer, a stale token, a missing claim, a number where a string is mapped, a `sub` over 127 bytes, and a missing binding (§9). |
| Drive and Sheets for the service account | Lists a folder shared with it, reads and writes a Sheet shared as editor. Creates no Doc, Sheet or file with content outside a Shared drive (`storageQuotaExceeded`), that folder included. A Shared drive itself could not be tried: the spike's account was not allowed to create one (`userCannotCreateTeamDrives`). |
| Calendar for the service account | Reads full events of a calendar shared with it. Events without guests on a calendar of its own: yes. Attendees: `forbiddenForServiceAccounts`. A Meet link: refused. Writing to a person's calendar shared as writer: `requiredAccessLevel` (§3.1). |
| Gmail for the service account | No: `SERVICE_DISABLED` until the API was enabled, `failedPrecondition` after. |
| What `tokeninfo` reports | Scopes and expiry; the service account's email only when `userinfo.email` is among the scopes (§8). |
| Internal OAuth client: consent with no verification screen, and a refresh token? | Yes, for a person (Drive, Calendar, Sheets) and for the bot (Gmail read, Gmail compose, Calendar events). The consent screen names the app and the scopes and shows no "unverified app" warning. |
| The bot with no license | Consent and refresh work. Gmail saved a draft and sent a message, which was delivered, in the first minutes, then answered `Mail service not enabled`; Calendar answered `notACalendarUser` from the start. A license is required (§3.2). |
| Invitations with attendees and a Meet link from a user's token through the Internal client | Yes, tried with a person's token, since the unlicensed bot had no Calendar. |
| The bot's password reset by an admin | The refresh token died at once (`invalid_grant`); signing in again and allowing gave a new one (§3.2). |

Left for the build:

| Question | Why it matters |
|---|---|
| Does the OIDC provider fetch discovery and JWKS from our issuer path? How long does it cache the keys, and does a 404 stop exchanges at once? | Decision 4; Disconnect as a kill switch (AWS §5.1). Needs the issuer of an active integration on staging. |
| A licensed bot invites attendees and adds a Meet link; replies from a send-as alias; a Group forwarding to the bot | §3.2, §3.3. |
| 2-step verification enforced: can the bot consent? Does an exempt organisational unit work? | §3.2, the setup guide. |
| API controls blocking unconfigured apps: is the customer's own Internal client blocked, and what must the admin allow? | §9, the setup guide. |
| Writing to a person's calendar where the domain lets outsiders change events; a Shared drive | §3.1, §3.3. Needs an admin who can change those settings. |
| `invalid_client`, `org_internal`, `admin_policy_enforced` | §9. |
| A Google role and an AWS role in a step on a real runner, with the helpers written by the platform into the stock `latest` image | §6.5. AWS on a runner was left unverified by the AWS build (AWS §12). Whether the runner logs proxied bodies is answered: it does not (§6.5, as built). |
| Does `gws` take a token from `GOOGLE_WORKSPACE_CLI_TOKEN`? Its README now calls it a community project and points to Google's official `gwscli`: which, if either, goes into the base image? | §6.3. |
| Is metadata-server emulation worth building? | §6.3. |

## 14. Open questions

- **Which Workspace CLI**, if any, ships in the base image (§13).

## 15. Setup guide (draft)

The text for the user guide page (§12, step 4), written from the spike's steps. The spike's
screenshots stay out of the repository; the page gets its own from the built Flow screens
and Google's consoles. Names are examples.

### 15.1 A service account role

You need a Google Cloud project (no billing account is needed) where you are Owner and hold
*IAM Workload Identity Pool Admin*.

1. In Flow, open **Project Settings → Integrations → Google Workspace & Cloud** and connect
   it. The page shows the issuer URL and the commands below with your values filled in.
2. Enable the APIs the exchange uses, and those your agents will call:
   ```sh
   gcloud services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
     drive.googleapis.com sheets.googleapis.com calendar-json.googleapis.com
   ```
3. Create a pool for this integration only, its OIDC provider, a service account and the
   binding (the commands of §5.3). The binding applies in about two minutes.
4. Give the service account what it should reach:
   - Google Cloud: IAM roles on the project, a dataset or a bucket, as for any service
     account;
   - files: share a Shared drive (where it may create files), a folder, a Doc or a Sheet with
     its email, as for a person;
   - calendars: share a calendar with its email to let it read events. To publish events,
     let it create a calendar of its own and share that with people.
5. Back in Flow, add a role: its name, the service account's email, the provider's resource
   name and the scopes. Press **Verify**. A `PERMISSION_DENIED` in the first two minutes
   after the binding is the binding still applying.
6. In the workflow builder, pick the role on the steps that need it.

### 15.2 A bot user role

You need a Workspace admin who can create users and assign licenses, and a Google Cloud
project (it can be the one above).

1. **Create the bot.** In the Admin console, **Directory → Users → Add new user**, for
   example `flow-bot@acme.com`. Assign it a license that includes Gmail and Calendar:
   without one, Gmail and Calendar refuse it even though connecting works. Keep its
   password where your team keeps shared credentials.
2. **Create the consent screen.** In the Google Cloud console, **Google Auth Platform → Get
   started**: app name (for example *Aixle Flow*), support email, audience **Internal**,
   contact email, agree. Internal means only your domain's accounts can connect, and Google
   asks for no app review.
3. **Create the OAuth client.** **Clients → Create client**, type *Web application*, with
   Flow's callback URL (shown on the integration page) under *Authorized redirect URIs*.
   Copy the client ID and the secret from the dialog that follows.
4. **Enable the APIs** the bot will call: Gmail API, Google Calendar API.
5. **In Flow**, paste the client ID and secret, add a bot role with its scopes, and press
   **Connect**.
6. **Sign in as the bot.** On Google's page choose *Use another account* and sign in as
   `flow-bot@acme.com`. The first time, Google shows a welcome page for the new account:
   accept it. Then *Sign in to Aixle Flow* → **Continue**, and the list of permissions →
   **Allow**.
7. Flow shows the account it connected. Check that it is the bot, not you, and press
   **Verify**. `Mail service not enabled` or `notACalendarUser` means the bot has no
   license for Gmail or Calendar.
8. Attach the role to the steps that need it.

When the bot's password changes, or someone removes its access, Flow marks the role
**Reconnect**: repeat step 6.

## 16. As built: service account roles

Built 2026-12-04 (#1006) as §12's first two build steps. Where it departs from the above:

- **A step's failure says what to change.** §9's "shown as" applied to Verify only in the
  proposal. As built, the vending endpoint answers a Google role's failure with
  `{"error": "google_<kind>", "message": …}` (`not_entitled` with its reason), and
  `aixle-google-token` prints the message, because the agent reads it, unlike an AWS SDK,
  which drops a `credential_process`'s output. For a refused binding the message names both
  members that would let the step in: `attribute.kind/workflow` (the page's default) and
  `attribute.workflow/<id>` (its "only specific workflows").
- **The attribute mapping is the platform's.** `GoogleAccess::Token::ATTRIBUTE_MAPPING` is
  sent to the page, which puts it into the generated `create-oidc` command, so the claims
  and the mapping cannot drift.
- **Scopes** are stored in full; the form and the API accept the short form
  (`spreadsheets`) and the `//iam.googleapis.com/` and `https://iam.googleapis.com/` forms of
  a provider's resource name, as people paste them.
- **The bot user kind** is shown on the page as coming next, with §3.3's table, and the
  `kind` column admits only `service_account` until bot roles are built.

## 17. Plan: the Google Workspace integration (bot roles)

Decided 2026-12-05, not built. Bot roles get their own integration, as
[Cloud access](./cloud-access-integration.md) decision 8 says. For bot roles this section
replaces what §§5–8 say differently.

- **Two places to set them up, one kind of role in a step.**
  - Cloud access, Google Cloud tab: service account roles only, and the role form loses the
    choice of kind. In its "Which kind of role" table the rows that need a user link to
    Google Workspace instead of saying "Coming next".
  - **Google Workspace**, its own entry under Connect: the OAuth client (callback URL, client
    ID, secret), then bot roles with **Connect** / **Reconnect** and **Verify**. Its page opens
    with the pointer back: files, Sheets and calendars shared with it, and Google Cloud, a
    service account in Cloud access reaches with nothing stored.
  - One model: `GoogleRole` with `kind` `service_account` or `bot_user`. A bot role belongs to
    the `google_workspace` integration, a service account role to `cloud_access`. Steps
    attach both through `google_role_ids` and `base_google_role_ids`; the builder shows one
    "Google roles" list with a badge (*Service account*, or *Bot* and its address);
    `aixle-google-token --role <name>` and the Activity log serve both. A role's name is
    unique in the project across both kinds. Rails exchanges per kind, STS for a service
    account and the refresh token for a bot, and the container gets the access token only
    (decision 7).
- **Anyone who can write to the project manages it**, as Cloud access and the other
  integrations.
  Connecting a bot means signing in as it, so whose mailbox a role opens is still decided by
  Google's sign-in (decision 10).
- **A bot role may carry any scope, `cloud-platform` included.** A company that made a bot
  for mail need not make a service account as well for Sheets or BigQuery. The page still
  recommends a service account where it does the task (§3.3), because a bot is a stored
  credential, and forbids nothing.
- **The OAuth client belongs to the company.** [Personal Google
  connections](./google-personal-connections.md), now built, lets each person connect their own
  Workspace account, for their own mail, calendar and meetings, through one Internal client per
  company in Company settings → Google Workspace. Bot roles use that client instead of one in
  the project's integration, so the client fields above leave the project page
  ([§8 of that document](./google-personal-connections.md#8-what-changes-in-the-google-design)).
