# Connecting GitHub

GitHub connects per Flow project. Once it is connected, you attach the
repositories it reaches on the project's **Repositories** page, and from then on:

- every session those repositories are attached to gets a checkout of each, with
  every branch and the full commit history;
- `git fetch`, `git push` and `gh` work inside the session with a short-lived
  credential fetched on every call — nothing is stored in the container;
- a workflow step can park a board task until a pull request's checks or a GitHub
  Actions run finish (a CI gate);
- the organization's GitHub Projects you pick become **trackers**: tracker
  triggers start workflows from the board, and agents work its issues with the
  `tracker_*` tools ([GitHub Projects as a tracker](#github-projects-as-a-tracker)).

Any member who can change the project connects it; viewers cannot.

There are two ways to connect, and they differ in **who Flow acts as** on GitHub.

| | GitHub App | Personal access token |
| --- | --- | --- |
| Who connects | Someone who can install an app on the GitHub account or organization | Anyone with a GitHub token |
| Flow acts as | The app's installation | The token's owner |
| What a session is handed | A short-lived token narrowed to the one repository, fetched on every call | The token itself, with everything it reaches |
| CI gates close | As soon as GitHub reports, through the app's webhooks | On the next polling sweep — a token gets no webhooks |
| Needs on the deployment | The deployment's GitHub App | Nothing |

Use the app in production. The token is for trying Flow out locally or on a
personal project, where nobody can install an app and github.com cannot reach
the deployment.

---

## With the GitHub App

1. On the project's **Integrations** page choose **Connect → GitHub**, keep
   **I own the organization and can install the app (Recommended)**, and select
   **Continue to GitHub**.
2. On GitHub, pick the account or organization and the repositories the app may
   reach, and install it.
3. GitHub sends you back to the project's **Integrations** page with
   *GitHub connected*. The connection is named after the GitHub account.

Finish within ten minutes, signed in as the same Flow user and with the same
company selected. The link Flow hands to GitHub expires after ten minutes and
works only once.

### If the app is already installed

An organization owner connects it the same way: on GitHub choose the
organization, then **Configure** and **Save**.

A member who is not an owner cannot do either. GitHub lets them only request the
app, and once it is installed its page has nothing for them to change, so GitHub
never sends them back to Flow. They link it instead:

1. On the project's **Integrations** page choose **Connect → GitHub**, pick
   **The app is already installed on my organization**, and select
   **Continue to GitHub**.
2. Authorize **Aixle.com** when GitHub asks. It asks the first time only, and
   it needs no owner rights.
3. Flow asks GitHub which installations of the app you can see. One connects
   straight away; from several, pick the one under
   **Choose the GitHub installation** and select **Connect**.

Anyone who can push to at least one of the installation's repositories can link
it, and the connection then covers those they can push to. After you request the
app, Flow says so when GitHub sends you back; once an owner approves the
request, link it as above. The option is there on a deployment that checks
installations against the person who connects them
([Who may connect an installation](#who-may-connect-an-installation)).

The repositories you grant on GitHub are the ones Flow can list and clone. To
change them later, change the installation's repository access on GitHub — the
row's **Settings** icon links to the installation — and Flow's next listing
follows.

The connection follows the installation. Uninstall the app on GitHub and the row
turns to **Error** with *The GitHub App was uninstalled on GitHub*; suspend the
installation and it is in error until you unsuspend it, when it comes back by
itself. The row's **Test connection** asks GitHub again and repairs the row
when the installation answers.

If the app option is greyed out with *Unavailable on this deployment*, the
deployment has no GitHub App; see
[Self-hosted: the GitHub App](#self-hosted-the-github-app).

## With a personal access token

1. Create a token on GitHub. The dialog's **Create a token on GitHub** link opens
   the classic-token form with `repo` already ticked.
2. On the project's **Integrations** page choose **Connect → GitHub**, pick
   **I'm a developer and just want to try it (personal access token)**, paste the
   token into **Personal access token**, and select **Connect**.
3. Flow checks the token with GitHub before saving anything and reports
   *GitHub connected as*, followed by your GitHub login. The row reads
   *token · as*, followed by your Flow name and a classic token's scopes.

### Scopes

A token reaches exactly what it was granted, so a missing scope makes that one
thing fail, not the connection.

- **Classic token:** `repo` covers everything on private repositories;
  `public_repo` covers the same on public ones only. A token with neither is
  refused when you connect, rather than failing later at clone time. Add
  `workflow` if agents will change files under `.github/workflows` — GitHub
  rejects that push without it. An organization can turn classic tokens off:
  its repositories still appear in the token's list, but GitHub refuses their
  branches, contents and clones. The **Source branch** field then shows GitHub's
  reason and the repository is not added; connect a fine-grained token whose
  resource owner is that organization.
- **Fine-grained token,** on the repositories you will attach:

  | To do this | Grant |
  | --- | --- |
  | Clone and fetch | **Metadata** read, **Contents** read |
  | Push | **Contents** write |
  | Change `.github/workflows` | **Workflows** write |
  | Open and answer pull requests | **Pull requests** write |
  | CI gates | **Checks** read, **Actions** read |

  GitHub does not report a fine-grained token's permissions, so Flow accepts one
  as long as GitHub accepts it, and the row shows no scopes. When you add a
  repository, Flow checks that the token can read its contents: a token with
  **Metadata** but no **Contents** sees the repository and still cannot clone
  it, so the repository is refused with what to grant.

### What the token path does not do

- **It acts as you.** Every clone, push and pull request carries your own GitHub
  permissions and is attributed to you, and the connection stops working when
  your access does.
- **It cannot be narrowed.** Every session and tool that works on one of these
  repositories is handed the token itself. Prefer a fine-grained token limited
  to the repositories you connect.
- **No webhooks.** GitHub delivers webhooks to an app, not to a token. CI gates
  resolve by polling instead — and not at all if the deployment cannot reach
  github.com.
- **Tokens expire.** An expired token shows up as a failed clone or fetch, and
  as an error on the row's **Test connection**. Connect again with a new token:
  it replaces the stored one on the same connection, which keeps its
  repositories. A new token GitHub refuses changes nothing — the old one stays.

The token is stored encrypted and never shown again; changing it means pasting
a new one. A project has at most one token connection, beside any number of app
connections.

---

## Adding repositories

Anyone who can edit the project adds them. On **Repositories**, select
**Add Repository**, keep **From integration**, pick the GitHub connection under
**Integration**, then the **Repository** and its **Source branch**. **Purpose** is
optional and tells agents what the repository is for. See
[Repositories](../../app/frontend/pages/Docs/data/pages/repositories.md).

- An app connection lists the repositories the installation was granted. A token
  connection lists the ones the token's owner owns, collaborates on, or reaches
  through an organization. The list stops at 1,000.
- On an app connection, the repository has to belong to the account the app is
  installed on. A repository from another account needs that account's own
  installation.
- Nothing is registered on GitHub per repository; the app's webhooks already
  cover it.

A public repository needs no connection at all: choose **Public repository** and
paste its github.com URL. It is cloned without credentials, so agents can read it
but not push.

Removing a GitHub connection also removes every repository attached through it.
It does not uninstall the app on GitHub, where other projects may still use it;
the confirmation links to the installation, to uninstall it there.

## In a session

Attach repositories to a workflow, a step or a session with its **Repositories**
field. When the session starts, each one is cloned under `/workspace/repo/`:

- The **source branch** is checked out. Every other branch and the full commit
  history are there too (`git branch -r` lists them); file contents of other
  revisions download the first time they are needed.
- A repository that fails to clone stops the session before its agent starts.
  The session, and the run it belongs to, fail with git's error, so the reason
  is on the run rather than in the agent's log. Fix the access or detach the
  repository, and start again.
- An empty repository, with no commits yet, is checked out empty on its source
  branch with its remote set, so an agent can make and push the first commit.
- No token is written into the checkout, the remote URL or the environment. A
  credential helper asks Flow for a fresh credential on every `git fetch` and
  `git push`, so a long session outlives the hour an installation token lasts.
- `gh` goes through the same helper. Each call gets a credential for one
  repository: the one named with `-R`/`--repo` or `GH_REPO`, the one in a
  `gh api repos/<owner>/<repo>/…` path, else the checkout the call runs in, else
  the session's only GitHub checkout. Agents are told not to run `gh auth login`
  or export a token. If `GH_TOKEN` or `GITHUB_TOKEN` is set, the wrapper steps
  aside and `gh` uses that token instead.

The credential allows what the connection allows: the app's permissions narrowed
to that one repository, or everything the personal access token reaches.

## Pull-request tools

The `pull_request_*` tools are the same ones GitLab, Bitbucket and Azure DevOps
repositories use, so a workflow written for one host runs on the others. They are one group,
**Pull requests**, in the tool picker: add it to a workflow's base resources or
to a single step as you add other tools, and remove it the same way. A session
whose workflow does not have the group has no `pull_request_*` tools; workflows
that existed before the group became attachable kept them. A session that isn't a workflow run, an interactive one for example, gets the tools only when the group **Pull requests** is picked in the new session form's Tools; they are no longer added on their own. They work on a
session that holds a GitHub repository connected through the App or a personal
access token, and say so when it holds none.
`pull_request_list`, `_get`, `_changes`, `_checks` and `_list_comments` read;
`_create`, `_update`, `_add_comment`, `_review` and `_merge` write. Agents read
with `gh` as they like. The tools check the head commit before a merge and
record each write, so a call repeated after a timeout returns the first result
instead of a second pull request or comment. A public repository attached
without a connection gets no tools.

### Acting as a person

By default the write tools act as the connection: on GitHub, the App's bot (or the owner of a personal access token). To make a pull request, comment, review or merge a person's own, the agent passes `user_id`, the id of a company member (`board_list_members` lists them). Flow then makes that one call with the person's own GitHub token, which the agent never sees. It works under the same conditions as `github_user_token_for`:

- the person is a member of the project;
- they connected their GitHub account under **Profile → Connected accounts**, and the connection is current;
- they turned on the switch for this project: **in their own tasks** when they are the person the session runs for, otherwise **in tasks that aren't theirs**.

Otherwise the call is refused with the same message as the token tools, and nothing is written. A retry with the same `operation_key` returns the first result and cannot change who it was made as. A person cannot approve, as themselves, a pull request they opened this way. Merging still obeys the connection's merge switch.

What differs on GitHub:

- `pull_request_merge` sends GitHub the head commit it checked, and GitHub
  refuses the merge if the branch moved in between. `fast_forward` means
  *rebase and merge*: a linear history with new commit ids. Branch protection
  (required reviews and checks) is never bypassed.
- `pull_request_checks` reads the check runs on the head commit, and its commit
  statuses where the connection may read them. The App does not ask for
  **Commit statuses**, so an App connection sees check runs only.
- The App cannot approve or request changes on a pull request it opened itself.
  Withdrawing an approval dismisses the connection's latest one, and GitHub may
  require dismissal rights on the branch for that.
- A reply to a conversation comment is posted as a new conversation comment;
  only inline review comments have threads. GitHub does not report whether a
  thread is resolved.
- Lists of merged or closed pull requests are filtered after GitHub returns
  them, so a page can hold fewer than `limit`.

The tools use the permissions the clone already needs: **Pull requests** read
and write, **Contents** read and write (to merge and delete the source branch),
**Checks** read.

## CI gates

A workflow step makes a board task wait for GitHub CI with `board_create_gate`:

| `gate_type` | Waits for | Also needs |
| --- | --- | --- |
| `github_checks_completed` | Every check suite on the pull request's current head commit | `repo_full_name`, `pr_number` |
| `github_workflow_completed` | One GitHub Actions workflow run | `repo_full_name`, `run_id` |

Both also take `on_pass` and `on_fail`: the board columns the task moves to when
CI passes, or when it fails or goes stale. Without them the column's workflow runs
again once the gate ends (see [Where the task goes next](triggers-and-gates.md#where-the-task-goes-next)).

The repository has to be attached to the task's project. While a gate is
pending, the column's workflow does not start the next run for the task. The
card shows **CI pending**, then **CI passed**, **CI failed** or **CI stale**, and
links to the pull request or the run.

- **With the app,** GitHub's `check_suite` and `workflow_run` webhooks close the
  gate as soon as CI finishes. A finished check suite only makes Flow ask GitHub
  about every suite on the pull request's head, so a quick lint finishing first
  does not pass a gate while the tests are still running.
- **With a token, or when a webhook was lost,** a sweep every five minutes asks
  GitHub instead, starting ten minutes after the gate was created.

One failing suite fails the gate. A suite that sits queued with no runs — opened
by an app that never reports any — is ignored while another suite has runs.

A gate GitHub cannot answer for — the pull request is gone, it has no check
suites, the repository was removed from the project — is marked **CI stale**
with the reason, and so is a gate still waiting after 12 hours. A stale gate
stops holding the card, but never counts as a pass. See
[Triggers and gates](triggers-and-gates.md) for the whole lifecycle.

## Starting a workflow from GitHub

The connection's webhooks close CI gates, start tracker triggers for the
projects picked as trackers ([below](#github-projects-as-a-tracker)), and start
**pull request** triggers when someone reviews or comments on a pull request of
an attached repository ([Pull request events](triggers-and-gates.md#pull-request-events)).
Those need an **app** connection: a token connection gets no webhooks.

To start a workflow on anything else — a pull request opened, a push to `main` —
point a GitHub webhook at an **Incoming webhook** trigger. This works with either
kind of connection, or with none.

1. On the workflow's **Triggers** tab, select **Add a trigger**, choose
   **Incoming webhook**, and set **Verification** to **HMAC SHA-256**. Leave
   **Secret** blank to have one generated. Copy the **Request URL** and the
   **Secret** from the confirmation.
2. On GitHub, add a webhook to the repository or organization: the Request URL
   as the payload URL, content type `application/json`, the secret, and only the
   events you want.

Flow checks GitHub's `X-Hub-Signature-256` signature and drops a delivery it has
already accepted (`X-GitHub-Delivery`). A form-encoded body is not parsed, which
is why the content type matters.

The trigger sees the JSON body, not GitHub's event name. Choose the events on
GitHub, and narrow further under **Only when (optional)** with a field of the
payload — `action` equal to `opened`, or `ref` equal to `refs/heads/main`.
Dot-paths such as `repository.full_name` work. Without a condition, the ping
GitHub sends when the webhook is created starts a run too.

Every step's agent gets the payload in
`/workspace/assets/webhook-payload.json`. To also put the event on the board,
set **Subject (what the run is about)** to **Create a task** and pick a
**Task column**: the new card's description carries the JSON, and
**Task title template** takes fields from it, such as `{{pull_request.title}}`.
Every step of the workflow needs auto-run, because nobody is there to start one.

## GitHub Projects as a tracker

A GitHub project (the boards at `github.com/orgs/<org>/projects`) can be a
**tracker**, like a Jira project or an Azure Boards project: tracker triggers
start workflows when an issue lands on the board, moves to another column, is
assigned or gets a comment, and agents read and change its issues with the
`tracker_*` tools. What trackers are and how their triggers work is on
[Trackers](trackers.md).

It needs an **app** connection on an **organization**. GitHub gives apps no
access at all to projects owned by a personal account — no API and no
webhooks — and a token connection gets no webhooks either.

### Picking the projects

Select **GitHub Projects** on the GitHub connection's row on the
**Integrations** page, and tick the organization's projects to use. Each
becomes a tracker on the project's **Trackers** page; one you untick later is
detached. Every project picked needs a single-select field named **Status** —
GitHub's default board columns. Closed projects are not listed.

### The board is the scope

- **Statuses** are the options of the project's Status field: the board's
  columns. GitHub gives them no category, so Flow infers one from the name —
  "canceled", "won't do", "not planned", "duplicate" are `canceled`; "done",
  "closed", "complete", "shipped", "merged", "resolved" are `done`; "in
  progress", "doing", "review", "testing", "QA", "blocked", "started" are
  `in_progress`; anything else is `todo`.
- **Issues** are the issues and pull requests on the board. Draft items are
  left out: they have no repository, number or comments. An issue that is not
  on the board is not this tracker's, whichever repository it is in.
- An issue's key is `owner/repo#number`. Agents refer to an issue by that key,
  its URL (`…/issues/12` or `…/pull/12`) or its node id; a bare number is
  refused, since it names no repository.

### Events

| Trigger event | Fires when |
| --- | --- |
| **Issue is created** | An issue or pull request is added to the board — by hand, by the project's auto-add workflow, or by converting a draft |
| **Issue moves to a status (column)** | The item's Status changes |
| **Issue is assigned** | Someone is assigned to an issue on the board; removing an assignee fires nothing |
| **Comment is added** | Someone comments on an issue or pull request on the board |

An issue opened in a repository but never added to the board starts nothing.
GitHub sends Flow every issue and comment of every repository the app can see;
Flow keeps only those for a project that has a tracker trigger, and drops the
ones whose issue is not on the board. GitHub does not retry a delivery that
failed.

### Tools

- **Writes are made as the app**, shown on GitHub as `<app-slug>[bot]`. A
  comment mentioning `@<app-slug>` matches a trigger's "mentions Aixle"
  condition.
- `tracker_create_issue` files the issue in `fields.repository`
  (`owner/repo`), which may be left out when the Flow project has exactly one
  repository of that organization attached. The issue is then added to the
  board. `type` is `Issue` or one of the organization's issue types.
- `tracker_update_issue` changes title, description and labels, and
  `fields.state` (`open` or `closed`). GitHub issues have no revision number,
  so `expected_revision` is refused.
- `tracker_transition_issue` takes a Status option by name.
- `tracker_assign_issue` takes a GitHub login and makes that person the issue's
  assignee; `none` clears it. Only people with access to the repository can be
  assigned. `tracker_list_users` is not available: GitHub assigns by login.
- `tracker_search_issues` takes GitHub's
  [project filter syntax](https://docs.github.com/en/issues/planning-and-tracking-with-projects/customizing-views-in-your-project/filtering-projects)
  in `native_query`, such as `label:bug updated:>@today-1w`. It filters this
  project's items and nothing else.
- `tracker_attach_files` stores each file as a commit under a hidden
  `refs/aixle/attachments/<issue number>/` ref of the issue's repository, through
  the app's **Contents** write permission, and comments with it: images show
  inline, other files are linked. The tracker's **Link files instead** switch on
  the Trackers page keeps files on the Aixle task instead. Images and videos
  people attached are read through the signed address GitHub gives the app;
  their PDFs, archives and logs cannot be read through the API.
  [Files](trackers.md#github) has the details.

## Acting as yourself

By default an agent's commits are authored as *Aixle Flow* and its pull requests
are opened by the GitHub App, so a squash merge lands on the base branch as the
App's bot. To have work in your own name, connect your GitHub account and let
agents use it. (GitLab and Bitbucket have the same:
[GitLab](gitlab.md#acting-as-yourself), [Bitbucket](bitbucket.md#acting-as-yourself).)

**Connect.** Open **Profile → Connected accounts** and press **Connect GitHub**.
GitHub asks you to authorize the Aixle App; Flow keeps the connection fresh for
you. **Disconnect** revokes the authorization on GitHub and clears your
permissions below. If you revoke the App on GitHub instead, the card shows
*Needs reconnect*.

**Allow it, per project.** The same tab lists your projects, with two switches
for each. Both start off.

- **In my tasks:** agents may act as you in sessions you own.
- **In tasks that aren't mine:** an agent working for someone else in that project
  may take your token, when it names you.

**Give the agent the tool.** Whoever configures a step, a workflow or a session
adds the tool from the picker, under *GitHub as a user*. Flow never adds them on
its own.

| Tool | What it does |
| --- | --- |
| `github_user_token` | A token for the person the session runs for, and the identity to commit with |
| `github_user_token_for` | The same for another member of the company, given their `user_id` (from `board_list_members` or a task's `assignee_id`) |

Each tool returns the commit identity (`login`, `github_id`, `name` and the
noreply `email`) and one token per repository owner among the session's GitHub
App repositories. A token is limited to those repositories and to *Contents* and
*Pull requests* write, so a push anywhere else is refused. It expires within
hours; the agent asks again. Repositories connected with a personal access token
are listed under `skipped`. The token is masked in session logs, but it does
enter the agent's context, so tell the agent not to print it.

The tool answers with a plain error when the person has not connected an account,
has not allowed it in this project, is not a member of the project, or the
session has no user. The session's user is the person whose credential the
session runs on.

Flow decides none of how the token is used. Your instructions do, for example:

```bash
# token, email and name come from github_user_token
export GIT_AUTHOR_NAME="$NAME" GIT_AUTHOR_EMAIL="$EMAIL" \
       GIT_COMMITTER_NAME="$NAME" GIT_COMMITTER_EMAIL="$EMAIL"
git commit -s -m "feat: ..."
TOKEN="$TOKEN" git -c credential.helper= \
    -c credential.helper='!f() { echo username=x-access-token; echo "password=$TOKEN"; }; f' \
    push origin HEAD:feature/x
GH_TOKEN="$TOKEN" gh pr create -R owner/repo --base develop --head feature/x --title "..." --body "..."
```

When the session's repositories belong to several owners, pick the token for the
owner of the remote you push to. With the pull request opened by you, a squash
merge in GitHub's UI is attributed to you.

## Tools

| Tool | Who has it | What it is for |
| --- | --- | --- |
| `refresh_github_token` | Any session with a GitHub repository attached | Re-applies the credential helper to the session's GitHub checkouts. For a push or fetch that fails with a 403, *Invalid username or password* or *could not read Username*; retry afterwards, no re-clone needed |
| `board_create_gate` | Workflow-step sessions | Creates a CI gate (above) |
| `board_list_gates` | Workflow-step sessions | What a task is waiting on, its CI verdict so far and, for a stale gate, why |
| `github_user_token` | Added by hand from the picker | A scoped token and the commit identity of the session's user ([Acting as yourself](#acting-as-yourself)) |
| `github_user_token_for` | Added by hand from the picker | The same for a named member who allowed it |

`refresh_github_token` is not in the tool picker; Flow adds it to every session
that holds a GitHub checkout. The two board tools come with every workflow-step
session. From your own MCP client, the Flow server's `list_integrations` shows a project's connections
and `get_integration_setup_url` returns the page to connect from — credentials
never travel over MCP.

---

## Self-hosted: the GitHub App

Without an app, a deployment offers only the token path. To offer the app path,
the operator registers one GitHub App for the whole deployment:

1. **Setup URL:** `https://<your domain>/company/integrations/github_setup`.
   Every installation returns there, whichever project started it; the project
   travels in a signed `state`. Turn on **Redirect on update** as well: an
   account that already has the app is connected through **Configure** on
   GitHub, and without it GitHub does not send the person back.
2. **Webhook:** active, URL `https://<your domain>/webhooks/github`, with a
   secret.
3. **Repository permissions:** Contents read & write, Pull requests read & write,
   Issues read & write, Checks read, Actions read, Metadata read. Add Workflows
   read & write if agents will change files under `.github/workflows`.
   **Organization permissions:** Projects read & write. Issues and Projects are
   what GitHub Projects trackers need.
4. **Events:** Check suite and Workflow run — the two CI gates resolve on —
   Issues, Issue comment and Projects v2 item, for tracker triggers, and Pull
   request review and Pull request review comment, for pull request triggers
   (comments in a pull request's conversation arrive as Issue comment). GitHub
   also sends every app its `installation` events, with no subscription; Flow
   follows an uninstall, a suspension, an unsuspension and an approval of new
   permissions from them. Flow ignores every other event.
5. If organizations other than the app's owner will install it, make it
   installable on any account.
   To let people connect their own accounts ([Acting as yourself](#acting-as-yourself)):
   - Under **Identifying and authorizing users**, add
     `https://<your domain>/oauth/callback` as a **Redirect URI**.
   - Under **Optional Features → User-to-server token expiration**, choose
     **Opt-in**.
   - On the **Credentials** tab, copy the **Client ID** and generate a client
     secret, and set `GITHUB_APP_CLIENT_ID` and `GITHUB_APP_CLIENT_SECRET`.

   Setting the client credentials switches on only connecting accounts; the
   Setup URL keeps working for installations. GitHub sends the App
   `github_app_authorization` events without a subscription; Flow follows a
   revocation from them.
6. Generate a private key, and configure Flow:

   ```bash
   GITHUB_APP_ID=<App ID>
   GITHUB_APP_SLUG=<slug, as in github.com/apps/<slug>>
   GITHUB_APP_PRIVATE_KEY="<the PEM>"
   GITHUB_WEBHOOK_SECRET=<the webhook secret>
   ```

Adding permissions to an app that is already installed asks every account it is
installed on to approve them: GitHub emails the organization's owners, and the
installation keeps its old permissions until one of them approves. Until then a
GitHub Projects tracker's calls fail with *"The Aixle GitHub App needs the
Projects (organization) and Issues (repository) permissions, approved by an
organization owner"*. Flow records the approval when GitHub reports it, and
**Test connection** reads the installation's permissions again.

The connect dialog offers the app once `GITHUB_APP_ID`, `GITHUB_APP_SLUG` and a
private key are set. The key itself is read when a connection is verified, so a
key that does not parse shows up as a connection in error, not at boot.

- `GITHUB_APP_PRIVATE_KEY` takes the PEM with real newlines, with `\n` escapes,
  or on one line. For a key mounted as a file, set `GITHUB_APP_PRIVATE_KEY_PATH`
  instead; it is read only when the inline key is blank.
- Without `GITHUB_WEBHOOK_SECRET`, every delivery to `/webhooks/github` is refused
  with 401, and CI gates wait for the sweep.
- `GIT_CREDENTIALS_URL` is where the in-container helper asks for credentials.
  It defaults to the internal `/agents/git/credentials` endpoint and must never
  be a public host: each request carries a per-session key.
- `GITHUB_PUBLIC_READ_TOKEN` is unrelated to the app. It only raises the
  api.github.com rate limit for reading public repositories nobody installed the
  app on. It needs no scopes; never use a customer's token for it.

The full list is in [Configuration](configuration.md).

### Who may connect an installation

Every customer installs the same app, and the app's key can read every
installation, so an installation's existence proves nothing about who installed
it. By default an installation belongs to one company: the first that connects
it.

To check the person instead, this is a separate opt-in:

1. Set `GITHUB_APP_CLIENT_ID` and `GITHUB_APP_CLIENT_SECRET` from the app's
   **Credentials** tab.
2. Add `https://<your domain>/company/integrations/github_setup` to the app's
   **Redirect URIs**. Keep `/oauth/callback` listed as well if people connect
   their own accounts.
3. Set `GITHUB_APP_VERIFY_INSTALLATION_OWNER=true`.

An installation then connects only for a GitHub user who can see it, and one
organization can be connected from several companies. After installing or
configuring the app on GitHub, the person is asked to authorize it, the first
time only, and Flow checks with GitHub that they can see the installation. Seeing
it is not enough: a collaborator on one repository sees the whole organization's
installation, and Flow pushes and opens pull requests with the app's own
permissions. So the connection covers the repositories that person can push to.
Someone who can push to every repository of the installation, as an organization
owner can, connects all of it, repositories added later included. Someone who
can push to only some connects those: the others cannot be attached, their
events are ignored, and Flow asks GitHub for no token that covers them. A
repository they can only read is one of the others. Such a connection cannot use
GitHub Projects either, since a project belongs to the whole organization.
Connecting it again, as someone who can push to more, widens it. Someone who can
push to less never narrows a working connection: it keeps what it covered. To
narrow it, remove it and connect again. This is also how a second company connects an organization that already has the app:
**Configure** on GitHub, save, authorize. It also adds
**The app is already installed on my organization** to **Connect GitHub**, for
people who cannot change the installation on GitHub
([If the app is already installed](#if-the-app-is-already-installed)).

Add the Redirect URI before turning the setting on: without it GitHub refuses
the authorization, and no installation connects. The client credentials alone
never turn the check on. **Request user authorization (OAuth) during
installation** is not needed; with it on, a new installation skips the separate
authorization step.

## Limits

- **github.com only.** Clones and API calls go to github.com; GitHub Enterprise
  Server is not supported.
- **Trackers are organization projects only.** A repository's issues are a
  tracker only through a GitHub project that holds them; projects of a personal
  account cannot be used at all. Other GitHub events start workflows through an
  Incoming webhook trigger (above).
- **The repository picker lists at most 1,000 repositories.**

## When something goes wrong

| Symptom | Cause | Fix |
| --- | --- | --- |
| *"You are not authorized to perform this action."* | You are a viewer in this company, and viewers cannot connect | Ask a company admin to change your role, or someone who can change the project |
| *"GitHub App is not configured"*, or the app option is greyed out | The deployment is missing `GITHUB_APP_ID`, `GITHUB_APP_SLUG` or the private key (`GITHUB_APP_PRIVATE_KEY`, or a `GITHUB_APP_PRIVATE_KEY_PATH` file that exists) | Use a token, or have the operator register the app |
| *"The GitHub setup link expired — open the project's Integrations page and connect GitHub again."* | More than ten minutes passed between **Continue to GitHub** and the return | Start again from the project's **Integrations** page |
| *"Connect a GitHub integration from within a project."* | The return from GitHub carried no link Flow issued: the install was started on GitHub rather than from Flow, or another company is selected | Start again from the project's **Integrations** page |
| *"GitHub setup link expired or already used — start the connection again."* | The return link was used before, or by a different Flow user | Start again |
| *"Your request for the GitHub App went to the organization's owners. …"* | You are not an owner of the organization, so GitHub let you only request the app | Once an owner approves it, link it with **The app is already installed on my organization** |
| On GitHub, **Update access** is greyed out and GitHub never sends you back | The app is already installed on every repository, and you are not an owner, so there is nothing for you to change | Choose **The app is already installed on my organization** instead |
| Back on **Integrations**, nothing connected, no message | GitHub returned without an installation | Connect again; if the app is already installed, choose **The app is already installed on my organization** |
| *"GitHub lists no installation of the app that you can see. …"* | The app is not installed on any account your GitHub user can see | Install it, or ask an organization owner to |
| *"GitHub did not list your installations — connect GitHub again."* | You declined the authorization on GitHub, or GitHub did not answer | Connect again |
| *"The list of installations expired — link the GitHub App again."* | More than ten minutes passed before you picked an installation | Link it again |
| *"This GitHub installation is already connected to another workspace"* | Another company holds this installation | The operator can enable user authorization ([above](#who-may-connect-an-installation)) |
| *"You cannot push to any repository of this GitHub installation"* | You can see the installation, but have no write access to any of its repositories | Ask for write access to the repositories on GitHub, or have an owner connect it |
| *"Could not confirm which repositories of this GitHub installation you can push to"* | GitHub did not answer while Flow was checking | Connect it again |
| *"This GitHub connection does not cover …: it was linked by someone who cannot push to it on GitHub"* | The connection covers only the repositories its linker can push to | Have someone who can push to the repository connect the installation again |
| *"Could not confirm you have access to this GitHub installation"* | The GitHub user who finished the install cannot see it, or the app's user authorization is off while its client credentials are set | Install as someone who can see it; operator: turn the authorization on |
| A row in error, named *GitHub (unverified)* if it never verified, with *"Failed to verify installation: …"*, *"GitHub App ID not configured"*, *"GitHub App private key not configured …"*, *"GitHub App private key file not found at …"* or *"Invalid PEM format"* | The deployment's app configuration | Fix it, then select the row's **Test connection** |
| A row in error with *"The GitHub App was uninstalled on GitHub. …"*, or *"GitHub has no installation … of this app — it was uninstalled"* | The app was uninstalled from that account | Install it again — that is a new connection — and remove this one |
| A row in error with *"The GitHub App installation is suspended on GitHub. …"* | An owner of the account suspended the installation | Unsuspend it on GitHub; the row comes back by itself |
| **Test connection** answers *"Connection failed: GitHub did not answer: …"* | GitHub had an outage; the row keeps its status | Try again later |
| *"GitHub rejected this token — it is invalid, revoked or expired."* | Exactly that | A new token |
| *"This token has no repository access. …"* | A classic token without `repo` or `public_repo` | Add the scope, or use a new token |
| *"… must belong to the `account` GitHub installation"* when adding a repository | The repository's owner is not the account the app is installed on | Install the app on that account too |
| *"GitHub refused access to `owner/repo`: … forbids access via a personal access token (classic) …"* under **Source branch** | The repository's organization has turned classic tokens off | A fine-grained token whose resource owner is that organization, or the app installed on it |
| *"The GitHub connection … cannot read `owner/repo`, so sessions cannot clone it. GitHub answered: …"* when adding a repository | GitHub refuses the connection the repository's contents: a fine-grained token without **Contents**, or a classic token in an organization that forbids them | Do what GitHub's answer says, then add the repository again |
| *GitHub is rate limiting this connection, so no repositories could be listed* or *GitHub did not answer, so the list is incomplete* under the **Repository** picker, or *GitHub … so no branches could be listed* under **Source branch** | GitHub was throttling or not answering when the list was asked for, and Flow does not hold the page waiting on it. Repositories read before it failed are still offered | Open the picker again in a minute |
| A repository is missing from **Add Repository** | The installation was not granted it, or the token cannot see it | Grant it on GitHub, or widen the token |
| *"A repository did not clone"* on the session page, and the repository is missing from the agent's list | The connection is not active, the source branch is gone, or GitHub refused the credential — the reason is on the session page | Check the connection and the repository's source branch, then start a new session |
| `git push` or `git fetch` fails with a 403, *Invalid username or password* or *could not read Username* | A checkout without the credential helper | The agent runs `refresh_github_token`, then retries |
| A push changing `.github/workflows` is rejected | No `workflow` scope, or no Workflows permission on the app | Add it |
| *"gh: no platform credential for this call — run it inside a checkout under /workspace/repo, or pass -R `owner/repo` …"* | `gh` could not tell which attached repository the call is for | Run it inside the checkout, or pass `-R` |
| *"gh: the platform returned no credential for … — the session may have ended or lost access"* | The session ended, or the repository's connection is no longer active | Check the connection |
| **GitHub Projects** is missing on the connection's row | A token connection, or the app installed on a personal account | Install the app on the organization |
| *"The Aixle GitHub App needs the Projects (organization) and Issues (repository) permissions, approved by an organization owner"* | The installation has not been granted them yet | An organization owner approves the app's updated permissions on GitHub |
| *"… has no single-select field named Status"* when picking projects | The project's columns come from another field, or it has none | Add a single-select Status field to the project |
| *"… is not on this tracker's GitHub project"* | The issue exists but is not on the tracker's board | Add it to the board, or use the tracker it is on |
| *"Name the repository in fields.repository …"* from `tracker_create_issue` | The Flow project has several (or no) repositories of that organization | Pass `fields.repository` |
| *"Repository … is not linked to this task's project"* from `board_create_gate` | The gate names a repository the project has not attached | Attach it, or fix `repo_full_name` |
| CI gates close only ten minutes or more after CI finishes | No webhook reached Flow: a token connection, a missing `GITHUB_WEBHOOK_SECRET`, or a deployment github.com cannot reach | Use the app, and check the webhook secret and URL |
| **CI stale** with *"… cannot be read: …"* | The pull request, run or repository can no longer be read | Read the reason on the card, then re-run what is needed |
