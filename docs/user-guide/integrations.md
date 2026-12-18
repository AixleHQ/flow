# Integrations

An integration is a connection from a Flow project to an outside service. It
is what lets agents clone and push code, read and change issues, post to chat,
or run on remote machines, and it is what lets events in those services start
workflows. Connect them from the project's **Integrations** page.

Each integration has its own page:

| Integration | What it gives a project | Page |
| --- | --- | --- |
| **GitHub** | Repositories cloned in sessions with `git` and `gh` authenticated, the `pull_request_*` tools, CI gates on checks and workflow runs, GitHub Projects as trackers | [GitHub](github.md) |
| **GitLab** | Repositories cloned in sessions, the `pull_request_*` tools for merge requests, CI gates on pipelines, pull request triggers on merge request reviews and comments, GitLab projects' issues as trackers | [GitLab](gitlab.md) |
| **Bitbucket** | Repositories cloned in sessions, the `pull_request_*` tools, CI gates on pull-request builds — through the Aixle Flow app or an access token | [Bitbucket](bitbucket.md) |
| **Azure DevOps** | Repositories cloned in sessions, the `pull_request_*` tools, Azure Boards as a tracker, Service Hooks | [Azure DevOps](azure-devops.md) |
| **Jira** | Jira Cloud projects as trackers: tracker triggers and the `tracker_*` tools | [Jira](jira.md) |
| **Linear** | Linear teams as trackers: tracker triggers and the `tracker_*` tools | [Linear](linear.md) |
| **YouTrack** | YouTrack projects, Cloud or self-hosted, as trackers: tracker triggers and the `tracker_*` tools | [YouTrack](youtrack.md) |
| **Slack** | Workflows started by mentioning the app, a status card in the thread, the `chat_*` tools | [Slack](slack.md) |
| **Microsoft Teams** | Workflows started from channels, group chats and 1:1 chats, a status card in the thread, files both ways, the `chat_*` tools | [Microsoft Teams](teams.md) |
| **Coder** | Remote workspaces an agent can allocate, run commands on and release | [Coder](coder.md) |
| **Cloud access (OIDC)** | Roles in your clouds that a workflow step uses with no key, through one issuer per project: an IAM role in an AWS account, a service account in a Google Cloud project for Google Cloud APIs and the Docs, Sheets, Drive files and calendars shared with it, or an Entra app registration or managed identity for Azure and Microsoft Graph | [Cloud access (OIDC)](cloud-access.md): [AWS](aws.md), [Google Cloud](google.md), [Azure](azure.md) |

Jira and Bitbucket are both under **Connect → Atlassian**: pick Jira for issues as trackers, Bitbucket for repositories. They stay two integrations — a Jira site and a Bitbucket workspace are connected separately — and a run started from a Jira issue puts the issue key in its branch and pull-request names, so Jira links them when your Atlassian organization connects the two products.

AWS, Google Cloud and Azure Cloud are under **Connect** too, as three entries of one integration, Cloud access (OIDC). Any of them opens its dialog on that cloud's tab, where **Create issuer** connects it the first time; the project's AWS accounts, Google Cloud projects and Entra identities all trust its one issuer. **Azure Cloud** is a different integration from **Azure DevOps**, which connects repositories and boards.

Azure Boards, Jira, GitHub Projects, GitLab issues, Linear and YouTrack are all **trackers**. What a
tracker is, the project's **Trackers** page, the one-column intake and tracker
triggers are described once, on [Trackers](trackers.md).

Three things look like integrations but live elsewhere:

- **Sign-in with Google or Microsoft** is configured by whoever runs the
  installation: [Configuring sign-in methods](configuring-sso.md).
- **Tools from other services** (Notion, Sentry and the like) come from MCP
  servers, added on the project's **Connectors** page:
  [MCP servers](mcp.md). Linear's own MCP server is one too, apart from the
  Linear tracker.
- **Email** needs no connection: an **Email** trigger gets an address of its
  own, and the agent answers with the `email_*` tools. See
  [Email triggers](email-triggers.md).

## Webhooks reference

The endpoints outside services call. All of them are public (no session) and
each verifies the caller its own way.

| Source | Endpoint | Verified by |
| --- | --- | --- |
| GitHub | `POST /webhooks/github` (CI gates and GitHub Projects trackers) | HMAC signature with `GITHUB_WEBHOOK_SECRET` |
| GitLab | `POST /webhooks/gitlab` (CI gates and pull request triggers), and `POST /webhooks/trackers/<endpoint token>`, one per tracked GitLab project | A secret per repository hook, or per tracked project, in `X-Gitlab-Token` |
| Bitbucket (the Aixle Flow app) | `POST /webhooks/bitbucket/forge/<lifecycle, heartbeat, events, uninstall, ui/…>` | The Forge invocation token: Atlassian's keys, the app id and the Forge environment the deployment serves |
| Azure DevOps | `POST /webhooks/azure_devops/<endpoint id>` | HTTP Basic, one password per subscription |
| Jira | `POST /webhooks/trackers/<endpoint token>`, or `POST /webhooks/trackers/app/jira` for the Atlassian app | HMAC signature per subscription; the app's signed JWT |
| Linear | `POST /webhooks/trackers/<endpoint token>` for an API-key connection, or `POST /webhooks/trackers/app/linear` for the Linear app | `Linear-Signature` HMAC with the subscription's secret, or with `LINEAR_WEBHOOK_SECRET`, and a timestamp within a minute |
| YouTrack | `POST /webhooks/trackers/<endpoint token>`, one per connected YouTrack project | The secret the Aixle Flow app keeps for that project, in `X-Aixle-Token` |
| Slack | `POST /webhooks/slack/events`, `POST /webhooks/slack/interactions` (the **Run workflow** shortcut and its form) and `POST /webhooks/slack/commands` (the slash command) | Slack's request signature with `SLACK_SIGNING_SECRET` |
| Microsoft Teams | `POST /webhooks/teams/activities` | The Bot Framework's signed token: its keys, issuer, audience (the bot's app id) and service URL |
| Incoming webhook trigger | `POST /webhooks/in/<slug>` | What the trigger is set to: HMAC SHA-256, a shared token header, or nothing |
| Email, from a self-hosted installation's own mail server | `POST /webhooks/email/raw` ([Configuration reference](../reference/configuration.md#inbound-email)) | `INBOUND_EMAIL_RAW_TOKEN` in `Authorization: Bearer` |

Azure DevOps sends no signature, so the subscription's own password is the
whole credential. That is why the endpoint id in its URL is only a route, never
a secret.
