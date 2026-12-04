# Google Workspace & Cloud: workflow steps act as a service account without keys, or as a bot user

Proposed 2026-11-27, revised 2026-12-04: acting as any Workspace user (domain-wide
delegation) dropped (decision 8), a bot user added for mail and invitations (decision 10).
Not built.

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
- **No Drive storage of its own**, so files it creates belong in a Shared drive (to be
  confirmed by the spike, §13).
- **It cannot invite attendees.** It can add events to a calendar shared with it, but Google
  refuses attendees without delegation (`forbiddenForServiceAccounts`).

### 3.2 Bot user

A Workspace user with a license, created for Flow. A role reaches what that account
reaches, within the scopes consented: its own mailbox, calendar and Drive, and what people
share with it.

- **Sharing to it is internal**, so the external-sharing policy does not apply.
- **Its refresh token stops working** when the bot's password changes (Google revokes
  tokens that carry Gmail scopes), when the bot is suspended or deleted, when an admin or
  the bot removes the client's access, after six months unused (Flow's refresh sweep keeps
  it used), or once the account passes Google's limit of refresh tokens per client, when
  reconnecting revokes the oldest. Each one marks the role as needing a reconnect (§9).
- **Mail sent as the team's address**: a send-as alias on the bot's Gmail, or the bot *is*
  that user. A Google Group has no mailbox the Gmail API reads; the group forwards to the
  bot instead.
- **2-step verification**: where it is enforced, someone holds the bot's second factor, or
  the bot sits in an organisational unit exempt from it (§13).

### 3.3 Which to use

A service account unless the task needs a user:

| Task | Role | Why |
|---|---|---|
| BigQuery, Cloud Storage, Logging, any GCP API | service account | IAM grants exactly what it may do, and no secret is stored anywhere |
| Read and write Docs, Sheets and Drive folders | service account | It reaches what was shared with it and nothing else, with no secret stored |
| Read a calendar; add events without guests | service account | As above |
| Read, label and archive mail; draft replies; send | bot user | A service account has no mailbox |
| Meeting invitations to people | bot user | Google refuses attendees from a service account |
| Files when the company has no Shared drives, or forbids sharing outside the domain | bot user | A service account has no Drive storage, and sharing to it is external |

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
   (§5.3).
3. People share with the service account's email what it should reach: a Shared drive or
   folder, a Sheet, a calendar.
4. The admin adds the role in Flow (§7.1) and presses **Verify**.
5. A workflow editor attaches the role to the workflow or to a step.

Setup of a bot role:

1. A Workspace admin creates the bot user.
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
missing claim. `google.subject` is limited to 127 bytes; the longest `sub` fits.

### 5.3 Pool, provider and bindings

What the integration page generates (values filled in):

```sh
gcloud iam workload-identity-pools create flow-p7 \
  --location=global --display-name="Aixle Flow project 7"

gcloud iam workload-identity-pools providers create-oidc flow \
  --location=global --workload-identity-pool=flow-p7 \
  --issuer-uri="https://flow.example.com/oidc/9fK2..." \
  --attribute-mapping="google.subject=assertion.sub,attribute.kind=assertion.flow_kind,attribute.workflow=assertion.flow_workflow"

gcloud iam service-accounts add-iam-policy-binding reports-agent@acme-flow.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7/attribute.kind/workflow"
```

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

Left for after the spike: making unmodified Application Default Credentials code work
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
   Verify subject), asks `https://oauth2.googleapis.com/tokeninfo`, and shows the scopes the
   token carries and, where Google reports it, the account it belongs to. The token is
   dropped.
6. **Activity.** Recent issuances: when, role, account, workflow and step, run, user.

In the workflow builder, a step's resources get a **Google roles** picker, shown only when
the project has an active Google Workspace & Cloud integration.

Roles of both kinds are managed by the project's owner or a company admin, as AWS. Disconnect
and Remove behave as AWS §8; removing the integration also revokes the bots' refresh tokens
at Google.

## 9. Failures

Proposed mapping. The exact messages come from the spike (§13).

| Where | Google says | Usual cause | Shown as |
|---|---|---|---|
| STS | `invalid_grant`, cannot fetch keys | issuer answers 404 (disconnected) or is unreachable | `IssuerUnreachableError` |
| STS | `invalid_grant`, audience mismatch | the role's provider resource name is wrong, or the provider has custom allowed audiences | `IdentityTokenError`, naming the expected audience |
| STS | `unauthorized_client`, attribute condition | a condition on the provider rejects the token | `IdentityTokenError` |
| IAM Credentials | `PERMISSION_DENIED` on `getAccessToken` | no binding for this workflow's member on the service account | `TrustError`, naming the member to bind |
| OAuth token (bot) | `invalid_grant` | the bot's password changed, it was suspended, its access was removed, or the token aged out | `ReconnectRequired`: the role is marked, the step fails naming it |
| OAuth token (bot) | `invalid_client` | the client was deleted or its secret rotated | `ReconnectRequired`, pointing at the OAuth client fields |
| Consent (bot) | `org_internal` | signed in with an account outside the client's organisation | shown on return from Google |
| Consent (bot) | `admin_policy_enforced` | the Workspace admin's API controls block the client | shown on return, with what the admin must allow |
| any API, in the container | `SERVICE_DISABLED` / `accessNotConfigured` | the API (Drive, Gmail…) is not enabled in the project that owns the service account or the OAuth client | the agent sees it; the page lists the APIs to enable |
| any API, in the container | `403`, insufficient scopes | the role lacks the scope the call needs | the agent sees it; Verify lists the role's scopes |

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
  sharing needs an exception for it, or a bot user (§3.3), and the page says so.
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
   a Shared drive, a Sheet and a calendar shared with it, and a test bot user with an
   Internal OAuth client, all removed when the spike ends. Its screenshots become the setup
   guide.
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

## 13. What the spike must settle

The service account part needs no Flow at all: a Workload Identity provider can take its
keys as an uploaded JWKS (`--jwk-json-path`) instead of fetching them, so tokens signed with
a throwaway key test everything on Google's side. The issuer path (first row) is then tried
against the issuer of an active AWS integration on staging.

| Question | Why it matters |
|---|---|
| Does the OIDC provider accept an issuer with a path and fetch discovery and JWKS from it? | Decision 4. Google's documentation shows a path-style issuer; not tried with ours. |
| How long does Google cache the JWKS? Does a 404 stop exchanges at once? | Disconnect as a kill switch (AWS §5.1). |
| Do `flow_kind` / `flow_workflow` map into attributes, and do `principalSet` members by attribute value (`draft-12`) work? | §5.3 bindings. |
| Drive folder, Shared drive and calendar shared with the service account; creating a file; can the external-sharing policy make an exception for it? | §3.1 facts. |
| An event with attendees on a calendar shared with the service account: refused as `forbiddenForServiceAccounts`? An event without attendees: accepted? | §3.1, §3.3. |
| Internal OAuth client: does the bot consent to Gmail and Calendar scopes with no verification screen, and is a refresh token issued? | Decision 10, §5.4. |
| The bot's password changed: is the refresh token revoked, with what error? | §3.2, §9. |
| 2-step verification enforced: can the bot consent? Does an exempt organisational unit work? | §3.2, the setup guide. |
| API controls blocking unconfigured apps: is the customer's own Internal client blocked, and what must the admin allow? | §9, the setup guide. |
| The bot invites attendees; replies from a send-as alias; a Group forwarding to the bot | §3.2, §3.3. |
| Every message in §9 | Failure mapping. |
| What `tokeninfo` reports for each kind | What Verify can show (§8). |
| A Google role and an AWS role in a step on a real runner, with the helpers written by the platform into the stock `latest` image; does the runner or its sidecar log proxied response bodies? | §6.5. AWS on a runner was left unverified by the AWS build (AWS §12). |
| Does `gws` take a token from `GOOGLE_WORKSPACE_CLI_TOKEN`? Its README now calls it a community project and points to Google's official `gwscli`: which, if either, goes into the base image? | §6.3. |
| Is metadata-server emulation worth building? | §6.3. |

## 14. Open questions

- **Which Workspace CLI**, if any, ships in the base image (§13).
