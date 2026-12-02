# Connecting Coder

Coder connects per Flow project. A connection names one Coder deployment and a
session token for one Coder account. From then on, every session in the
project can attach the `coder_*` tools: an agent borrows a workspace from a pool,
clones a repository onto it, runs commands there over SSH, and hands it back.
Use it for work that should run on a machine of your own rather than in the
agent's container — a test suite, a build, a `docker compose` stack.

The token stays in Flow. Flow makes every Coder call itself, and the agent's
container never receives the token.

Any member who can change the project connects it; viewers cannot.

---

## Before you connect

- **An account for Flow.** Flow acts as the account the token belongs to and
  uses only the workspaces that account owns: it starts them, creates new ones
  in that account, deletes dead ones, and runs commands on them with
  `coder ssh`. Use an account kept for Flow rather than your own.
- **A pool.** The pool is every workspace the token's account owns whose name
  is `<prefix>-<suffix>`, where the suffix is one segment of lowercase letters
  and digits with no hyphen. So the pool `aixle` takes `aixle-1a2b3c4d` but not
  `aixle-r-1a2b3c4d`, which belongs to the pool `aixle-r`; case is ignored.
  Other people's workspaces are never in the pool, even with an admin's token,
  and a workspace made by hand under another name pattern is not in it either.
  A connection made before the prefix was required may have none: its pool is
  every workspace the token's account owns, until its next settings save.
- **`git` on the workspaces**, if agents should clone repositories onto them.

## Connecting

1. On the project's **Integrations** page choose **Connect → Coder**.
2. Enter the **Coder URL** (for example `https://coder.example.com`; `http`
   works too) and the **Session Token**.
3. Select **Load templates**. Flow asks Coder which templates the token can see
   and fills the list; the form fills the prefix from the project's name.
   Both settings are required:
   - **Default template** — the Coder template Flow creates a new workspace
     from when no workspace in the pool is free. You choose it from the list;
     Flow refuses a template the token cannot see.
   - **Machine name prefix** — which workspaces make up the pool. It is
     prefilled from the project's name (lowercased, characters other than
     letters, digits and hyphens turned into hyphens), and you can change it.
     Lowercase letters, digits and hyphens, no leading or trailing hyphen, at
     most 23 characters. New workspaces are named `<prefix>-<8 hex characters>`.
   - **Lock TTL (minutes)**, under **Advanced** — how long a workspace stays with a session after
     the session's last Coder call. The default is 120.
4. Select **Connect**.

Flow checks the token against Coder and names the connection after the
account, for example **Coder (alice)**. The row shows the URL, the template,
the prefix and the lock TTL. If the check fails, the dialog stays open, says
why, and nothing is saved.

A project can have several Coder connections, including two for the same URL and
account. Connecting always adds a new one; Flow compares no URLs, accounts or
prefixes between connections. Which connection a session uses is decided by
the connections attached to it (see
[Which connection a session uses](#which-connection-a-session-uses)).

## Changing the settings

**Edit settings** on the row opens **Coder settings** with the same three
fields. The template and the prefix are required, also on a connection made
before they were: such a row shows **Needs default template** or **Needs
machine prefix**, keeps working with its old pool, and its next settings save
needs both. The template is chosen from the templates the stored token can see.

**Replace token** (also called Renew token) on the row swaps the session token in
place, once Coder accepts the new one; the settings, the locks and the
connection's id stay, so runners and workflows attached to it keep pointing at
it. The URL cannot be
changed: remove the connection and connect again.

**Test connection** on the row asks Coder about the stored token and changes
nothing else. If Coder refuses it, the row turns **Error** and sessions lose
the tools until you replace the token. If Coder does not answer, the row stays
as it was.

Removing a connection deletes nothing in Coder. It drops Flow's locks, and
sessions in the project lose the tools.

---

## Which connection a session uses

A session uses only the Coder connections in its **integration set**: the ones
attached to its workflow or step (the **Integrations** list in the workflow
builder), the ones chosen in the new-session form, and nothing else. A
connection that nobody attached is not reachable, and its tools are not
offered.

Every `coder_*` tool takes an optional `integration_id`. Leave it out when the
session has exactly one Coder connection. With two or more, leaving it out is
an error that lists them (id, name, host). An id outside the session's set is
refused as not attached. The agent is told its connections, with their ids, in
its context.

---

## Tools

Attach them to a workflow or a step: a Coder connection does not grant them. They
appear as the **Coder** group in the tool picker (see [Tools](/docs/tools)).

| Tool | What it does |
| --- | --- |
| `coder_allocate_machine` | Takes a workspace from the pool and locks it to the session. `exclude` skips workspaces by name, so a workspace that just failed is not handed back again. |
| `coder_prepare_repo` | Clones one of the session's repositories onto the workspace, or repairs a clone already there. The default path is `/root/<repo name>`. `ref` checks out a branch, tag or commit. Runs detached and returns a `job_id`. |
| `coder_ssh_exec` | Runs a shell command on the workspace and returns the exit code, stdout and stderr. `detach: true` starts it in the background and returns a `job_id`. |
| `coder_job_status` | Reports a detached job's `state`, its `exit_code` once it has finished, and the tail of its log. |
| `coder_release_machine` | Hands the workspace back before the session ends. |

The usual order is allocate, prepare the repository, run commands, release.
`coder_prepare_repo`, `coder_ssh_exec` and `coder_job_status` only work on a
workspace the calling session holds.

### Locks

- One workspace goes to one session at a time. That holds across Flow
  projects too, when their connections reach the same workspaces.
- Every `coder_ssh_exec`, `coder_job_status` and `coder_prepare_repo` call
  renews the lock. After **Lock TTL** minutes without one, the lock lapses and
  another session can take the workspace.
- When a session ends, Flow releases every workspace it still holds.

### Which workspace a session gets

- Flow skips a workspace whose Coder agent reports it disconnected or
  unhealthy. After locking one, it runs a short SSH check. A workspace that
  does not answer within 15 seconds, or whose 1-minute load average is above
  2 × its cores, is left out of the pool for 30 minutes.
- When no free workspace is healthy, or none is free at all, Flow creates one
  from the default template. Without a template, or when creating fails, it
  hands out the least unhealthy free workspace and adds a `health_warning` to
  the result.
- A stopped workspace is started when it is picked, and Flow waits up to 240
  seconds for the build. Flow never stops a workspace.

### Dead workspaces are deleted

Every 10 minutes Flow checks the workspaces that the token's own account owns
under the prefix. A workspace is deleted when, at two checks at least 10
minutes apart:

- Coder says it is running but reports every agent on it disconnected or
  unhealthy, and it does not answer an SSH check; or
- its last start or stop build failed.

Flow never deletes a workspace a session holds, deletes at most three per
check, and deletes nothing for a connection without a prefix. A workspace
whose delete build failed is left alone for you to deal with.

To stop all deletion, set `CODER_REAP_ENABLED=false` and restart. While that
variable is unset, a platform super admin can also pause the reaper at runtime,
with no restart: turn the `coder_reap` flag off on `/admin/feature_flags`.
Every check that starts a few seconds after the change honours it, and
turning the flag back on (or back to its default) resumes deletion. When the variable is set, it decides, and
the admin page shows the flag as locked by `CODER_REAP_ENABLED`.

---

## Limits

- `coder_prepare_repo` clones public repositories and the repositories of
  [GitHub](/docs/github), [GitLab](/docs/gitlab),
  [Bitbucket](/docs/bitbucket) and [Azure DevOps](/docs/azure-devops)
  connections. The credential reaches the workspace only in the clone's
  environment, never on its disk, but anyone who can reach the workspace
  while the clone runs can read it there. A GitHub token covers that one
  repository and expires within an hour. A GitLab, Bitbucket or Azure DevOps
  personal access token is the connection's own and reaches everything the
  token reaches, for as long as the token lives — scope it to the
  repositories agents need. The Bitbucket app and an Azure DevOps service
  principal hand over short-lived tokens instead.
- Cloning an Azure DevOps repository needs git 2.31 or newer on the
  workspace.
- A foreground `coder_ssh_exec` call ends after 60 seconds by default and
  120 seconds at most. A timeout ends the SSH connection, not the command on
  the workspace. For anything longer, use `detach: true` and poll
  `coder_job_status`.
- One `coder_ssh_exec` call returns at most 256 KiB of output. Anything past
  that is cut, and the result says `truncated: true` and gives the full sizes.
- Flow checks the token when you connect, replace it, or select **Test
  connection**. A token that expires in between leaves the row **Active**
  until then.
- A workspace that two connections reach is one machine: the lock is
  exclusive, so a session that allocates it through both sees the second call
  refused.
- A workspace made by hand whose name does not follow `<prefix>-<suffix>` (for
  example `aixle-prod-a-b` under the prefix `aixle`) is not in the pool. Flow
  neither allocates nor deletes it, and Flow does not delete it from Coder
  either. Before a release that changes the pool rule, an operator runs
  `bin/rails coder:audit_pools`: it lists, for every active connection, the
  workspaces that leave the pool and the prefixes that break the rule.
- Coder connections made before integrations moved to projects may be
  company-wide. They show **Company** scope, serve every project that has no
  Coder connection of its own, and cannot be edited from a project page.

---

## Self-hosted

- **The `coder` CLI.** Flow runs `coder ssh` from its own app containers, not
  from the agent containers, so the app containers need a network path to
  Coder. The Flow image ships the CLI for its own architecture, amd64 or arm64
  (build argument `CODER_CLI_VERSION`, default `v2.34.22`). An image built
  without it cannot run commands on workspaces.
- **Private Coder deployments.** Flow refuses a Coder URL that is, or resolves
  to, a private or internal address. It sends API calls to the host's public
  IPv4 address from public DNS. If your Coder is only reachable inside your
  network (split-horizon DNS, a cluster-internal service name), add its
  hostname to `URL_SAFETY_TRUSTED_HOSTS`. That variable takes exact hostnames,
  comma-separated, and only the Coder integration reads it. A private IP
  address in the URL is refused even then.
- **Tuning.** These are optional, and apply to the whole deployment:

| Variable | Default | Purpose |
| --- | --- | --- |
| `CODER_AWAIT_BUILD_TIMEOUT` | `240` | Seconds Flow waits for a workspace to start or be created. |
| `CODER_HEALTH_PROBE_ENABLED` | `true` | `false` turns off the SSH health check. Flow then deletes only workspaces whose last start or stop failed. |
| `CODER_HEALTH_PROBE_TIMEOUT` | `15` | Seconds the SSH health check may take. |
| `CODER_HEALTH_LOAD_FACTOR` | `2.0` | A workspace is unhealthy when its 1-minute load average exceeds cores × this. |
| `CODER_UNHEALTHY_COOLDOWN_MINUTES` | `30` | How long an unhealthy workspace stays out of the pool. |
| `CODER_SSH_EXEC_CEILING_SECONDS` | `120` | Longest a foreground `coder_ssh_exec` call can run. |
| `CODER_SSH_EXEC_INLINE_BYTES` | `262144` | Output one `coder_ssh_exec` call returns. |
| `CODER_JOB_STATUS_TAIL_LINES` | `40` | Log lines `coder_job_status` returns by default. |
| `CODER_REAP_ENABLED` | `true` | `false` stops Flow deleting dead workspaces. Takes `on`/`off`, `true`/`false` or `1`/`0`; any other value stops Flow at boot. Leave it unset to pause and resume deletion from `/admin/feature_flags` instead. |
| `CODER_REAP_CONFIRMATION_MINUTES` | `10` | How far apart the two checks before a deletion must be. |
| `CODER_REAP_MAX_DELETIONS_PER_RUN` | `3` | Most workspaces deleted in one check. |

The template, prefix and lock TTL are set on each connection, not through
environment variables. The full list is in the
[configuration reference](/docs/config-schema).

## When something goes wrong

- **"Coder token verification failed: … HTTP 401"** when connecting or
  replacing the token — the token is wrong or expired. Nothing was saved;
  paste a working one.
- **"Coder (…) is already connected here."** — the project already has an
  active Coder connection. Replace its token, or remove it before connecting
  another account.
- **"Coder URL cannot point to private or internal network addresses"**, or
  **"Coder host … has no public address"** — see *Private Coder deployments*
  above.
- **"No active Coder integration for this project."** from a tool — the
  project has no active Coder connection, or its only one is in **Error**.
- **"… list workspaces failed: … HTTP 401"** from a tool while the row still
  says **Active** — the token expired or was revoked after you connected.
  **Replace token** on the row. **Test connection** marks such a row **Error**.
- **`coder_allocate_machine: ExhaustedError: …`** — no workspace could be
  handed out. The message says why: the token's account owns no workspaces
  matching the prefix, they are held by other sessions, they failed to start,
  or they are unhealthy. It ends with why Flow could not add one: no default
  template is set, or "creating a workspace from template … failed" and
  Coder's reason. Free some, add some, or set a default template. A "template
  not found" means the name does not match a template the token's account can
  use.
- **"session does not hold the lock for workspace …"** — the lock lapsed
  after **Lock TTL** minutes without a Coder call, and possibly went to
  another session. Allocate again.
- **"coder ssh: timed out after …"** — the command may still be running on
  the workspace. Do not run it again. Run it with `detach: true` and poll
  `coder_job_status`.
- **"coder ssh: command not found (the coder CLI is missing from the Rails
  image)"** — a self-hosted image without the CLI. See *Self-hosted* above.
- **"coder_prepare_repo: no credential for …"** or **"no Azure DevOps
  credential for …"** — Flow would not hand
  out the connection's token: the repository is not attached to the session,
  or the connection has no usable token. Reconnect it on the project's
  Integrations page.
- **"unknown option: --config-env"** in a `coder_prepare_repo` job log —
  the workspace's git is older than 2.31, which Azure DevOps clones need.
  Update git in the workspace template.
