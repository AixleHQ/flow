# Cloud access: Azure

The Azure tab of [Cloud access (OIDC)](/docs/cloud-access) lets a workflow step call Azure as an
Entra identity of yours without a secret or a certificate. Flow acts as an OpenID Connect
identity provider that a federated identity credential on the identity trusts. When a step
needs Azure, Flow signs a token for the role and Microsoft Entra exchanges it for an access
token to Azure Resource Manager, Microsoft Graph, Storage, Key Vault or another API. No
client secret or certificate exists in Flow, in the step's container or in your tenant.

Cloud access connects per project, from the project's **Integrations** page. Its own page
covers what every cloud shares: the project's one issuer, the dialog, the **Cloud roles**
picker, Disconnect and Remove. The Connect menu calls this cloud **Azure Cloud**, to set it
apart from [Azure DevOps](/docs/azure-devops), which connects repositories and boards.

This page explains which kind of identity to use, walks through one setup end to end, then
covers what a step sees, the subject a federated credential names, troubleshooting and limits.

---

## Which kind of identity

A role is an Entra identity a step acts as. Either kind works the same way in Flow; they
differ in where the identity lives in Azure.

| Kind | Create it with | Use it when |
|---|---|---|
| App registration | `az ad app create`, plus its service principal | The step calls Microsoft Graph with application permissions, or you keep identities in Entra rather than in a resource group |
| User-assigned managed identity | `az identity create` in a resource group | The step works on Azure resources only and your team manages identities as Azure resources, with their own RBAC and lifecycle |

## What you need

- An Entra tenant and the right to create an app registration (the *Application Developer*
  role is enough) or a managed identity (*Managed Identity Contributor* on the resource
  group), and to assign Azure roles where the step should work (*Owner* or *User Access
  Administrator* on that scope).
- The Azure CLI on your machine, for the commands below.
- A Flow instance Microsoft can reach over HTTPS. The hosted platform qualifies. A
  self-hosted instance behind a VPN does not, because Entra fetches Flow's signing keys from
  the public internet.
- A workflow whose steps need Azure. The example below is a workflow that checks the
  resource groups of a subscription for resources without an `owner` tag.

## How it fits together

| Piece | Lives in | What it decides |
|---|---|---|
| Issuer | Flow, one per project, shared with AWS and Google Cloud | Which Flow project Entra is talking to |
| App registration or managed identity | Your tenant | Who the step is in Azure |
| Federated identity credential on the identity | Your tenant | That this identity trusts this Flow role |
| Azure role assignments and Graph permissions of the identity | Your subscriptions, Entra | What it may do once a step acts as it |
| Role in Flow, attached to a step | Flow | Which steps Flow hands credentials to |

A step gets credentials only when both sides agree: Flow attaches the role to the step, and
the identity has a federated credential for the role's subject.

---

## Walkthrough

### 1. Connect Azure Cloud

On the project's **Integrations** page, choose **Connect → Azure Cloud**. Flow opens the
Cloud access (OIDC) dialog on the **Azure** tab. If the project does not have Cloud access
yet, choose **Create issuer** there: it connects Cloud access and creates the project's
issuer. **Manage** on the **Cloud access (OIDC)** row opens the dialog again later. The tab
shows the issuer URL, for example `https://flow.example.com/oidc/9fK2…`, and the audience,
`api://AzureADTokenExchange`.

The issuer belongs to this project only. An identity that trusts it trusts this project,
never another project or company on the same Flow. If the project also reaches AWS or Google
Cloud, they trust the same issuer.

### 2. Create the identity

An app registration and its service principal:

```bash
az ad app create --display-name "Flow ops agent"
# note the appId it prints: that is the client ID
az ad sp create --id 6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f
```

Or a user-assigned managed identity:

```bash
az identity create --name flow-ops --resource-group rg-flow
# note clientId and tenantId in what it prints
```

### 3. Give it what it should reach

- **Azure resources:** assign it a role on the subscription, a resource group or a resource,
  as for any principal. For the example, *Reader* on the subscription:

  ```bash
  az role assignment create --assignee 6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f \
    --role Reader --scope /subscriptions/9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d
  ```

- **Microsoft Graph:** add application permissions to the app registration and grant admin
  consent. A managed identity gets Graph permissions only through the Graph API, not the
  portal.
- **Storage and Key Vault data:** data-plane roles such as *Storage Blob Data Reader* or
  *Key Vault Secrets User*; a role on the account alone does not reach the data.

The federated credential of step 5 only lets a step become the identity. What the step can do is
these grants alone, so give it only what the steps need. The **What the role can do** block
under each role in Flow has the role assignment command with the role's values.

### 4. Add the role in Flow

On the dialog's **Azure** tab, choose **Add role** and enter:

| Field | Meaning |
|---|---|
| Name | The name the step passes to the helper, in lowercase letters, digits and dashes, e.g. `ops` |
| Kind | App registration or managed identity |
| Tenant ID | The directory (tenant) ID, a GUID |
| Client ID | The application (client) ID of the app registration, or the managed identity's client ID |
| Subscription ID | Optional. The subscription a step works in by default; the helper's `--env` sets it for the SDKs, Terraform and `az` |
| Token lifetime | 900 to 3600 seconds: how long the signed token `--env` hands out lasts |
| Allow draft test runs | Whether test runs of unsaved drafts may use the role |

Once saved, the role shows its subject, `azure-role:<role id>`, and the command that adds
the federated credential with every value filled in.

### 5. Add the federated credential

**Copy** the command under the role and run it. For an app registration:

```bash
az ad app federated-credential create --id 6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f --parameters '{
  "name": "flow-ops",
  "issuer": "https://flow.example.com/oidc/9fK2...",
  "subject": "azure-role:12",
  "audiences": ["api://AzureADTokenExchange"]
}'
```

For a managed identity:

```bash
az identity federated-credential create --name flow-ops \
  --identity-name flow-ops --resource-group rg-flow \
  --issuer "https://flow.example.com/oidc/9fK2..." \
  --subject "azure-role:12" --audiences api://AzureADTokenExchange
```

Entra compares the issuer, the subject and the audience exactly, including case and a
trailing slash. A new credential can take a minute to apply.

### 6. Verify

Press **Verify** next to the role. Flow signs a token with the role's subject, the same one
every step uses, exchanges it at Entra and shows what the identity may do, then drops the
tokens:

- the subscriptions it can see;
- its role assignments there, with the actions each role allows (`Reader on
  /subscriptions/…: */read`);
- its Microsoft Graph application permissions.

Empty lists with no error mean the trust works and the identity has nothing granted yet. When
it fails, the dialog says what Entra refused and what to change; see
[Troubleshooting](#troubleshooting).

To list its role assignments the identity must be allowed to read them
(`Microsoft.Authorization/roleAssignments/read` and `roleDefinitions/read`) where it has a
role. Reader, Contributor and Owner include both; a custom role or a data-plane role alone
does not, and Verify then says it could not read them.

Flow cannot list your identities: it holds no permission in your tenant. Verify is how you
know a role works before a run needs it.

### 7. Attach the role to a step

In the workflow builder, pick the role under **Cloud roles**, in its **Azure** group, on the
steps that need it, or on the **Base Resources** tab to give it to every step of the
workflow. A role reaches a step only this way: **Inherit all project resources** does not
include roles, and a session started by hand never has one.

Over the personal MCP server, `list_azure_roles` lists a project's roles with their ids and
subjects, and `create_workflow_step`, `update_workflow_step` and `update_workflow` attach them
(`azure_role_ids`, `base_azure_role_ids`).

### 8. Write the step

The agent's context lists the roles the step has and how to use them, so the instructions
only need to say what to do:

```text
List the resource groups of the subscription and every resource in them without an
`owner` tag. Write the list into the task as a table. Use the Azure role `ops`.
```

### 9. Run it and check

Run the workflow. The **Azure** tab's **Activity** lists each time a step received a
credential: when, which role, which resource or the signed token itself, which workflow and
step, which run and for whom.

---

## What the step sees

The step's container gets `aixle-azure-token` in `/workspace/.aixle/bin/`. Without options it
prints an access token for Azure Resource Manager:

```bash
curl -H "Authorization: Bearer $(/workspace/.aixle/bin/aixle-azure-token --role ops)" \
  "https://management.azure.com/subscriptions/<id>/resourcegroups?api-version=2021-04-01"

/workspace/.aixle/bin/aixle-azure-token --role ops --resource graph
```

`--resource` picks the API the token is for: `arm` (the default), `graph`, `storage`,
`keyvault`, or the resource's URI. `--json` prints the whole answer,
`{"access_token", "expires_in", "token_type", "resource"}`. Flow exchanges the token at Entra
itself and hands out the same one again until five minutes before it expires.

The Azure SDKs (`DefaultAzureCredential`), Terraform's `azurerm` provider and `az` exchange a
token themselves. `--env` hands them Flow's signed token: it writes the token to a file only
the step's user can read, and prints the variables the workload identity convention reads:

```bash
eval "$(/workspace/.aixle/bin/aixle-azure-token --role ops --env)"
# AZURE_CLIENT_ID, AZURE_TENANT_ID, AZURE_FEDERATED_TOKEN_FILE, ARM_CLIENT_ID, ARM_TENANT_ID,
# ARM_USE_OIDC, ARM_OIDC_TOKEN_FILE_PATH, and the subscription when the role has one
```

The last line it prints is the `az login` command for the same token, commented out. The
signed token lasts the role's token lifetime; run `--env` again when it runs out. The agent
images do not include `az`.

There is no secret in the container. The agent can read the tokens, as it can read anything
in its container. What bounds them is the identity's role assignments and permissions, and
their lifetime, so give the identity only what the step needs. Flow masks in the session's
logs every token it hands out. A token a tool obtains itself with `--env` never passes
through Flow, so Flow cannot mask it.

The same holds for a step on a self-hosted runner: the helper asks Flow through the runner's
callback proxy, and nothing about Azure is set up on the runner's machine. The machine needs
to reach `login.microsoftonline.com` and the APIs the agent calls.

## What Flow can show

For Azure, Flow can show everything the identity may do, as long as it is granted in two ways:

- **Azure RBAC role assignments**, built-in or custom, at any scope: a management group, a
  subscription, a resource group or one resource. Verify lists them with each role's actions,
  including assignments the identity gets through a group or from above the subscription. For
  the narrowest grant, make a custom role with just the actions the steps need and assign it on
  the one resource they work on.
- **Microsoft Graph application permissions.** They travel in every Graph token, so Verify
  always sees them.

What Verify cannot see, because the identity cannot read it about itself: Entra directory roles
assigned to it, restrictions that narrow a Graph permission (Exchange application access
policies, `Sites.Selected` grants on SharePoint sites), Key Vault access policies of the older
permission model, and keys or SAS tokens shared with the step some other way. Keep to RBAC and
Graph application permissions and Verify's list is complete.

## The subject

Every token Flow signs for a role has the same subject, `azure-role:<role id>`, whichever
step asks. Entra matches a federated credential's subject exactly, with no wildcard, and an
identity holds at most 20 federated credentials, so a credential per workflow or per step
would not scale. Which steps get the role is decided in Flow, by attaching it, and whether
drafts may use it by **Allow draft test runs**.

Entra sees only the role, not which run asked: the tab's **Activity** in Flow records the
workflow, step, run and person behind each credential.

The role id never changes when the role is renamed. A role removed and added again has a new
id, and its federated credential must be changed to the new subject.

## Troubleshooting

| What you see | Usually means | Fix |
|---|---|---|
| Verify: "No federated credential on … matches this role" (`AADSTS70021`, `AADSTS700213`) | The federated credential's issuer, subject or audience differs from what the role shows, or the credential was added in the last minute | Run the command under the role again; wait a minute |
| Verify: "The identity … has no federated credential" (`AADSTS70025`) | No federated credential on the identity yet | Run the command under the role |
| Verify: "Entra could not check Flow's signature" (`AADSTS700027`, `AADSTS50027`) | Entra cannot read the issuer: the integration is disconnected, or the instance is not reachable from the internet | Reconnect; check the instance is reachable over HTTPS |
| Verify: "Entra has no enabled application …" (`AADSTS700016`, `AADSTS7000112`) | The tenant ID or the client ID is wrong, or the app is disabled | Copy both IDs again from the identity's overview |
| A run: "Entra knows no such resource" (`AADSTS500011`) | `--resource` names an API the tenant does not have | Use `arm`, `graph`, `storage`, `keyvault` or the API's URI |
| A run: `aixle-azure-token: nothing for role …` | The message names the cause: the role is not attached to the step, the integration is disconnected, or one of the above | Attach the role to the step; check the integration's status |
| A run: `AuthorizationFailed` from Resource Manager | The identity has no role on that scope | Assign it one |
| A run: `Authorization_RequestDenied` from Graph | The app registration lacks the application permission, or it has no admin consent | Add the permission and grant consent |
| A draft's test run is refused, the published workflow works | The role does not allow drafts | Turn on **Allow draft test runs** on the role |

## Disconnect and remove

**Disconnect** and **Remove** act on Cloud access as a whole, so they affect the project's
AWS and Google Cloud roles too. Disconnect keeps the issuer and the roles, and Entra refuses
every token from the project until you reconnect. Remove deletes the roles, and connecting
again means changing every federated credential to the new issuer and the new roles'
subjects. To stop one identity alone, delete its federated credential in Azure. See
[Disconnect and remove](/docs/cloud-access#disconnect-and-remove).

## Limits

- Workflow steps only. An interactive session cannot have a role.
- Access tokens last as long as Entra issues them for, usually an hour or a little more;
  the signed token `--env` hands out lasts 15 to 60 minutes.
- At most 20 federated credentials per identity, so one identity serves at most 20 Flow roles.
- The global Azure cloud only: Azure Government and Azure operated by 21Vianet are not
  supported.
- A template never carries roles: an identity belongs to one tenant. After installing a
  template, attach the project's own roles to its steps.

## See also

- [Cloud access (OIDC)](/docs/cloud-access)
- [Cloud access: AWS](/docs/aws)
- [Cloud access: Google Cloud](/docs/google)
- [Azure DevOps](/docs/azure-devops)
- [Integrations](/docs/integrations)
- [Workflows](/docs/workflows)
