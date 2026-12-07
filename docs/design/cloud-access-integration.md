# Cloud access (OIDC): one integration for every cloud a project's steps reach without keys

Built 2026-12-04 (#1006); Azure (§4) built 2026-12-05 in the same PR.

[AWS OIDC](./aws-oidc-integration.md) and the service-account half of
[Google Workspace & Cloud](./google-integration.md) are the same mechanism: Flow is an OpenID
Connect issuer, a customer's cloud trusts it, and a workflow step exchanges a token Flow signs
for short-lived credentials. They shipped as two project integrations, each with its own issuer,
its own Connect entry, its own dialog and its own picker in the builder. Azure would have added a
third of each.

This design folds them into one project integration, **Cloud access (OIDC)**, with one tab per
cloud. It changes no role, no exchange and nothing a step sees.

## 1. Decisions

1. **One integration per project**, provider `cloud_access`, shown as "Cloud access (OIDC)". The
   name says what it gives (access to the customer's clouds) and how (OIDC, so no key). Like
   both integrations it replaces, it is per project and never company-wide: its issuer names one
   project.
2. **One issuer per project, shared by every cloud.** `settings.issuer_key` stays on the
   integration; AWS and Google Cloud trust the same URL. Tenant isolation is unchanged: an issuer
   still belongs to one project, so a cloud that trusts it trusts that project and no other. What
   keeps a token meant for one cloud out of another is the audience: AWS STS accepts only
   `sts.amazonaws.com`, a Google provider only its own resource name, and Flow mints each with the
   audience of the cloud it is vending for. The one thing lost is a per-cloud kill switch inside
   Flow: Disconnect now stops every cloud at once. Each cloud keeps its own switch on its side
   (delete the IAM OIDC provider, disable the Workload Identity provider).
3. **The Connect menu has one entry per cloud**: AWS and Google Cloud, Azure later. An entry
   opens the dialog on that cloud's tab. People look for the cloud, not for the mechanism, so the
   menu speaks the cloud's name. While the project has no Cloud access, the tab offers
   **Create issuer**, which connects it and creates the issuer; opening the dialog creates
   nothing. (Changed 2026-12-07: as first built, the entry itself connected Cloud access, so a
   dialog closed unused left a connected integration and a live issuer behind. The issuer URL is
   needed before any role, for the trust setup in the cloud, so the connect cannot wait for the
   first role.)
4. **One dialog, one tab per cloud.** Each tab keeps everything the old dialog had: the trust
   setup generated for that cloud, its roles with Verify, and its Activity. The integrations list
   shows one row.
5. **One "Cloud roles" picker in the builder**, grouped by cloud. The data underneath stays split:
   `aws_oidc_role_ids` and `google_role_ids` on steps and workflows, two role tables, two vending
   paths. The roles differ in every field and in how they are exchanged, so only the picker is
   shared.
6. **Routes nest under the integration**: `cloud_access/connect`, `cloud_access/disconnect`,
   `cloud_access/aws_roles/...`, `cloud_access/google_roles/...`, one policy
   (`CloudAccessPolicy`) that the role policies inherit. Request parameters, the personal MCP
   tools (`list_aws_oidc_roles`, `list_google_roles`) and the role id fields keep their names.
7. **The discovery document always lists the claims a Google provider maps** (`flow_kind`,
   `flow_workflow` and the rest). AWS ignores them; listing them for every issuer keeps the
   document independent of which clouds a project uses.
8. **Google Workspace bot users stay out.** A bot user is reached through an OAuth client and a
   stored refresh token: a secret Flow holds, not an OIDC trust. It will be its own integration,
   "Google Workspace", and the Google tab points there for mail and invitations.
9. **Azure is the third tab** (§4). A federated identity credential on an Entra app registration or
   a user-assigned managed identity trusts the same issuer, with audience
   `api://AzureADTokenExchange`.
10. **Anyone who can write to the project manages Cloud access** (decided 2026-12-05), as its
    other integrations: connecting, disconnecting, and adding, editing, verifying and removing
    roles. AWS OIDC left it to the project's owner or a company admin (AWS §8), which guarded
    little: a role reaches a cloud only once that cloud's admin trusts the issuer and grants it
    permissions, and attaching a role to a step was already any workflow editor's.

## 2. Migration

`MergeOidcIntegrationsIntoCloudAccess` rewrites the rows in place:

- an `aws_oidc` integration becomes `cloud_access` and keeps its id and issuer key, so every trust
  policy written against its issuer keeps working;
- a `google` integration of a project with no AWS one does the same;
- a project that had both keeps the AWS row. The Google roles move onto it and the Google row is
  deleted. Its issuer stops answering, so that Google Cloud provider must be pointed at the
  remaining issuer (`gcloud iam workload-identity-pools providers update-oidc ... --issuer-uri=`)
  and its verify binding at `verify:integration:<remaining id>`. The user guide says so.

During the rollout, pods still on the old code look for `aws_oidc` and `google` rows and find
none, so their issuer answers 404 and a credential exchange through them fails. A rollout takes
minutes, and a step that fails in it can be rerun; an expand/contract over two releases was not
worth it for that window.

## 3. What did not change

Role fields and validation, Verify, the vending endpoint and session key, the helpers a step runs
(`aixle-aws-creds`, `aixle-google-token`), the `sub` grammar, session tags and claims, runner
support, the activity ledgers and their retention. The sibling documents remain the reference for
all of it.

## 4. Azure

Proposed and built 2026-12-05 (#1006). A workflow step acts as an Entra identity the customer owns (an app
registration's service principal, or a user-assigned managed identity) and reaches what Azure RBAC
and Microsoft Graph grant it, with no secret on either side.

### 4.1 How Entra trusts Flow

The customer adds a **federated identity credential** to the identity: issuer = the project's Cloud
access issuer, audience = `api://AzureADTokenExchange`, subject = the one Flow shows for the role.
Flow signs a JWT with those three values; Entra's token endpoint
(`login.microsoftonline.com/<tenant>/oauth2/v2.0/token`, `client_credentials` with the JWT as
`client_assertion`) checks it against the issuer's published keys and returns an access token for
one resource (`https://management.azure.com/.default`, `https://graph.microsoft.com/.default`, a
storage account, a key vault).

Entra differs from AWS and Google in one way that shapes the rest: it matches the subject
**exactly**, with no wildcards and no conditions on other claims, and an identity holds at most 20
federated credentials. A subject per workflow or per step, like the AWS and Google ones, would mean
a credential per workflow and a ceiling of 20. So:

- **One subject per role**: `azure-role:<role id>`. One federated credential on the identity serves
  every step the role is attached to. Which steps get the role is decided in Flow, by attaching it,
  as it already is for a Google binding on `attribute.kind/workflow`.
- **Draft test runs** are let in or kept out by the role's own **Allow draft test runs** switch,
  checked by Flow before it signs, since Entra cannot tell a draft's token from a workflow's.
- **Verify signs the same subject** a step does, so a green Verify proves the exact credential steps
  will use. AWS and Google verify with a subject of their own because their trust can differ by
  workflow; here it cannot.

### 4.2 What a step gets

Most Azure tooling knows one keyless login: the workload identity convention of AKS, three variables
(`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`) and a file holding the signed
JWT. `DefaultAzureCredential` in every Azure SDK, Terraform's azurerm provider (`ARM_USE_OIDC`,
`ARM_OIDC_TOKEN_FILE_PATH`) and `az login --federated-token` read it. A raw access token, the shape
Google's helper prints, is usable only with `curl`: neither the CLI nor the SDKs take one.

So the helper, `aixle-azure-token --role <name>`, does both:

- `--env` asks Flow for the signed JWT itself (the role's lifetime, 15 to 60 minutes), writes it to
  a 0600 file under `/workspace/.aixle/azure/` and prints the `export` lines for the SDKs, Terraform
  and `az`. The exchange then happens in the container, by the tool.
- without `--env` it prints an access token for `--resource` (`arm` by default, `graph`, `storage`,
  `keyvault` or a resource URI). Rails signs and exchanges in the same request, as for Google, so
  the step never sees the JWT.

Both values are added to the session's log redaction before they are returned. What a tool obtains
itself from the JWT is not known to Flow and is not masked; the step's context tells the agent never
to print it, and the JWT it came from expires with the role's lifetime. The agent images do not ship
`az` (it is a large Python install); `--env` works with whatever the step installs.

### 4.3 Data and code

- `azure_roles`: `name`, `kind` (`app_registration` or `managed_identity`, which only changes the
  setup commands the page generates), `tenant_id` and `client_id` (GUIDs), optional
  `subscription_id` (exported as `AZURE_SUBSCRIPTION_ID` / `ARM_SUBSCRIPTION_ID`),
  `token_lifetime_seconds` (900–3600), `allow_drafts`.
- `azure_credential_issuances`: one row per JWT or access token handed out, with the resource for a
  token, encrypted like the other two ledgers; it is the Activity list, the reuse cache and the
  redaction source.
- `azure_role_ids` / `base_azure_role_ids` on steps and workflows as resource links, over the API,
  the personal MCP tools and `list_azure_roles`, dropped on duplicate and template export like the
  other roles.
- Vending on the same cloud-credentials route with `X-Aixle-Azure-Role` (and
  `X-Aixle-Azure-Resource` for a token), so self-hosted runners need no release.
- `AzureAccess::EntraClient` talks to the token endpoint; Verify exchanges for ARM and Graph and
  shows what the identity may do: the subscriptions it sees, its role assignments there with each
  role's actions (when it may read them), and its Graph application permissions from the Graph
  token's `roles`. Unlike AWS and Google, Azure lets an identity read its own grants, so for
  RBAC and Graph application permissions the list is complete (added 2026-12-05, user's ask). Entra's documented error codes map to what to fix (subject,
  issuer or audience mismatch, no federated credential, unknown app or tenant, disabled app), the
  way the Azure DevOps federation already does.
- Public Azure only. Sovereign clouds use another audience and login host; nothing in the data
  model prevents adding them.

### 4.4 The page

A third Connect entry, **Azure Cloud** (named so beside Azure DevOps, a different product and
integration; user's choice 2026-12-05), and a third tab, **Azure**. The tab shows the issuer and audience, the roles
with Add role and Verify, under each role its subject and the `az` command that adds its
federated credential (`az ad app federated-credential create` for an app registration,
`az identity federated-credential create` for a managed identity), and Activity. The builder's
Cloud roles picker gets an Azure group. Every tab, not only Azure's, has a **What the role can do**
block: the trust only lets a step become the role, and its permissions are granted in the cloud,
with an example grant command filled in for the role.

