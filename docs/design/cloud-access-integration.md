# Cloud access (OIDC): one integration for every cloud a project's steps reach without keys

Built 2026-12-04 (#1006).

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
   connects Cloud access if the project has none and opens the dialog on that cloud's tab. People
   look for the cloud, not for the mechanism, so the menu speaks the cloud's name.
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
9. **Azure is the third tab, later.** A federated identity credential on an app registration or a
   user-assigned managed identity trusts the same issuer, with audience
   `api://AzureADTokenExchange` and the same `sub` grammar. Open: whether Flow vends Entra access
   tokens per resource (as for Google) or the signed assertion itself, so a step's `az login
   --federated-token` does the exchange.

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
