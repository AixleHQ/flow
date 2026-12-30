# Suspending and restoring interactive sessions

Status: built 2026-11-20 (PR #802). Decisions taken the same day; §12 lists where the build differs from the proposal. The facts it builds on are in [research/technical-session-restore-and-sharing-research-2026-11-19.md](../research/technical-session-restore-and-sharing-research-2026-11-19.md), including the live probe of conversation resume for all eight agent CLIs.

## 1. What and why

Today an interactive session that reaches the 23-hour limit is finished: the container is deleted with everything in it, apart from `/workspace/outputs`, which becomes assets. Work the agent did not push is lost, and so is the conversation. A user shaping a PRD over several days loses it overnight.

Instead, an interactive session is **suspended**:
- **What is saved:** its conversation, its files and its unpushed git work go into one archive in object storage, and the container is deleted.
- **What it costs while suspended:** it holds no container, no admission slot and no billing.
- **Restore:** within 30 days the owner can **Restore** it. A new session starts with the same configuration, the files are put back, and the agent CLI resumes the same conversation.

## 2. Decisions

| # | Decision |
|---|---|
| 1 | Interactive `agent_session` sessions can be suspended, Aixle Builder included, and so can interactive workflow steps (§13). `auth_setup` and `tool_setup` never are |
| 2 | Two triggers: reaching the 23-hour limit, and a **Suspend** button. **Finish** still finishes. A session whose container died is still failed: there is nothing left to save |
| 3 | Restore creates a **new** session (`restored_from_session_id`). The suspended one becomes `restored` once the new one is `ready` |
| 4 | Outputs are not turned into assets at suspend. The archive holds the whole `/workspace` apart from `repo/`, `assets/`, secret files and rebuildable directories (§4.1) |
| 5 | Repositories: the branch and commit are recorded. Unpushed commits go into a `git bundle`, uncommitted changes into a patch, untracked files into a tarball, all inside the archive. Nothing is pushed to the customer's remote |
| 6 | Assets are restored from the session's own `input_assets`, at their current version |
| 7 | The CLI resumes its conversation by id. If it cannot, it starts fresh with the old conversation left as a file |
| 8 | The suspend phase gets its own long timeout. An archive lives 30 days and its owner is told so. After that a sweep deletes it and the session becomes `finished` |
| 9 | Suspend works with every storage. Object storage signs the container's URLs; where the storage cannot (FileSystem in development), the app takes the archive in and hands it back |

## 3. Lifecycle

### 3.1 States

```
ready ──Suspend──▶ finishing (+ suspend_requested_at) ──┐
ready ──23-hour limit───────────────────────────────────┤
                                                         ▼
                                   cleanup takes the checkpoint
                                     │                    │
                                 stored                 failed
                                     ▼                    ▼
                                suspended              finished
                                 │      │
                     Restore, new │      │ 30 days
                  session ready   ▼      ▼
                             restored   finished (suspend_expired)
```

- **While the checkpoint is taken** the session is `finishing` with `metadata.suspend_requested_at` (Suspend), or still `ready` (the limit). There is no separate `suspending` state: every list, scope and scanner already knows what `finishing` and `ready` mean. The page shows "Saving files and conversation…" for a finishing session with the flag (`TerminalSessionResource#suspending`).
- **`suspended`:** a checkpoint exists, there is no container, and the Restore button is shown.
- **`restored`:** terminal. The row links to the session that continued it.
- Both are in `TerminalSession::TERMINAL_STATES`: nothing runs and no slot is held, which is what every reader of that set wants to know.

`Sessions::Suspension.supported?` is true for an `agent_session` in `interactive` mode, owned by a person. A session on an external runner also needs storage that signs uploads (§8).

Today the final state is written by the cleanup activity with `update!`, not through an AASM event (`app/temporal/activities/container/admitted_phase_activity.rb`). `suspended` is written in the same place, by `Sessions::Suspension.suspended!` with `update!`; the session has no `suspend` event. The AASM events for the moves after it are `mark_restored` (`suspended` → `restored`) and `expire_suspension` (`suspended` → `finished`). The scanners that look for dead or stale sessions skip `suspended` and `restored`, which are terminal. `CleanupStaleActivity` gives a `finishing` session with the suspend flag the checkpoint's budget before it calls it stuck.

### 3.2 The 23-hour limit

`ContainerWorkflow#await_signal_if_needed` swallows the timeout (`rescue Timeout::Error → nil`), so the cleanup phase is not told it was a timeout. The cleanup activity works it out from the session instead (`Sessions::Suspension.time_limit_reached?`): an interactive session that reaches cleanup with no error, no finish asked for, and `ready_at` within 30 minutes of the limit was ended by the limit. Every other way an interactive session ends carries an error (a dead container, contact loss, a revoked membership) or a finish.

So the workflow code does not change, and no Temporal patch is needed: a workflow already running when the release lands is suspended at its limit like a new one.

### 3.3 The Suspend button

**Suspend** on the session page and the run's page, while the session is `running` or `ready`, for its owner and for a company admin (`Sessions::Suspension.allowed?`). API: `POST /api/v1/terminal_sessions/:id/suspend`. An admin who cannot open the project suspends from company → Workers ([worker-priorities.md](worker-priorities.md) §7.1), which shows only whose the session is; the API answers 404 for it.

An admin's Suspend was added after the first build, for a worker held by a session whose owner is away. Finishing such a session loses its conversation and moves its run on; suspending does neither. So:
- an admin is asked to confirm, and told that a checkpoint that fails ends the session as finished;
- who asked is kept in `metadata.suspend_requested_by_id`, and the email, the Inbox item and the session page name them;
- Restore stays the owner's (§5.1);
- a page agent's owner is not told, as when the page goes quiet: the next message on the page wakes it.

It goes the same way as Finish: `SessionService.suspend` records `suspend_requested_at`, moves the session to `finishing` and sends the same `container_finished` signal. The cleanup activity reads the request off the session.

### 3.4 What suspend still does

The suspend branch is the normal cleanup minus one step:
- Logs, terminal output and usage are collected.
- Refreshed credentials are written back.
- **Outputs are not turned into assets.**
- The checkpoint is taken and uploaded **before** the container is deleted.

If the checkpoint fails (upload refused, archive over the cap, timeout), the session falls back to the normal finish: outputs become assets and the state is `finished`. The failure is recorded in `metadata.suspend_error`. A suspended row without an archive must never exist.

## 4. The checkpoint

### 4.1 The archive

One `tar.gz` per suspended session (gzip, so the expiry sweep can read it with Ruby's own `Zlib` and `Gem::Package::TarReader`). `Sessions::Checkpoint` runs `app/services/sessions/checkpoint.sh` inside the container (`bash -c <script> aixle-checkpoint <options>`, so the values travel as arguments, never spliced into the script). The script builds the archive and uploads it with a PUT to the URL `Uploads::ContainerTransfer` gives (§8); the manifest is recorded from what it printed. `Sessions::Restore` runs `restore.sh` the same way. Neither script is baked into the agent image, so a fix reaches containers that were already running.

```
workspace.tar       /workspace, except the paths below
conversation.tar    the CLI's conversation files, relative to $HOME
repos/<key>/        per repository: head.bundle, tracked.patch, untracked.tar
```

The archive holds no manifest: `Sessions::Checkpoint` builds it from what the script printed and stores it
in `session_checkpoints.manifest` (§4.4).

Left out of `workspace.tar`:
- `repo/`, which is handled per repository;
- `assets/`, restored from the session;
- `.mcp.json` and `.aixle/`, which hold secrets and are provisioned fresh, and `_bmad/`, which is installed again;
- the agent's context file when it lives in `/workspace` (Cursor's `AGENTS.md`), which the new session writes again;
- rebuildable directories at any depth: `node_modules`, `.venv`, `venv`, `__pycache__`, `.next`, `.turbo`, `.cache`, `.gradle`, `target`, `dist`, `build` (`Sessions::Checkpoint::REBUILDABLE_DIRS`). The manifest records what was left out.

**Cap.** The cap is 2 GB compressed. If the full archive would exceed it, `workspace.tar` is dropped and the rest is kept. The conversation and the git work are small and matter most. The manifest records what was dropped and the session page says so.

**Storage.** The archive is stored unmasked: Cursor and Antigravity keep their conversation in SQLite, and masking would corrupt it. It sits under a private prefix with server-side encryption, is read only by the restore path, and is deleted at restore expiry.

### 4.2 The conversation

Each adapter declares where its conversation lives and how to find its id. Paths from the probe:

| Runtime | Conversation files | Id from |
|---|---|---|
| Claude Code | `~/.claude/projects/` | `projects/-workspace/<id>.jsonl` |
| Codex | `~/.codex/sessions/`, `~/.codex/session_index.jsonl` | the rollout file name |
| Copilot CLI | `~/.copilot/session-state/` | the directory name |
| Cursor | `~/.cursor/chats/` | the directory name under the workspace hash, of a chat with a `meta.json`: a subagent's chat has none |
| Grok | `~/.grok/sessions/%2Fworkspace/` | the directory name. `memory-v2/` is left out |
| Antigravity | `~/.gemini/antigravity-cli/{conversations,brain}/`, `cache/last_conversations.json` | `last_conversations.json["/workspace"]` |
| Kiro | `~/.kiro/sessions/`, `~/.kiro/session-index/` | the `sess_<id>` directory name |
| OpenCode | `~/.aixle/opencode-conversation/`: the conversation's `opencode session export`, written by the id command. OpenCode's database also holds the login, so it is never saved | `opencode session list` in `/workspace`, newest first |

If there are several conversations, the most recently written one is taken. Login files, settings and indexes are not saved, because the new session writes its own.

### 4.3 Repositories

For each checkout in `metadata.repository_paths`, the script records:
- `branch` (`git symbolic-ref --short HEAD`, or none when detached);
- `head_sha`;
- whether the branch exists on the remote (`git ls-remote --heads origin <branch>`; the session's credential helper is still in place at this point);
- `dirty`.

It then writes:
- `head.bundle`: `git bundle create head.bundle --branches HEAD --not --remotes`, the commits on local branches and on HEAD that no remote ref has. HEAD is there for a commit made on a detached HEAD, which is on no branch (until HEAD was bundled, such a commit was lost, and the restore only said that its commit could not be found). Git refuses an empty bundle; that case is recorded as "nothing unpushed".
- `tracked.patch`: `git diff --binary HEAD`, staged and unstaged changes together.
- `untracked.tar`: the files listed by `git ls-files --others --exclude-standard -z`, so ignored files stay out.

**Restore** of each repository:
1. Clone the recorded branch if the remote has it, otherwise the repository's `source_branch`. This is the same blobless clone as today, with a branch argument.
2. `git fetch head.bundle 'refs/heads/*:refs/heads/*' HEAD` (HEAD only when the bundle has it: bundles made before HEAD was added do not, and a missing ref fails the whole fetch), then `git checkout <branch>` and `git reset --hard <head_sha>`. A detached HEAD stays detached at its commit.
3. `git apply --binary tracked.patch`, then extract `untracked.tar`.

Probed before the code, in the agent image against a real repository (2026-11-20): a bundle fetch works on a blobless clone, with an unpushed commit on the cloned branch and a new local branch both restored. The fetch refuses to update the checked-out branch, so the restore detaches HEAD first. The generated checkpoint and restore scripts were then run end to end in the image: branch, head, unpushed commits, uncommitted and staged changes, untracked files, `outputs/`, other files under `/workspace` and the conversation all came back. `test/services/sessions/checkpoint_scripts_test.rb` now runs both scripts the same way, with real git, on every CI run.

If the bundle does not apply, it is left at `/workspace/.aixle-restore/<key>.bundle` and the restore notice says so. The work is still there for the agent or the person to recover by hand.

### 4.4 The manifest

Stored in `session_checkpoints.manifest` (`Sessions::Checkpoint#manifest`), not in the archive:

```json
{
  "version": 1,
  "agent_type": "claude_code",
  "cli_version": "2.1.318",
  "conversation_id": "eb395f2d-…",
  "reason": "time_limit | user",
  "repos": [{ "repository_id": 7, "path": "repo/api", "branch": "feature/x", "head_sha": "…",
              "on_remote": false, "dirty": true, "bundle": true, "patch": true, "untracked": true }],
  "missing_repos": ["9"],
  "workspace": { "included": true, "excluded": ["node_modules", "…"] },
  "bytes": 23456
}
```

`missing_repos` lists the repositories whose checkout had no `.git` at suspend. The session itself and its
`suspended_at` are on the row, not in the manifest.

## 5. Restore

### 5.1 Who and where

- **Who:** the owner only: the restored session runs with their agent login and repository access.
- **Where:** a Restore button on suspended sessions in the sessions list and on the session page.
- **API:** `POST /api/v1/terminal_sessions/:id/restore`. A personal MCP tool can follow later.

### 5.2 The new session

1. Copy the configuration into a new `TerminalSession` with `restored_from_session_id`:
   - agent, model and effort;
   - session config and metadata, `aixle_builder` included;
   - linked repositories, assets, tools, skills, MCP servers and config items.

   Validation, preflights and admission run as for any session. A resource that has since been archived or detached is left out and listed in the restore notice. A missing agent credential stops the restore with the usual error. A session on a runtime Flow has since [retired](../architecture/agent-runtime-registry.md#retiring-a-runtime) goes on with the first runtime of its owner's order, without the model and effort chosen for the old one; the notice says so.
2. The old row stays `suspended` until the new session reaches `ready`, then becomes `restored` (`TerminalSession#on_ready` calls `Sessions::Suspension.restored!`). A restore that fails at launch can be tried again.
3. Provisioning is the usual pipeline, with two changes:
   - Repositories are set up from the manifest (§4.3) instead of a plain clone.
   - After provisioning and before the CLI starts, the archive is downloaded inside the container from the URL `Uploads::ContainerTransfer` gives (§8), and unpacked: `workspace.tar` over `/workspace`, `conversation.tar` into `$HOME`.
4. The CLI starts with the adapter's resume command (§5.3). A restore notice goes into the context file (§5.4). What the restore did is kept in `metadata.restore` (`resume`, `conversation_id`, `notes`); `Sessions::Restore.launch_command` reads it when the CLI is started.

### 5.3 Resume command

A new adapter method, `resume_command(conversation_id, mode:)`, is the adapter's own `session_command` plus the resume flag. It also keeps everything the launch needs, such as Copilot's `COPILOT_GITHUB_TOKEN="$(cat …)"` prefix: without it the history loads but the CLI asks for `/login`.

| Runtime | Flag |
|---|---|
| Claude Code | `--resume <id>` |
| Codex | `resume <id>` (subcommand, after the global flags) |
| Copilot CLI | `--resume=<id>` |
| Cursor | `--resume=<id>` |
| Grok | `--resume <id>` |
| Antigravity | `--conversation=<id>` |
| Kiro | `--resume-id <id>` |
| OpenCode | `--session <id>`, after the launch script has imported the export |

**Fallback.** The CLI starts fresh and the conversation files are left in `/workspace/.aixle-restore/conversation/`. This happens when:
- the adapter has no resume command;
- the manifest's `cli_version` differs from the pin the new session runs. Stores are internal formats, and an upgrade may not read them;
- the conversation id is missing.

The notice tells the agent where the files are. Codex also needs the same OpenAI organization as the original login; restore uses the same user's credential, which is that login unless the user signed in to another account since.

### 5.4 Restore notice

The notice is a section of the context file, not typed into the conversation. It says:
- which session this continues, and when it was suspended;
- that running processes are gone, and that packages and files outside `/workspace` are not restored;
- what was not restored: a dropped `workspace.tar`, a bundle that did not apply, missing resources, a fresh conversation.

A restored session can itself be suspended and restored again.

## 6. Expiry and notifications

- **On suspend:**
  - set `suspended_at` and `restore_expires_at = suspended_at + 30 days`;
  - email the owner: which session, why (the time limit, their own Suspend, or the admin who suspended it), and the date until which it can be restored, with a link;
  - pattern after `AgentCredentialMailer` / `TeamMailer`.
- **Reminder:** three days before expiry, unless the session was restored.
- **Sweep:** an hourly Temporal cron (`suspended_session_expiry_workflow` at :20, `app/temporal/schedules.yml`), alongside `StaleSessionCleanupWorkflow`. It takes each `suspended` session past `restore_expires_at` and:
  1. turns `outputs/` inside the archive's `workspace.tar` into assets, as a normal finish would have done;
  2. deletes the archive;
  3. sets the state to `finished` with `metadata.suspend_expired = true`.

  Step 1 keeps a forgotten suspended session from losing the outputs a finished one would have kept. If this is not wanted, it can be dropped.
- **On restore:** the archive is kept until the original expiry date. A failed restore can be retried, and the restored session's own suspend writes a new archive. The sweep deletes the old one on schedule.

## 7. Data model

**`terminal_sessions`:**
- `state` gains `suspended` and `restored`. The column is a string, so there is no enum migration.
- `restored_from_session_id`: a nullable foreign key to `terminal_sessions`. Deleting the old row nullifies it.
- `suspended_at` and `restore_expires_at`: nullable datetimes, indexed for the sweep.

**`session_checkpoints`** (one per suspended session):
- `terminal_session_id`, unique, with `on_delete: cascade`;
- `archive_data`: Shrine on the store bucket, under a private prefix;
- `byte_size` and `manifest` (jsonb).

A separate table keeps the archive's lifecycle (upload, retention, deletion) out of the session row, and leaves room for checkpoints taken while a session runs (§11).

Deleting a user or a project deletes their checkpoints and archives with them. The cascades on `terminal_sessions` already cover the rows; the files need a Shrine deletion hook.

## 8. Runtimes and storage

The archive goes from the container to storage with a PUT and comes back with a GET, never through a Temporal worker. `Uploads::ContainerTransfer` gives both URLs:

- **Object storage (S3, every deployment):** it signs them itself, a presigned PUT and a presigned GET.
- **Storage that cannot sign (FileSystem in development, Memory in tests):** a URL on the app, `/agents/storage?token=…`, at the session's `:container_assets` callback address, the one stored files are downloaded from. The token names one uploader, one storage, one object and one method, and expires. `ContainerStorageController` writes the body into the storage or sends the object back. Where the storage does sign, the endpoint answers 404: the app never stands in for object storage.

By runtime:

- **Hosted Docker and Kubernetes:** supported, with either kind of storage.
- **External runners:** supported with object storage. The runner protocol's 1 MiB inline cap (`ContainerRuntime::RunnerRuntime#read_file_result`, runner `PROTOCOL.md` §6.5) only limits files read back through the runner, and the archive does not go that way. Without object storage `Sessions::Suspension.supported?` is false: the runner's callback proxy (`Runners::Proxy`) passes only `GET` under `/store`, not the app's upload URL.
- **Runner with a reused volume:** a restored session may land on a machine whose volume still holds an older checkout. That needs the fetch-and-reset path the code does not have yet (research report §6). Until then, a restore on such a runner clones into a fresh path.

## 9. UI

- **Sessions list:**
  - a **Suspended** status with the days left ("Suspended · 27 days to restore") and a **Restore** button for the owner;
  - **Restored** links to the session that continued it;
  - a filter for suspended sessions.
- **Session page:**
  - **Suspend** next to Finish while the session runs;
  - for a suspended session: Restore, the expiry date, and what was saved and left out, from the manifest;
  - a restored session shows "Continued from #N".
- **Warning before the limit:** an hour before the 23-hour limit, a banner on the live session: "This session will be suspended in about an hour; you can restore it within 30 days."

## 10. Plan

All phases were built in PR #802:

| Phase | Content | Where |
|---|---|---|
| 0 | Bundle round trip on a blobless clone; the generated scripts run end to end in the agent image | §4.3 |
| 1 | States, columns, `session_checkpoints`, `Sessions::Suspension`, scanners | migration `20261120100000`, `TerminalSession`, `CleanupStaleActivity` |
| 2 | Checkpoint script and manifest, fallback to finish, adapter `conversation_paths` / `conversation_id_command` / `resume_arguments`, Suspend API and buttons | `Sessions::Checkpoint`, `AgentSessionStrategy#before_cleanup`, `AdmittedPhaseActivity` |
| 3 | Restore API and buttons, configuration copy, restore script, resume command and fallback, restore notice | `SessionService.restore`, `Sessions::Restore` |
| 4 | Hourly sweep with outputs to assets, emails, the warning before the limit | `Sessions::SuspensionExpiry`, `SuspendedSessionExpiryWorkflow`, `SessionMailer` |

Checked live on staging (S3) on 2026-11-20 with Claude Code and a GitHub repository:
- **Suspend.** The session became `suspended` with a 58 KB archive in the store bucket. Its manifest named the new branch, the head, the unpushed bundle, the patch, the untracked files and the conversation. The pod was deleted, no outputs were turned into assets, and the email was queued.
- **Restore.** The new session started with `claude --resume <id>`. Branch, head, the unpushed commit on `main`, the changes, the untracked files and the files under `/workspace` were all back, and the notice was in `CLAUDE.md`. Asked without tools, the agent named the code word and both files.
- **Expiry**, with the window moved into the past:
  - a suspended session's two outputs, one nested, became pending-review assets with the right content, its archive was deleted from S3, and the session was `finished`;
  - a restored session's archive was deleted and its state kept.

Every CLI through the product on staging (2026-11-20): start a session, give the agent a code word, Suspend, Restore, then ask for the word without tools. The restored session launched with the CLI's resume flag in every case. The agent named the word for Claude Code, Codex, Cursor, Gemini, Grok, Antigravity and Copilot. Kiro resumed (`--resume-id`) with its history, but the account was out of quota and could not answer.

OpenCode came later and was checked in its image rather than through the product: a conversation saved while the TUI ran, loaded into a fresh container and resumed with `--session`, showed its earlier turns.

Not checked live: the 23-hour limit itself. It is covered by tests of `Sessions::Suspension.time_limit_reached?` and the cleanup activity.

## 11. Out of scope

- Checkpoints while a session runs, for containers that die. The `session_checkpoints` table leaves room for them.
- Restoring as another person (handoff) and live sharing. See the research report §4–5.
- Pinning asset versions at injection.
- Anything outside `/workspace`: global installs, caches, `/tmp`, running processes.

## 12. Where the build differs from the proposal

- **No `suspending` state.** Saving happens in `finishing` (Suspend) or `ready` (the limit); §3.1.
- **No change to the Temporal workflow.** The limit is recognised from the session in the cleanup activity; §3.2.
- **`tar.gz`, not zstd**, so the expiry sweep can read it without a native library; §4.1.
- **Workflow steps were left out of the first build** and added in the same PR; §13.
- **Not only S3.** Storage that cannot sign URLs gets the app's own transfer endpoint, so suspend works in development too; §8.

## 13. Workflow steps

An interactive workflow step is suspended and restored like a standalone session, and its run waits for it.

**Why the run needs no change.** Runs execute on `WorkflowExecutionWorkflowV2`, which does not wait on a timer or a signal: it polls the step's *current* session (`StepRun#terminal_session`) through `StepSessionStatusActivity` and decides when that session is `finished`, `failed` or `cancelled`. A `suspended` session is none of those, so the run keeps waiting, and the steps after it do not start. (V1's 23-hour `INTERACTIVE_TIMEOUT` is no longer used by runs.)

**A step has several sessions.** `step_runs.terminal_session_id` stays "the step's current session"; each session a restore continued is reachable from the next through `restored_from_session_id`, and `StepRun#session_history` walks the chain. Every step session also carries its `step_run_id` in its metadata, so an earlier session still knows its step (`TerminalSession#owning_step_run`) after the step has moved on to a newer one.

**Lifecycle:**
1. **Suspend.** The step's session is suspended as a standalone one is: Suspend, or the 23-hour limit. `WorkflowStepStrategy#before_cleanup` takes the checkpoint and does not collect the step's outputs; the session that restores the step leaves them, and downstream steps take them from there. The step becomes `suspended` (a new `StepRun` state, in `UNFINISHED_STATES`).
2. **Restore** (`SessionService.restore_step`, same API and button). It needs the session's owner, the step still `suspended` on this session, and a run that has not ended or been stopped. The step's next session is built the way step sessions always are (`build_for_workflow_step`, from the step and its run), linked to the suspended one, made the step's current session, and launched. The step goes back to `running`. The checkpoint is put back and the CLI resumes as for a standalone session.
3. **The run moves on** when the restored session finishes: V2 reads it as the step's current session. If that session is suspended in turn, the run waits again. Several interactive steps in a row each wait in turn.
4. **Not restored in time.** The sweep fails the step's session and wakes the run. V2 fails the step, and the run follows the step's `on_failure`.
5. **The run moves on without it.** After a Skip or a run cancel, the step is no longer waiting on the session. The next hourly sweep finishes the session and deletes its archive.

**Run ceiling.** `TemporalWorkflowRegistry::RUN_TIMEOUT` went from 7 to 40 days, so a run can wait out a step's 30-day window. A step's window is capped at its run's start plus `RUN_TIMEOUT` minus 12 hours (`Sessions::Suspension.window_end`); runs started before the change keep their 7-day ceiling, and their steps get the shorter window.

**UI.** On the run page, a suspended step shows *Suspended · N days left* with **Restore** for the step session's owner and **Skip** for whoever controls the run. A live interactive step gets **Suspend** next to **Finish session**.

**Checked live on staging (2026-11-20)** with a two-step interactive workflow:
- **Steps in parallel** (no dependency): step one suspended while step two finished. The run stayed `running` until step one was restored. Its restored session resumed the conversation (`claude --resume`), and its output was collected as the step's run asset when it finished. The run then completed. Step one's history read `878,873`.
- **Steps in sequence** (step two depends on step one): while step one was suspended, step two stayed `pending` with no session. Restoring and finishing step one started step two. Step two was then suspended and restored in turn, and the run completed, with histories `882,881` and `884,883`.
