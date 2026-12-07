# Cloud access (OIDC)

Cloud access lets a project's workflow steps reach your clouds without a key. Flow acts as
an OpenID Connect identity provider that your AWS accounts, Google Cloud projects and Azure
tenants trust.
When a step needs a cloud, Flow signs a token that names the step, the cloud exchanges it
for credentials that last at most an hour, and the step gets those. No long-lived key or
key file exists in Flow, in the step's container or in your cloud.

It connects per project, from the project's **Integrations** page, and is never
company-wide. Each cloud has its own page, with a walkthrough from connecting to a first run:

- [Cloud access: AWS](/docs/aws): an IAM role a step assumes with `AssumeRoleWithWebIdentity`.
- [Cloud access: Google Cloud](/docs/google): a service account a step acts as through
  Workload Identity Federation.
- [Cloud access: Azure](/docs/azure): an Entra app registration or managed identity a step
  acts as through a federated identity credential.

---

## One issuer per project

Cloud access gives the project one issuer URL, `https://<flow host>/oidc/<32-character key>`.
Every AWS account, Google Cloud project and Entra identity the project's steps reach trusts
that same URL: as an IAM OIDC identity provider in AWS, as a Workload Identity pool provider
in Google Cloud, as a federated identity credential in Azure.

The issuer belongs to this project only. A cloud that trusts it trusts this project, never
another project or company on the same Flow. A token meant for one cloud is no use in
another: Flow signs each one for that cloud's audience, `sts.amazonaws.com` for AWS, the
provider's own resource name for Google Cloud and `api://AzureADTokenExchange` for Azure.

The clouds fetch the issuer's signing keys from the public internet, so the Flow instance
must be reachable over HTTPS. The hosted platform qualifies; a self-hosted instance behind a
VPN does not.

## Connect

On the project's **Integrations** page, open **Connect** and pick the cloud: **AWS**,
**Google Cloud** or **Azure Cloud** (named so beside **Azure DevOps**, which connects
repositories and boards). The entry opens the dialog on its cloud's tab. The first time, the
tab offers **Create issuer**, which connects Cloud access and creates the project's issuer;
closing the dialog before that leaves the project as it was. The integrations list shows one
row, **Cloud access (OIDC)**, however many clouds you use, and **Manage** on it opens the
dialog again.

## The dialog

The dialog is titled **Cloud access (OIDC)** and has a tab per cloud, **AWS**,
**Google Cloud** and **Azure**. Each tab has the same sections, for its own cloud:

| Section | AWS tab | Google Cloud tab | Azure tab |
|---|---|---|---|
| **Trust** | The issuer URL and the audience for the IAM identity provider | The issuer URL and the attribute mapping for the Workload Identity provider | The issuer URL and the audience for the federated credential |
| **Roles** | IAM roles, with **Add role** and **Verify** | Service accounts, with **Add role** and **Verify** | App registrations and managed identities, with **Add role** and **Verify** |
| Generated setup | **Trust policy**: the role's trust policy, ready to paste into AWS | **Set up in Google Cloud**: the `gcloud` commands with your values filled in | Under each role, its subject and the `az` command that adds its federated credential |
| **Activity** | Each time a step received credentials | Each time a step received a token | Each time a step received a token or a signed token |

The Google Cloud tab starts with one more section,
[Which kind of role](/docs/google#which-kind-of-role).

Flow holds no permission in your clouds, so it cannot list your roles or service accounts.
**Verify** next to a role gets credentials the way a step would, shows whom the cloud says
they belong to and drops them: it is how you know a role works before a run needs it.

## Cloud roles in the builder

A role reaches a step only when it is attached in the workflow builder. **Cloud roles** is
one multi-select, grouped by **AWS**, **Google Cloud** and **Azure**: pick roles on the steps that need
them, or on the workflow's **Base Resources** tab to give them to every step. **Inherit all
project resources** does not include roles, and a session started by hand never has one.

## What a run sees

A step with a cloud role gets a helper in `/workspace/.aixle/bin/` that asks Flow for fresh
credentials as they expire. Nothing is stored in the container:

- **AWS:** one profile per role in `~/.aws/config`, backed by `aixle-aws-creds`, so the AWS
  CLI and SDKs work unchanged. See [What the step sees](/docs/aws#what-the-step-sees).
- **Google Cloud:** `aixle-google-token --role <name>` prints an access token for the role.
  See [What the step sees](/docs/google#what-the-step-sees).
- **Azure:** `aixle-azure-token --role <name>` prints an access token for Resource Manager
  or another API, and `--env` sets the workload identity variables for the Azure SDKs,
  Terraform and `az`. See [What the step sees](/docs/azure#what-the-step-sees).

The agent can read these credentials, as it can read anything in its container. What bounds
them is the role's rights and their lifetime, so give each role only what the step needs.

The same holds for a step on a self-hosted runner: the helper asks Flow through the runner's
callback proxy, and nothing about AWS, Google Cloud or Azure is set up on the runner's machine. The
machine needs to reach the cloud's APIs for the calls the agent makes.

## Disconnect and remove

- **Disconnect** keeps the issuer and every role, and makes the issuer answer 404: every
  cloud refuses every token from the project until you press **Reconnect**, which brings back
  the same issuer. Use it to stop everything at once. To stop one cloud alone, do it on that
  cloud's side: delete the IAM OIDC identity provider in AWS, disable the Workload Identity
  provider in Google Cloud, or delete the federated credentials in Azure.
- **Remove** on the Integrations page deletes the integration with every role of every cloud
  and their attachments to steps. Connecting again creates a new issuer, so every AWS identity
  provider and trust policy has to be set up again, every Google Cloud provider pointed at
  the new issuer with its Verify binding run again, and every Azure federated credential
  changed to the new issuer and the new roles' subjects.

## If you connected AWS (OIDC) or Google Workspace & Cloud before

Those two integrations are now Cloud access. Roles, Verify, the helpers in a step and the
subjects did not change.

A project that had only one of them kept it as Cloud access, with the same issuer URL and the
same integration id, so nothing needs doing in your cloud.

A project that had both kept the AWS (OIDC) connection, with its issuer URL and id, and its
Google roles moved onto it. The old Google issuer stopped answering, so in Google Cloud point
the Workload Identity provider at the remaining issuer URL, the one both tabs show:

```bash
gcloud iam workload-identity-pools providers update-oidc \
  projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow \
  --issuer-uri="https://flow.example.com/oidc/9fK2..."
```

The Verify binding's subject becomes `verify:integration:<id>`, with the id of the remaining
integration; the commands under **Set up in Google Cloud** have it. Bindings on
`attribute.kind/workflow` and `attribute.workflow/<id>` name the pool, not the issuer, and
keep working.

## See also

- [Cloud access: AWS](/docs/aws)
- [Cloud access: Google Cloud](/docs/google)
- [Cloud access: Azure](/docs/azure)
- [Integrations](/docs/integrations)
- [Workflows](/docs/workflows)
- [Runners](/docs/runners)
